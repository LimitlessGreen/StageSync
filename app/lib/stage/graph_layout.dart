// Lage der Knoten im Graph-Editor: aus Dokument, Katalog und Stand der Klänge entsteht eine Liste von Kästen
// mit festen Zeilenhöhen. Zeichnen, Treffen und Verbinden rechnen alle mit diesem Modell – nichts wird gemessen.
import 'package:material_ui/material_ui.dart';

import 'catalog.dart';
import 'motion.dart';
import 'stage_link.dart';
import 'stage_map.dart' show objColor, objParamHidden;

const nodeW = 210.0, headH = 26.0, rowH = 24.0, nodePad = 5.0;

enum RowKind { output, param, input, group, info, action }

class GRow {
  final RowKind kind;
  final String key, label;
  final SockDef? sock;
  final ParamDef? param;
  final bool linked, open;
  double y = 0;
  GRow(this.kind, this.key, this.label,
      {this.sock, this.param, this.linked = false, this.open = false});

  /// Zeile mit einem Bedienfeld (Zahl, Auswahl, Schalter) – dort zieht man den Wert, nicht den Knoten
  bool get hasField =>
      kind == RowKind.param ||
      (kind == RowKind.input &&
          sock!.isNum &&
          !linked &&
          (sock!.def != null || target));
  bool target = false;
}

class GBox {
  /// Knoten-Kennung (`n3`) oder Ziel (`obj:moewen`, `room`, `out`, `master`)
  final String id;
  final String title, sub;
  final NodeDef def;
  final GNode? node;
  final StageObj? obj;
  final Color color;
  final bool folded;
  double x, y;
  final rows = <GRow>[];
  GBox(this.id, this.title, this.sub, this.def, this.x, this.y,
      {this.node, this.obj, required this.color, this.folded = false});

  bool get isTarget => node == null;
  double get height => folded ? headH : headH + rows.length * rowH + nodePad;
  Rect get rect => Rect.fromLTWH(x, y, nodeW, height);

  GRow? row(RowKind kind, String key) {
    for (final r in rows) {
      if (r.kind == kind && r.key == key) return r;
    }
    return null;
  }

  /// Mitte eines Anschlusses in Graph-Koordinaten; eingeklappt sitzen alle an der Kopfzeile
  Offset? sock(bool out, String key) {
    final has = out ? def.output(key) != null : def.input(key) != null;
    if (!has && !(key.startsWith('fx.') && !out)) return null;
    final r = row(out ? RowKind.output : RowKind.input, key);
    final dy = folded || r == null ? headH / 2 : r.y + rowH / 2;
    return Offset(x + (out ? nodeW : 0), y + dy);
  }
}

const sockColors = {
  'num': Color(0xFF8FA3C8),
  'pos': Color(0xFF5CC46A),
  'trig': Color(0xFFE0A63A),
  'snd': Color(0xFF3FC8D8),
};

const _catColors = {
  'Ton': Color(0xFF1F5A63),
  'Bewegung': Color(0xFF2E6B3A),
  'Zeit': Color(0xFF7A5A1E),
  'Wert': Color(0xFF4A5670),
  'Rechnen': Color(0xFF34558A),
};

const fixedTargets = ['stage', 'room', 'out', 'master'];

/// Rechnet der Knoten [id] jede Stimme einzeln? Fest laut Katalog, beim Plugin-Knoten über „je Stimme“.
bool byVoice(GraphDoc g, Catalog c, String id) {
  final n = g.node(id);
  final def = c.nodes['${n?['type']}'];
  if (def == null) return false;
  return def.voices ||
      (def.type == 'vst' && (n!['p'] as Map)['voices'] == true);
}

/// Nummer des Plugin-Reglers hinter einem Eingang `fx.p.<nr>`
int? fxParamNr(String key) =>
    key.startsWith('fx.p.') ? int.tryParse(key.substring(5)) : null;

/// Trägt der Ton-Ausgang von [id] Stimmen, also Klänge mit Position? Ein Klang ja; ein Knoten, der je
/// Stimme rechnet, wenn Stimmen in ihn hineingehen; Hall, Echo und Effekte geben nur eine Summe ab.
bool carriesVoices(GraphDoc g, Catalog c, String id, [Set<String>? seen]) {
  if (id.startsWith('obj:')) return true;
  if (!byVoice(g, c, id)) return false;
  seen ??= {};
  if (!seen.add(id)) return false;
  return g
      .linksInto(id, 'snd')
      .any((k) => carriesVoices(g, c, '${k['from'][0]}', seen));
}

/// Kommt der Klang [objId] an der „Bühne“ an (direkt oder durch Knoten, die je Stimme rechnen)?
bool reachesStage(GraphDoc g, Catalog c, String objId) {
  final seen = <String>{};
  final stack = [GraphDoc.tgt(objId)];
  while (stack.isNotEmpty) {
    final cur = stack.removeLast();
    if (!seen.add(cur)) continue;
    for (final k in g.linksFrom(cur)) {
      if ('${k['to'][1]}' != 'snd') continue;
      final to = '${k['to'][0]}';
      if (to == 'stage') return true;
      if (byVoice(g, c, to)) stack.add(to);
    }
  }
  return false;
}

/// Katalog-Eintrag eines Ziels
NodeDef? targetDef(Catalog c, StageLink l, String id) {
  if (id.startsWith('obj:')) {
    final o = l.obj(id.substring(4));
    return o == null ? null : c.targets[o.isMic ? 'mic' : 'obj'];
  }
  return c.targets[id];
}

/// Ziele, die im Graphen liegen: verbunden oder von Hand hineingelegt (Lage in `ui`)
List<String> shownTargets(GraphDoc g, StageLink l) {
  final ids = <String>[
    for (final o in l.objs) GraphDoc.tgt(o.id),
    ...fixedTargets
  ];
  final used = <String>{
    for (final k in g.links) ...['${k['to'][0]}', '${k['from'][0]}'],
    ...g.ui.keys
  };
  return [
    for (final id in ids)
      if (used.contains(id)) id
  ];
}

class GraphLayout {
  final boxes = <GBox>[];
  final _byId = <String, GBox>{};
  GBox? box(String id) => _byId[id];

  /// [openGroups]: aufgeklappte Regler-Gruppen der Ziele (`<ziel>/<gruppe>`)
  GraphLayout(GraphDoc g, Catalog c, StageLink l, Set<String> openGroups) {
    final folds = (g.ui['fold'] is Map) ? g.ui['fold'] as Map : const {};
    // Ziele zuerst (rechte Spalte, wenn nicht von Hand gelegt)
    var ty = 20.0;
    final targets = <GBox>[];
    for (final id in shownTargets(g, l)) {
      final def = targetDef(c, l, id);
      if (def == null) continue;
      final o = id.startsWith('obj:') ? l.obj(id.substring(4)) : null;
      final at = g.ui[id];
      final placed = at is List && at.length >= 2;
      final b = GBox(
          id,
          o?.id ?? def.name,
          o != null
              ? (o.isMic ? 'Mikroport' : o.srcName)
              : (id == 'room' ? l.roomName : ''),
          def,
          placed ? gnum(at[0]) : 560,
          placed ? gnum(at[1]) : ty,
          obj: o,
          color: o != null ? objColor(o) : const Color(0xFF3A3A3A),
          folded: folds[id] == true);
      _targetRows(b, g, o, openGroups);
      // Ton verbunden, aber kein Weg zur Bühne: an seiner Stelle ist der Klang dann nicht zu hören
      if (o != null &&
          g.linksFrom(id).any((k) => '${k['to'][1]}' == 'snd') &&
          !reachesStage(g, c, o.id)) {
        b.rows.add(GRow(RowKind.info, 'warn', 'nicht auf der Bühne')
          ..y = headH + b.rows.length * rowH);
      }
      if (!placed) ty += b.height + 16;
      targets.add(b);
      _byId[id] = b;
    }
    // Knoten; ohne eigene Lage links neben dem ersten Abnehmer, sonst in einer Spalte ganz links
    var free = 20.0;
    final used = <String, double>{};
    for (final n in g.nodes) {
      final id = '${n['id']}';
      final def = c.nodes['${n['type']}'];
      if (def == null) continue;
      // Gruppen-Fader aus dem Mischer (Trim/Stumm) sieht man am Kopf des Knotens
      final p = n['p'] is Map ? n['p'] as Map : const {};
      final tr = gnum(p['trim']);
      final sub = id +
          (p['mute'] == true ? ' · stumm' : '') +
          (tr != 0
              ? ' · Trim ${tr > 0 ? '+' : ''}${tr.toStringAsFixed(1)} dB'
              : '');
      final nm = '${p['name'] ?? ''}'.trim();
      final b = GBox(id, nm.isEmpty ? def.name : nm, sub, def, gnum(n['ux']),
          gnum(n['uy']),
          node: n,
          color: _catColors[def.cat] ?? const Color(0xFF444444),
          folded: n['uc'] == true);
      _nodeRows(b, g, l);
      if (n['ux'] == null) {
        final out = g.linksFrom(id).firstOrNull;
        final t = out == null ? null : _byId['${out['to'][0]}'];
        if (t != null) {
          b.x = t.x - (def.isSound ? 230 : 260);
          b.y = t.y + (used[t.id] ?? 0);
          used[t.id] = (used[t.id] ?? 0) + b.height + 14;
        } else {
          b.x = 60;
          b.y = free;
          free += b.height + 14;
        }
      }
      boxes.add(b);
      _byId[id] = b;
    }
    boxes.addAll(targets);
  }

  void _finish(GBox b) {
    var y = headH;
    for (final r in b.rows) {
      r.y = y;
      y += rowH;
    }
  }

  void _nodeRows(GBox b, GraphDoc g, StageLink l) {
    final d = b.def;
    for (final s in d.outs) {
      b.rows.add(GRow(RowKind.output, s.key, s.name, sock: s));
    }
    for (final p in d.params) {
      // Anzeigebereich der Kurve: gehört zur Timeline
      if (p.key == 'lo' || p.key == 'hi') {
        continue;
      }
      b.rows.add(GRow(RowKind.param, p.key, p.name, param: p));
    }
    for (final s in d.ins) {
      b.rows.add(GRow(RowKind.input, s.key, s.name,
          sock: s, linked: g.linkInto(b.id, s.key) != null));
    }
    final p = b.node!['p'] as Map;
    if (b.def.type == 'curve') {
      b.rows.add(GRow(RowKind.info, '',
          '${(p['keys'] as List?)?.length ?? 0} Punkte · Timeline'));
    }
    if (b.def.type == 'path') {
      b.rows.add(GRow(RowKind.info, '',
          '${(p['pts'] as List?)?.length ?? 0} Punkte · auf der Bühne ziehen'));
    }
    if (b.def.type == 'fxchain') {
      b.rows.add(GRow(RowKind.info, '', 'Plugins am Browser-Pult'));
    }
    if (b.def.type == 'vst') _pluginRows(b, g, l, p);
    _finish(b);
  }

  /// Plugin-Knoten: Plugin wählen, freigegebene Regler als Eingänge, Fenster, Latenz und Stimmen
  void _pluginRows(GBox b, GraphDoc g, StageLink l, Map p) {
    final key = '${p['plugin'] ?? ''}';
    final f = l.nodeFx(b.id);
    b.rows.add(GRow(RowKind.action, 'plugin',
        key.isEmpty ? 'Plugin wählen …' : key.replaceAll('.vst3', '')));
    final names = (f?['params'] as List?) ?? const [];
    for (final nr in (p['show'] as List?) ?? const []) {
      final i = gnum(nr).toInt();
      final k = 'fx.p.$i';
      final name = i < names.length ? '${(names[i] as List)[0]}' : 'Regler $i';
      b.rows.add(GRow(RowKind.input, k, name,
          sock: SockDef(k, 'num', name, def: 0, min: 0, max: 1, step: 0.01),
          linked: g.linkInto(b.id, k) != null));
    }
    if (key.isEmpty) return;
    if (f == null || f['ready'] != true) {
      b.rows.add(f?['failed'] == true
          ? GRow(RowKind.info, 'warn', 'ließ sich nicht öffnen')
          : GRow(RowKind.info, '', 'öffnet …'));
      return;
    }
    // Sidechain verbunden, aber das Plugin hat keinen zweiten Eingang
    final info = l.plugins.where((x) => x['key'] == key).firstOrNull;
    if (g.linksInto(b.id, 'sc').isNotEmpty &&
        info != null &&
        info['sidechain'] == false) {
      b.rows.add(
          GRow(RowKind.info, 'warn', 'Plugin hat keinen Sidechain-Eingang'));
    }
    b.rows.add(GRow(RowKind.action, 'expose', 'Regler freigeben …'));
    if (f['editor'] == true) {
      b.rows.add(GRow(RowKind.action, 'editor', 'Fenster öffnen'));
    }
    final lat = gnum(f['latency']), voices = gnum(f['voices']).toInt();
    final notes = [
      if (lat > 0) 'Latenz ${trimNum(lat / 48)} ms',
      if (voices > 0) '$voices ${voices == 1 ? 'Stimme' : 'Stimmen'}',
    ];
    if (notes.isNotEmpty) b.rows.add(GRow(RowKind.info, '', notes.join(' · ')));
  }

  void _targetRows(GBox b, GraphDoc g, StageObj? o, Set<String> open) {
    for (final s in b.def.outs) {
      b.rows.add(GRow(RowKind.output, s.key, s.name, sock: s));
    }
    GRow input(SockDef s) => GRow(RowKind.input, s.key, s.name,
        sock: s, linked: g.linkInto(b.id, s.key) != null)
      ..target = true;
    final groups = <String>[];
    for (final s in b.def.ins) {
      if (s.group.isEmpty) {
        b.rows.add(input(s));
      } else if (!groups.contains(s.group)) {
        groups.add(s.group);
      }
    }
    for (final gname in groups) {
      final all = [
        for (final s in b.def.ins)
          if (s.group == gname &&
              (o == null ||
                  !objParamHidden(o, s.key) ||
                  g.linkInto(b.id, s.key) != null))
            s
      ];
      if (all.isEmpty) continue;
      final isOpen = open.contains('${b.id}/$gname');
      b.rows.add(GRow(RowKind.group, gname, gname, open: isOpen));
      for (final s in all) {
        // verbundene Anschlüsse bleiben auch in der zugeklappten Gruppe sichtbar
        if (isOpen || g.linkInto(b.id, s.key) != null) b.rows.add(input(s));
      }
    }
    _finish(b);
  }
}
