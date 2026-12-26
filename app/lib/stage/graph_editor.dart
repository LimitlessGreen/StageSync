// Graph-Editor der App, Bedienung nach Blender: Knoten mit Feldern in den Anschlüssen, Ausgang auf Eingang ziehen,
// Umschalt+A hinzufügen, G greifen, X löschen, Umschalt+D duplizieren, H einklappen, Strg+Rechtsziehen schneiden.
// Knotenarten und Anschlüsse kommen aus dem Katalog des Servers; das Dokument ist dasselbe wie im Browser-Pult.
import 'dart:convert';
import 'dart:math' as math;

import 'package:flutter/foundation.dart' show listEquals;
import 'package:flutter/gestures.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../showcontrol/ui/design_system/sc_colors.dart';
import '../showcontrol/ui/design_system/sc_typography.dart';
import 'catalog.dart';
import 'fields.dart';
import 'graph_fields.dart';
import 'graph_layout.dart';
import 'motion.dart';
import 'stage_link.dart';
import 'stage_map.dart' show ObjInspector;

part 'timeline.dart';

/// Ende einer Verbindung, die gerade gezogen wird (Knoten, Anschluss, Typ, Ausgang?)
class LinkEnd {
  final String owner, key, type;
  final bool out;
  const LinkEnd(this.owner, this.key, this.type, this.out);
}

enum _Mode { pan, box, move, link, cut, pinch }

class _Drag {
  final _Mode mode;
  final Offset start;
  Offset cur;
  bool moved = false;
  // pan / pinch
  double tx0 = 0, ty0 = 0, k0 = 1, dist0 = 1;
  // move
  Map<String, Offset> origin = {};
  String? tapBox;
  GRow? tapRow;
  bool tapFold = false;
  // link
  LinkEnd? end;
  bool replug = false;
  // cut
  List<Offset> pts = [];
  _Drag(this.mode, this.start) : cur = start;
}

class GraphPane extends StatefulWidget {
  final StageLink l;
  const GraphPane(this.l, {super.key});
  @override
  State<GraphPane> createState() => GraphPaneState();
}

class GraphPaneState extends State<GraphPane> {
  double tx = 40, ty = 30, k = 1;
  final sel = <String>{};
  final openGroups = <String>{};
  bool showInspector = true;
  Size _size = Size.zero;
  bool _fitted = false;
  late GraphLayout layout;
  _Drag? _drag;
  final _touches = <int, Offset>{};
  Offset? _mouse;
  // greifen (G): Knoten folgen der Maus bis Klick/Enter, Esc bricht ab
  Map<String, Offset>? _grab;
  Offset _grabAt = Offset.zero;
  List<String> get _undo => l.graphUndo;
  List<String> get _redo => l.graphRedo;

  /// Timeline unter der Fläche: aufgeklappt und gewählter Kurvenpunkt (Knoten, Stelle in `keys`)
  /// (null: auf breiten Schirmen offen, am Handy eingeklappt)
  bool? tlOpenSet;
  bool tlOpen = true;
  (String, int)? tlKey;

  /// Gewählte Kurvenpunkte (über alle Spuren; die Punkt-Listen selbst, nicht ihre Stelle). [tlKey] ist der aktive.
  final tlSel = Set<List>.identity();

  /// Ziele (Knoten-Kennung), deren Kurven einzeln statt übereinander in einer Spur stehen
  final tlSplit = <String>{};

  /// Sichtbarer Ausschnitt der Zeitachse in Sekunden (null = bis zum Ende der Schleife); Maus über der Timeline
  double tlA = 0;
  double? tlB;
  bool tlHover = false;
  void setTl(VoidCallback f) => setState(f);

  StageLink get l => widget.l;
  GraphDoc get g => l.graph;
  bool get _locked => !l.connected;

  @override
  void initState() {
    super.initState();
    FocusManager.instance.addEarlyKeyEventHandler(_onKey);
    if (l.catalog == null && l.connected) l.loadCatalog();
  }

  @override
  void dispose() {
    FocusManager.instance.removeEarlyKeyEventHandler(_onKey);
    l.graphBusy = false;
    super.dispose();
  }

  // ------------------------------------------------------------------ Koordinaten
  Offset toScreen(Offset graph) => Offset(tx + graph.dx * k, ty + graph.dy * k);
  Offset toGraph(Offset screen) =>
      Offset((screen.dx - tx) / k, (screen.dy - ty) / k);

  /// Mitte eines Anschlusses auf dem Bildschirm (für Tests und das Zeichnen)
  Offset? sockAt(String id, bool out, String key) {
    final p = layout.box(id)?.sock(out, key);
    return p == null ? null : toScreen(p);
  }

  void fit() {
    if (layout.boxes.isEmpty || _size.isEmpty) return;
    var r = layout.boxes.first.rect;
    for (final b in layout.boxes) {
      r = r.expandToInclude(b.rect);
    }
    setState(() {
      k = math
          .min((_size.width - 60) / r.width, (_size.height - 110) / r.height)
          .clamp(0.3, 1.2);
      tx = (_size.width - r.width * k) / 2 - r.left * k;
      ty = 60 + (_size.height - 110 - r.height * k) / 2 - r.top * k;
    });
  }

  // ------------------------------------------------------------------ Ändern
  void _snap() => l.snapGraph();

  void _commit({bool now = true}) {
    l.commitGraph(now: now);
    if (mounted) setState(() {});
  }

  void undo() => _restore(_undo, _redo);
  void redo() => _restore(_redo, _undo);
  void _restore(List<String> from, List<String> to) {
    if (from.isEmpty || _locked) return;
    to.add(g.toJson());
    l.graph = GraphDoc.parse(from.removeLast());
    sel.removeWhere(
        (id) => g.node(id) == null && !shownTargets(g, l).contains(id));
    _commit();
  }

  void _setPos(GBox b, Offset p) {
    final x = p.dx.roundToDouble(), y = p.dy.roundToDouble();
    b.x = x;
    b.y = y;
    if (b.node != null) {
      b.node!['ux'] = x;
      b.node!['uy'] = y;
    } else {
      g.ui[b.id] = [x, y];
    }
  }

  void _toggleFold(GBox b) {
    _snap();
    if (b.node != null) {
      b.folded ? b.node!.remove('uc') : b.node!['uc'] = true;
    } else {
      final f = Map<String, dynamic>.from((g.ui['fold'] as Map?) ?? const {});
      b.folded ? f.remove(b.id) : f[b.id] = true;
      f.isEmpty ? g.ui.remove('fold') : g.ui['fold'] = f;
    }
    _commit();
  }

  void deleteSelected() {
    if (sel.isEmpty || _locked) return;
    _snap();
    for (final id in sel) {
      if (g.node(id) != null) {
        g.removeNode(id);
      } else {
        // Ziel: nur aus dem Graphen nehmen (Verbindungen und Lage), der Klang selbst bleibt
        g.links.removeWhere(
            (x) => '${x['to'][0]}' == id || '${x['from'][0]}' == id);
        g.ui.remove(id);
      }
    }
    sel.clear();
    _commit();
  }

  /// Gewählte Knoten verdoppeln: Verbindungen untereinander und eingehende Verbindungen gehen mit.
  void duplicate() {
    final ids = [
      for (final id in sel)
        if (g.node(id) != null) id
    ];
    if (ids.isEmpty || _locked) return;
    _snap();
    final map = <String, String>{};
    for (final id in ids) {
      final n = g.node(id)!;
      final b = layout.box(id);
      final c = g.addRaw(
          '${n['type']}',
          jsonDecode(jsonEncode(n['p'])) as Map<String, dynamic>,
          (b?.x ?? 0) + 30,
          (b?.y ?? 0) + 30);
      if (n['uc'] == true) c['uc'] = true;
      map[id] = '${c['id']}';
    }
    for (final x in [...g.links]) {
      final from = '${x['from'][0]}', to = '${x['to'][0]}';
      if (!map.containsKey(to)) continue;
      g.links.add({
        'from': [map[from] ?? from, x['from'][1]],
        'to': [map[to], x['to'][1]]
      });
    }
    sel
      ..clear()
      ..addAll(map.values);
    _commit();
    _startGrab();
  }

  void _startGrab() {
    if (_mouse == null || sel.isEmpty) return;
    setState(() => layout = GraphLayout(g, l.catalog!, l, openGroups));
    _snap();
    _grabAt = _mouse!;
    _grab = {
      for (final id in sel)
        if (layout.box(id) != null)
          id: Offset(layout.box(id)!.x, layout.box(id)!.y)
    };
    l.graphBusy = true;
    setState(() {});
  }

  void _endGrab(bool keep) {
    final gr = _grab;
    if (gr == null) return;
    if (!keep && _undo.isNotEmpty) {
      l.graph = GraphDoc.parse(_undo.removeLast());
    }
    _grab = null;
    l.graphBusy = false;
    _commit();
  }

  // ------------------------------------------------------------------ Tasten
  KeyEventResult _onKey(KeyEvent e) {
    if (e is! KeyDownEvent ||
        _locked ||
        l.catalog == null ||
        !keysFree(context)) {
      return KeyEventResult.ignored;
    }
    final hw = HardwareKeyboard.instance;
    final key = e.logicalKey;
    if (_grab != null) {
      if (key == LogicalKeyboardKey.escape) _endGrab(false);
      if (key == LogicalKeyboardKey.enter) _endGrab(true);
      return KeyEventResult.handled;
    }
    if (hw.isControlPressed || hw.isMetaPressed) {
      if (key == LogicalKeyboardKey.keyZ) {
        hw.isShiftPressed ? redo() : undo();
        return KeyEventResult.handled;
      }
      return KeyEventResult.ignored;
    }
    if (hw.isAltPressed) {
      if (key == LogicalKeyboardKey.keyA) {
        setState(sel.clear);
        return KeyEventResult.handled;
      }
      return KeyEventResult.ignored;
    }
    if (hw.isShiftPressed) {
      if (key == LogicalKeyboardKey.keyA) {
        addMenu(_mouse ?? _size.center(Offset.zero), grab: _mouse != null);
        return KeyEventResult.handled;
      }
      if (key == LogicalKeyboardKey.keyD) {
        duplicate();
        return KeyEventResult.handled;
      }
      return KeyEventResult.ignored;
    }
    if (key == LogicalKeyboardKey.space) {
      l.tlPlay(!l.tlPlaying);
    } else if ((tlKey != null || tlSel.isNotEmpty) &&
        (key == LogicalKeyboardKey.keyX ||
            key == LogicalKeyboardKey.delete ||
            key == LogicalKeyboardKey.backspace)) {
      // ein gewählter Kurvenpunkt geht vor: nur er wird gelöscht, nicht der Knoten
      tlDeleteKey();
    } else if ((tlKey != null || tlSel.isNotEmpty) &&
        key == LogicalKeyboardKey.keyT) {
      tlInterpKey();
    } else if (key == LogicalKeyboardKey.keyX ||
        key == LogicalKeyboardKey.delete ||
        key == LogicalKeyboardKey.backspace) {
      deleteSelected();
    } else if (key == LogicalKeyboardKey.keyG) {
      _startGrab();
    } else if (key == LogicalKeyboardKey.keyH) {
      for (final id in sel) {
        final b = layout.box(id);
        if (b != null) _toggleFold(b);
      }
    } else if (key == LogicalKeyboardKey.keyA) {
      setState(() => sel.addAll([for (final b in layout.boxes) b.id]));
    } else if (key == LogicalKeyboardKey.escape) {
      if (tlKey != null || tlSel.isNotEmpty) {
        setState(() {
          tlKey = null;
          tlSel.clear();
        });
        return KeyEventResult.handled;
      }
      if (sel.isEmpty) return KeyEventResult.ignored;
      setState(sel.clear);
    } else if (key == LogicalKeyboardKey.home) {
      // wie in Blender: wirkt auf den Bereich unter der Maus
      tlHover && tlOpen ? setState(tlShowAll) : fit();
    } else if (key == LogicalKeyboardKey.keyN) {
      setState(() => showInspector = !showInspector);
    } else if (key == LogicalKeyboardKey.keyM && tlHover && tlOpen) {
      // über der Timeline wie in Blender: Marker an der Abspielstelle
      setState(() => tlAddMarker(l.tlNow()));
    } else if (key == LogicalKeyboardKey.keyM) {
      for (final id in sel) {
        final o = layout.box(id)?.obj;
        if (o != null) l.send('${o.path}/mute', [o.mute ? 0 : 1]);
      }
    } else {
      return KeyEventResult.ignored;
    }
    return KeyEventResult.handled;
  }

  // ------------------------------------------------------------------ Treffen
  GBox? _hitBox(Offset p) {
    final q = toGraph(p);
    for (final b in layout.boxes.reversed) {
      if (b.rect.contains(q)) return b;
    }
    return null;
  }

  GRow? _rowAt(GBox b, Offset p) {
    if (b.folded) return null;
    final q = toGraph(p);
    final i = ((q.dy - b.y - headH) / rowH).floor();
    return q.dy >= b.y + headH && i >= 0 && i < b.rows.length
        ? b.rows[i]
        : null;
  }

  /// Anschluss unter dem Zeiger. [wide]: beim Ablegen einer Verbindung zählt die ganze Zeile.
  LinkEnd? _hitSock(Offset p, {bool wide = false, bool? wantOut}) {
    final rad = math.max(9.0, 9 * k);
    for (final b in layout.boxes.reversed) {
      if (b.folded) continue;
      for (final r in b.rows) {
        if (r.kind != RowKind.input && r.kind != RowKind.output) continue;
        final out = r.kind == RowKind.output;
        if (wantOut != null && out != wantOut) continue;
        final c =
            toScreen(Offset(b.x + (out ? nodeW : 0), b.y + r.y + rowH / 2));
        final inRow = wide &&
            Rect.fromLTWH(b.x, b.y + r.y, nodeW, rowH).contains(toGraph(p));
        if ((c - p).distance <= rad || inRow) {
          return LinkEnd(b.id, r.key, r.sock!.type, out);
        }
      }
    }
    return null;
  }

  bool _fits(LinkEnd a, LinkEnd b) {
    if (a.out == b.out || a.type != b.type || a.owner == b.owner) return false;
    final from = a.out ? a : b, to = a.out ? b : a;
    // an der Bühne kommen nur Klänge an: eine Summe (Hall, Echo …) hat keine Position
    if (to.owner == 'stage' && !carriesVoices(g, l.catalog!, from.owner)) {
      return false;
    }
    return !(a.type == 'snd' && g.sndCycle(from.owner, to.owner));
  }

  // ------------------------------------------------------------------ Zeiger
  void _down(PointerDownEvent e) {
    if (l.catalog == null) return;
    final p = e.localPosition;
    if (e.kind == PointerDeviceKind.touch) {
      _touches[e.pointer] = p;
      if (_touches.length == 2) {
        final t = _touches.values.toList();
        if (_drag?.mode == _Mode.link && _drag!.replug) _commit();
        l.graphBusy = false;
        _drag = _Drag(_Mode.pinch, (t[0] + t[1]) / 2)
          ..tx0 = tx
          ..ty0 = ty
          ..k0 = k
          ..dist0 = math.max(20, (t[0] - t[1]).distance);
        setState(() {});
        return;
      }
    } else {
      _mouse = p;
    }
    if (_grab != null) {
      _endGrab(e.buttons != kSecondaryMouseButton);
      return;
    }
    if (_drag != null) return;
    final mouse = e.kind == PointerDeviceKind.mouse;
    if (mouse && e.buttons == kMiddleMouseButton) {
      _drag = _Drag(_Mode.pan, p)
        ..tx0 = tx
        ..ty0 = ty;
      return;
    }
    if (mouse && e.buttons == kSecondaryMouseButton) {
      if (HardwareKeyboard.instance.isControlPressed && !_locked) {
        _drag = _Drag(_Mode.cut, p)..pts = [p];
      }
      return;
    }
    final s = _locked ? null : _hitSock(p);
    if (s != null) {
      l.graphBusy = true;
      if (s.out) {
        _drag = _Drag(_Mode.link, p)..end = s;
      } else {
        // vom Eingang ziehen: bestehende Verbindung umstecken, sonst rückwärts verbinden
        final into = g.linksInto(s.owner, s.key);
        if (into.isNotEmpty) {
          final x = into.last;
          _snap();
          g.links.remove(x);
          _drag = _Drag(_Mode.link, p)
            ..end = LinkEnd('${x['from'][0]}', '${x['from'][1]}', s.type, true)
            ..replug = true;
        } else {
          _drag = _Drag(_Mode.link, p)..end = s;
        }
      }
      setState(() {});
      return;
    }
    final b = _hitBox(p);
    if (b != null) {
      final r = _rowAt(b, p);
      final gx = toGraph(p).dx - b.x;
      if (r != null && r.hasField && gx > 8 && gx < nodeW - 8) {
        return; // das Feld bedient sich selbst
      }
      final add = HardwareKeyboard.instance.isShiftPressed;
      setState(() {
        if (add) {
          sel.contains(b.id) ? sel.remove(b.id) : sel.add(b.id);
        } else if (!sel.contains(b.id)) {
          sel
            ..clear()
            ..add(b.id);
        }
        // gewählter Knoten nach vorn
        layout.boxes
          ..remove(b)
          ..add(b);
      });
      if (_locked) return;
      _drag = _Drag(_Mode.move, p)
        ..origin = {
          for (final id in sel.contains(b.id) ? sel : {b.id})
            if (layout.box(id) != null)
              id: Offset(layout.box(id)!.x, layout.box(id)!.y)
        }
        ..tapBox = b.id
        ..tapRow = r
        ..tapFold = r == null && gx < 24;
      return;
    }
    if (mouse) {
      _drag = _Drag(_Mode.box, p);
    } else {
      _drag = _Drag(_Mode.pan, p)
        ..tx0 = tx
        ..ty0 = ty;
    }
  }

  void _move(PointerMoveEvent e) {
    final p = e.localPosition;
    if (e.kind == PointerDeviceKind.touch) {
      _touches[e.pointer] = p;
    } else {
      _mouse = p;
    }
    final d = _drag;
    if (d == null) return;
    d.cur = p;
    if ((p - d.start).distance > 4) d.moved = true;
    switch (d.mode) {
      case _Mode.pinch:
        if (_touches.length < 2) return;
        final t = _touches.values.toList();
        final mid = (t[0] + t[1]) / 2;
        final nk = (d.k0 * (t[0] - t[1]).distance / d.dist0).clamp(0.25, 2.0);
        setState(() {
          tx = mid.dx - (d.start.dx - d.tx0) * (nk / d.k0);
          ty = mid.dy - (d.start.dy - d.ty0) * (nk / d.k0);
          k = nk;
        });
      case _Mode.pan:
        setState(() {
          tx = d.tx0 + p.dx - d.start.dx;
          ty = d.ty0 + p.dy - d.start.dy;
        });
      case _Mode.move:
        if (!d.moved) return;
        if (!l.graphBusy) {
          _snap();
          l.graphBusy = true;
        }
        final delta = (p - d.start) / k;
        setState(() {
          for (final e in d.origin.entries) {
            final b = layout.box(e.key);
            if (b != null) _setPos(b, e.value + delta);
          }
        });
      case _Mode.cut:
        d.pts.add(p);
        setState(() {});
      case _Mode.link:
      case _Mode.box:
        setState(() {});
    }
  }

  void _up(PointerEvent e) {
    _touches.remove(e.pointer);
    final d = _drag;
    if (d == null) return;
    if (d.mode == _Mode.pinch) {
      if (_touches.length < 2) setState(() => _drag = null);
      return;
    }
    _drag = null;
    final p = e.localPosition;
    switch (d.mode) {
      case _Mode.pan:
      case _Mode.pinch:
        break;
      case _Mode.box:
        final r = Rect.fromPoints(toGraph(d.start), toGraph(p));
        setState(() {
          if (!HardwareKeyboard.instance.isShiftPressed) sel.clear();
          if (d.moved) {
            sel.addAll([
              for (final b in layout.boxes)
                if (b.rect.overlaps(r)) b.id
            ]);
          }
        });
      case _Mode.move:
        if (d.moved) {
          l.graphBusy = false;
          _commit();
        } else {
          final b = layout.box(d.tapBox!);
          if (b != null && d.tapFold) {
            _toggleFold(b);
          } else if (b != null && d.tapRow?.kind == RowKind.action) {
            _action(b, d.tapRow!, p);
          } else if (b != null && d.tapRow?.kind == RowKind.group) {
            final key = '${b.id}/${d.tapRow!.key}';
            setState(() => openGroups.contains(key)
                ? openGroups.remove(key)
                : openGroups.add(key));
          } else if (!HardwareKeyboard.instance.isShiftPressed &&
              sel.length > 1) {
            setState(() => sel
              ..clear()
              ..add(d.tapBox!));
          }
        }
      case _Mode.cut:
        _cut(d.pts);
      case _Mode.link:
        l.graphBusy = false;
        final a = d.end!;
        final hit = _hitSock(p, wide: true, wantOut: !a.out);
        if (hit != null && _fits(a, hit)) {
          if (!d.replug) _snap();
          final from = a.out ? a : hit, to = a.out ? hit : a;
          g.link(from.owner, from.key, to.owner, to.key);
          _commit();
        } else if (d.replug) {
          _commit(); // herausgezogen = gelöst
        } else if (d.moved && _hitBox(p) == null) {
          setState(() {});
          addMenu(p,
              connect:
                  a); // ins Leere gezogen: passenden Knoten anlegen und verbinden
        } else {
          setState(() {});
        }
    }
  }

  void _signal(PointerSignalEvent e) {
    if (e is! PointerScrollEvent) return;
    final p = e.localPosition;
    final nk = (k * math.exp(-e.scrollDelta.dy * 0.0015)).clamp(0.25, 2.0);
    setState(() {
      tx = p.dx - (p.dx - tx) * (nk / k);
      ty = p.dy - (p.dy - ty) * (nk / k);
      k = nk;
    });
  }

  void _hover(PointerHoverEvent e) {
    _mouse = e.localPosition;
    final gr = _grab;
    if (gr == null) return;
    final delta = (_mouse! - _grabAt) / k;
    setState(() {
      for (final e in gr.entries) {
        final b = layout.box(e.key);
        if (b != null) _setPos(b, e.value + delta);
      }
    });
  }

  /// Punkte der Kurve einer Verbindung auf dem Bildschirm
  List<Offset> _curve(Offset a, Offset b) {
    final dx = math.max(40.0, (b.dx - a.dx).abs() * 0.5) * math.sqrt(k);
    final c1 = a + Offset(dx, 0), c2 = b - Offset(dx, 0);
    return [
      for (var i = 0; i <= 20; i++)
        () {
          final t = i / 20, u = 1 - t;
          return a * (u * u * u) +
              c1 * (3 * u * u * t) +
              c2 * (3 * u * t * t) +
              b * (t * t * t);
        }()
    ];
  }

  void _cut(List<Offset> pts) {
    bool cross(Offset a, Offset b, Offset c, Offset d) {
      double o(Offset p, Offset q, Offset r) =>
          (q.dx - p.dx) * (r.dy - p.dy) - (q.dy - p.dy) * (r.dx - p.dx);
      return o(a, b, c) * o(a, b, d) < 0 && o(c, d, a) * o(c, d, b) < 0;
    }

    final gone = <Map<String, dynamic>>[];
    for (final x in g.links) {
      final a = sockAt('${x['from'][0]}', true, '${x['from'][1]}');
      final b = sockAt('${x['to'][0]}', false, '${x['to'][1]}');
      if (a == null || b == null) continue;
      final c = _curve(a, b);
      var hit = false;
      for (var i = 0; i + 1 < c.length && !hit; i++) {
        for (var j = 0; j + 1 < pts.length && !hit; j++) {
          hit = cross(c[i], c[i + 1], pts[j], pts[j + 1]);
        }
      }
      if (hit) gone.add(x);
    }
    if (gone.isEmpty) {
      setState(() {});
      return;
    }
    _snap();
    g.links.removeWhere(gone.contains);
    _commit();
  }

  // ------------------------------------------------------------------ Hinzufügen
  /// Menü „Hinzufügen“ an der Stelle [at]. [connect]: offenes Ende einer Verbindung, die ins Leere
  /// gezogen wurde – es werden nur passende Knoten angeboten und gleich verbunden.
  Future<void> addMenu(Offset at, {LinkEnd? connect, bool grab = false}) async {
    final c = l.catalog;
    if (c == null || _locked) return;
    bool fitsDef(NodeDef d) =>
        connect == null ||
        (connect.out ? d.ins : d.outs).any((s) => s.type == connect.type);
    final shown = shownTargets(g, l).toSet();
    final items = <(String, String, String)>[
      // (Gruppe, Kennung, Name) – Klänge zuerst, sie braucht man am häufigsten
      for (final o in l.objs)
        if (!shown.contains(GraphDoc.tgt(o.id)) &&
            fitsDef(c.targets[o.isMic ? 'mic' : 'obj']!))
          ('Klänge', GraphDoc.tgt(o.id), o.id),
      for (final cat in c.cats)
        for (final d in c.nodes.values)
          if (d.cat == cat && fitsDef(d)) (cat, d.type, d.name),
      for (final id in fixedTargets)
        if (!shown.contains(id) &&
            c.targets[id] != null &&
            fitsDef(c.targets[id]!))
          ('Ziele', id, c.targets[id]!.name),
    ];
    final box = context.findRenderObject() as RenderBox;
    final global = box.localToGlobal(at);
    final pick = await showDialog<String>(
        context: context,
        barrierColor: Colors.transparent,
        builder: (_) => _AddDialog(items, global));
    if (pick == null || !mounted) return;
    _snap();
    final pos = toGraph(at) - const Offset(nodeW / 2, headH / 2);
    final NodeDef def;
    final String id;
    if (c.nodes.containsKey(pick)) {
      def = c.nodes[pick]!;
      final extra = switch (pick) {
        'curve' => {
            'keys': [
              [0, 0, 'smooth'],
              [g.len / 2, 1, 'smooth']
            ]
          },
        'path' => {
            'pts': [
              [-5, 10],
              [5, 10]
            ]
          },
        _ => <String, dynamic>{}
      };
      id = '${g.addRaw(pick, {
            ...def.defaults,
            ...extra
          }, pos.dx, pos.dy)['id']}';
    } else {
      def = targetDef(c, l, pick)!;
      id = pick;
      g.ui[id] = [pos.dx.roundToDouble(), pos.dy.roundToDouble()];
    }
    if (connect != null) {
      final s = (connect.out ? def.ins : def.outs)
          .firstWhere((s) => s.type == connect.type);
      connect.out
          ? g.link(connect.owner, connect.key, id, s.key)
          : g.link(id, s.key, connect.owner, connect.key);
    }
    sel
      ..clear()
      ..add(id);
    _commit();
    if (grab && connect == null) _startGrab();
  }

  // ------------------------------------------------------------------ Felder
  void _setTarget(GBox b, String key, double v) {
    final o = b.obj;
    if (o != null) {
      key == 'gain'
          ? l.send('${o.path}/gain', [v, 0.1])
          : l.send('/obj/${o.id}/$key', [v]);
    } else if (b.id == 'room') {
      l.send('/room/set', [key, v]);
    } else if (b.id == 'master') {
      l.send('/master/gain', [v]);
    }
  }

  double? _targetValue(GBox b, String key) {
    if (b.obj != null) return b.obj!.param(key);
    if (b.id == 'room') return l.roomP[key];
    if (b.id == 'master') return l.master;
    return null;
  }

  // ------------------------------------------------------------------ Plugin-Knoten
  /// Verbindungen in Regler lösen, die nicht mehr freigegeben sind
  void _dropFxLinks(String id, Set<int> keep) {
    for (final k in [...g.links]) {
      final nr = fxParamNr('${k['to'][1]}');
      if ('${k['to'][0]}' == id && nr != null && !keep.contains(nr)) {
        g.unlink(id, '${k['to'][1]}');
      }
    }
  }

  Future<void> _action(GBox b, GRow r, Offset at) async {
    if (_locked || b.node == null) return;
    final p = b.node!['p'] as Map<String, dynamic>;
    final box = context.findRenderObject() as RenderBox;
    final global = box.localToGlobal(at);
    switch (r.key) {
      case 'plugin':
        final items = <(String, String, String)>[
          if ('${p['plugin'] ?? ''}'.isNotEmpty) ('', '-', 'kein Plugin'),
          for (final x in l.plugins)
            (_pluginGroup('${x['category']}'), '${x['key']}', '${x['name']}'),
        ]..sort((a, b) => a.$1 == b.$1
            ? a.$3.toLowerCase().compareTo(b.$3.toLowerCase())
            : a.$1.compareTo(b.$1));
        final pick = await showDialog<String>(
            context: context,
            barrierColor: Colors.transparent,
            builder: (_) =>
                _AddDialog(items, global, hint: 'Plugin – suchen …'));
        if (pick == null || !mounted) return;
        final key = pick == '-' ? '' : pick;
        if (key == '${p['plugin'] ?? ''}') return;
        _snap();
        p['plugin'] = key;
        p['show'] = <int>[];
        _dropFxLinks(b.id, {});
        _commit();
      case 'expose':
        final f = l.nodeFx(b.id);
        if (f == null) return;
        final shown = [
          for (final x in (p['show'] as List?) ?? const []) gnum(x).toInt()
        ];
        final pick = await showDialog<List<int>>(
            context: context,
            barrierColor: Colors.transparent,
            builder: (_) => _ExposeDialog(
                [
                  for (final x in (f['params'] as List?) ?? const [])
                    '${(x as List)[0]}'
                ],
                shown,
                [
                  for (final x in (f['touched'] as List?) ?? const [])
                    gnum(x).toInt()
                ],
                global));
        if (pick == null || !mounted) return;
        _snap();
        p['show'] = pick;
        _dropFxLinks(b.id, pick.toSet());
        _commit();
      case 'editor':
        l.send('/ag/${b.id}/fx', ['editor', 'p', 1]);
    }
  }

  Widget _numField(GBox b, SockDef s) {
    final nr = b.isTarget ? null : fxParamNr(s.key);
    if (nr != null) {
      // Regler eines Plugins: der Wert steht im Plugin, nicht im Dokument
      final ps = l.nodeFx(b.id)?['params'] as List?;
      final has = ps != null && nr < ps.length;
      return DragField(
          key: Key('f:${b.id}:${s.key}'),
          spec: s,
          value: has ? gnum((ps[nr] as List)[1]) : 0,
          onChanged: _locked || !has
              ? null
              : (v) {
                  final x = v.clamp(0.0, 1.0);
                  l.send('/ag/${b.id}/fx', ['param', 'p', nr, x]);
                  setState(() => (ps[nr] as List)[1] = x);
                });
    }
    if (b.isTarget) {
      return DragField(
          key: Key('f:${b.id}:${s.key}'),
          spec: s,
          value: _targetValue(b, s.key) ?? 0,
          onChanged: _locked ? null : (v) => _setTarget(b, s.key, v));
    }
    final p = b.node!['p'] as Map<String, dynamic>;
    return DragField(
        key: Key('f:${b.id}:${s.key}'),
        spec: s,
        value: gnum(p[s.key], s.def ?? 0),
        onStart: () {
          _snap();
          l.graphBusy = true;
        },
        onChanged: _locked
            ? null
            : (v) {
                p[s.key] = v;
                _commit(now: false);
              },
        onEnd: () {
          l.graphBusy = false;
          _commit();
        });
  }

  Widget rowWidget(GBox b, GRow r) {
    switch (r.kind) {
      case RowKind.output:
        return Align(
            alignment: Alignment.centerRight,
            child: Text(r.label, style: fieldText, maxLines: 1));
      case RowKind.info:
        return Align(
            alignment: Alignment.centerLeft,
            child: Text(r.label,
                style: r.key == 'warn'
                    ? fieldDim.copyWith(color: ScColors.warn)
                    : fieldDim,
                maxLines: 1,
                overflow: TextOverflow.ellipsis));
      case RowKind.action:
        return Row(children: [
          Icon(
              switch (r.key) {
                'plugin' => Icons.extension_outlined,
                'editor' => Icons.open_in_new,
                _ => Icons.tune
              },
              size: 13,
              color: ScColors.textSecondary),
          const SizedBox(width: 5),
          Expanded(
              child: Text(r.label,
                  key: Key('act:${b.id}:${r.key}'),
                  style: fieldText,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis)),
        ]);
      case RowKind.group:
        return Row(children: [
          Icon(r.open ? Icons.arrow_drop_down : Icons.arrow_right,
              size: 16, color: ScColors.textSecondary),
          Text(r.label, style: fieldDim),
        ]);
      case RowKind.input:
        final s = r.sock!;
        if (r.hasField) return _numField(b, s);
        final live =
            r.linked && b.isTarget && s.isNum ? _targetValue(b, s.key) : null;
        return Row(children: [
          Expanded(
              child: Text(r.label,
                  style: r.linked ? fieldText : fieldDim,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis)),
          // Pegel: der Graph liefert den Wert, der eigene Regler bleibt als Trim obendrauf
          if (live != null)
            Text(s.key == 'gain' ? 'Trim ${s.show(live)}' : s.show(live),
                style: fieldDim),
        ]);
      case RowKind.param:
        final d = r.param!;
        final p = b.node!['p'] as Map<String, dynamic>;
        void set(Object? v) {
          _snap();
          p[d.key] = v;
          _commit();
        }
        final key = Key('f:${b.id}:${d.key}');
        return switch (d.kind) {
          'num' => _numField(b, d.asSock),
          'bool' => MiniCheck(
              key: key,
              label: d.name,
              value: (p[d.key] ?? d.def) == true,
              onChanged: _locked ? null : set),
          'sel' => MiniSelect(
              key: key,
              label: d.name,
              value: trimNumOrText(p[d.key] ?? d.def),
              options: [for (final e in d.options.entries) (e.key, e.value)],
              onChanged: _locked ? null : (v) => set(double.tryParse(v) ?? v)),
          _ => MiniSelect(
              key: key,
              label: d.name,
              value: '${p[d.key] ?? ''}',
              options: [for (final o in l.objs) (o.id, o.id)],
              onChanged: _locked ? null : set),
        };
    }
  }

  // ------------------------------------------------------------------ Aufbau
  @override
  Widget build(BuildContext context) {
    final c = l.catalog;
    if (c == null) {
      return Center(
          child: Column(mainAxisSize: MainAxisSize.min, children: [
        const Text('Der Knotenkatalog ist noch nicht geladen.'),
        const SizedBox(height: 8),
        TextButton(
            onPressed: l.connected ? l.loadCatalog : null,
            child: const Text('Neu laden')),
      ]));
    }
    final old = _drag != null || _grab != null ? layout : null;
    layout = GraphLayout(g, c, l, openGroups);
    if (old != null) {
      // Reihenfolge (gewählter Knoten vorn) über das Ziehen hinweg behalten
      final order = {for (final (i, b) in old.boxes.indexed) b.id: i};
      layout.boxes.sort(
          (a, b) => (order[a.id] ?? 1 << 20).compareTo(order[b.id] ?? 1 << 20));
    }
    return LayoutBuilder(builder: (context, box) {
      final wide = box.maxWidth >= 900 && showInspector;
      final canvasW = wide ? box.maxWidth - 300 : box.maxWidth;
      tlOpen = tlOpenSet ?? box.maxWidth >= 900;
      // Timeline: aufgeklappt ein gutes Drittel der Höhe (höchstens 260), sonst nur die Leiste
      final tlH = tlOpen
          ? math.min(260.0, math.max(150.0, box.maxHeight * 0.36))
          : 33.0;
      _size = Size(canvasW, box.maxHeight - tlH);
      if (!_fitted && layout.boxes.isNotEmpty) {
        _fitted = true;
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (mounted) fit();
        });
      }
      return Row(children: [
        SizedBox(
            width: canvasW,
            child: Column(children: [
              Expanded(child: _canvas()),
              SizedBox(height: tlH, child: TimelinePanel(this)),
            ])),
        if (wide)
          Container(
            width: 300,
            decoration: const BoxDecoration(
                color: ScColors.surface,
                border: Border(left: BorderSide(color: ScColors.divider))),
            child: _inspector(),
          ),
      ]);
    });
  }

  Widget _canvas() {
    final d = _drag;
    return ClipRect(
      child: Stack(children: [
        Positioned.fill(
          child: Listener(
            key: const Key('graphCanvas'),
            behavior: HitTestBehavior.opaque,
            onPointerDown: _down,
            onPointerMove: _move,
            onPointerUp: _up,
            onPointerCancel: _up,
            onPointerHover: _hover,
            onPointerSignal: _signal,
            child: Stack(clipBehavior: Clip.none, children: [
              Positioned.fill(
                  child: CustomPaint(
                      painter: _LinkPainter(
                          this, g.links.length, d?.cur, tx, ty, k))),
              for (final b in layout.boxes)
                Positioned(
                  left: tx + b.x * k,
                  top: ty + b.y * k,
                  child: Transform.scale(
                    scale: k,
                    alignment: Alignment.topLeft,
                    child: _NodeCard(this, b, sel.contains(b.id),
                        key: ValueKey('node:${b.id}')),
                  ),
                ),
              Positioned.fill(
                  child: IgnorePointer(
                      child: CustomPaint(
                          painter: _SockPainter(this, d?.cur, tx, ty, k)))),
            ]),
          ),
        ),
        Positioned(
          left: 10,
          top: 10,
          child: Row(children: [
            _ToolButton(
                key: const Key('graphAdd'),
                tip: 'Knoten hinzufügen (Umschalt+A)',
                icon: Icons.add,
                label: 'Knoten',
                onTap:
                    _locked ? null : () => addMenu(_size.center(Offset.zero))),
            const SizedBox(width: 6),
            _ToolButton(
                key: const Key('graphUndo'),
                tip: 'Rückgängig (Strg+Z)',
                icon: Icons.undo,
                onTap: _undo.isEmpty || _locked ? null : undo),
            const SizedBox(width: 6),
            _ToolButton(
                key: const Key('graphFit'),
                tip: 'Alles zeigen (Pos1)',
                icon: Icons.fit_screen,
                onTap: fit),
            if (sel.isNotEmpty) ...[
              const SizedBox(width: 6),
              _ToolButton(
                  key: const Key('graphDel'),
                  tip: 'Auswahl löschen (X)',
                  icon: Icons.delete_outline,
                  onTap: _locked ? null : deleteSelected),
            ],
          ]),
        ),
        if (layout.boxes.isEmpty)
          const Center(
              child: Text(
                  'Leerer Graph – mit „＋ Knoten“ oder Umschalt+A anfangen.',
                  style: TextStyle(color: ScColors.textSecondary))),
        if (_grab != null)
          const Positioned(
              left: 10,
              bottom: 10,
              child: Text('Greifen: Klick oder Enter übernimmt, Esc bricht ab',
                  style: TextStyle(color: ScColors.warn, fontSize: 12))),
      ]),
    );
  }

  Widget _inspector() {
    final b = sel.length == 1 ? layout.box(sel.first) : null;
    if (b == null) {
      return ListView(padding: const EdgeInsets.all(14), children: [
        StageHead(sel.isEmpty ? 'Graph' : '${sel.length} Knoten gewählt'),
        const StageNote(
            'Ausgang auf Eingang ziehen = verbinden. Vom Eingang wegziehen = lösen. '
            'Ins Leere ziehen = passenden Knoten anlegen.\n\n'
            'Felder: ziehen ändert den Wert (Umschalt = fein), antippen = eintippen.\n\n'
            'Umschalt+A hinzufügen · G greifen · X löschen · Umschalt+D duplizieren · '
            'H einklappen · A alles wählen · Alt+A nichts · Strg+Z rückgängig · '
            'Strg+Rechtsziehen Verbindungen schneiden · Mausrad Zoom · mittlere Taste schieben · '
            'Pos1 alles zeigen · N diese Leiste\n\n'
            'Timeline: Leertaste abspielen · Doppelklick Punkt setzen · Ziehen auf freier Fläche = Rahmen '
            '(Umschalt: dazu) · Umschalt+Klick Punkt dazu/weg · gewählte Punkte gemeinsam ziehen · '
            'T Übergang · X löschen · Strg+Mausrad Zoom (über dem Lineal ohne Strg) · Umschalt+Mausrad '
            'schieben · zwei Finger auf dem Lineal zoomen · Pos1 über der Timeline ganze Schleife · '
            'T bis „Bézier“: Griffe am gewählten Punkt ziehen (Alt: einzeln) · M über der Timeline Marker '
            'setzen, am Lineal ziehen, Klick springt hin, Rechtsklick umbenennen/löschen · Kurven auf '
            'dasselbe Ziel liegen in einer Spur (Pfeil im Kopf: einzeln)'),
      ]);
    }
    if (b.obj != null) {
      return ObjInspector(l, b.obj!,
          key: ValueKey('ginsp:${b.id}'), onClose: () => setState(sel.clear));
    }
    // alle Felder des Knotens, auch die im Knoten eingeklappten
    final full = GraphLayout(g, l.catalog!, l, {
      for (final s in b.def.ins)
        if (s.group.isNotEmpty) '${b.id}/${s.group}'
    }).box(b.id)!;
    String from(String key) => [
          for (final x in g.linksInto(b.id, key))
            layout.box('${x['from'][0]}')?.title ?? '${x['from'][0]}'
        ].join(', ');
    return ListView(
        padding: const EdgeInsets.fromLTRB(14, 8, 10, 16),
        children: [
          Row(children: [
            Expanded(
                child: Text(b.title,
                    key: const Key('nodeName'),
                    style: const TextStyle(
                        fontSize: 17, fontWeight: FontWeight.w600))),
            Text(b.sub,
                style: const TextStyle(
                    color: ScColors.textSecondary, fontSize: 12)),
          ]),
          if (b.def.tip.isNotEmpty) StageNote(b.def.tip),
          const SizedBox(height: 6),
          for (final r in full.rows)
            if (r.kind == RowKind.input || r.kind == RowKind.param)
              Padding(
                padding: const EdgeInsets.symmetric(vertical: 3),
                child: r.kind == RowKind.input && r.linked
                    ? Row(children: [
                        Expanded(
                            child: Text('${r.label}  ←  ${from(r.key)}',
                                style: fieldText,
                                overflow: TextOverflow.ellipsis)),
                        IconButton(
                            key: Key('unlink:${r.key}'),
                            tooltip: 'Verbindung lösen',
                            visualDensity: VisualDensity.compact,
                            iconSize: 16,
                            icon: const Icon(Icons.link_off),
                            onPressed: _locked
                                ? null
                                : () {
                                    _snap();
                                    g.links.removeWhere((x) =>
                                        '${x['to'][0]}' == b.id &&
                                        '${x['to'][1]}' == r.key);
                                    _commit();
                                  }),
                      ])
                    : rowWidget(full, r),
              ),
          const SizedBox(height: 10),
          Align(
            alignment: Alignment.centerLeft,
            child: TextButton.icon(
                onPressed: _locked ? null : deleteSelected,
                icon: const Icon(Icons.delete_outline, size: 18),
                label: Text(
                    b.isTarget ? 'Aus dem Graphen nehmen' : 'Knoten löschen')),
          ),
        ]);
  }
}

String trimNumOrText(Object? v) =>
    v is num ? trimNum(v.toDouble()) : '${v ?? ''}';

// ------------------------------------------------------------------ Knoten
class _NodeCard extends StatelessWidget {
  final GraphPaneState st;
  final GBox b;
  final bool selected;
  const _NodeCard(this.st, this.b, this.selected, {super.key});

  @override
  Widget build(BuildContext context) {
    final muted = b.obj?.mute == true;
    return Container(
      width: nodeW,
      height: b.height,
      decoration: BoxDecoration(
        color: const Color(0xF2303030),
        borderRadius: BorderRadius.circular(6),
        boxShadow: const [
          BoxShadow(color: Colors.black54, blurRadius: 6, offset: Offset(0, 2))
        ],
      ),
      // Rahmen obenauf, damit er den Zeilen keinen Platz nimmt
      foregroundDecoration: BoxDecoration(
        borderRadius: BorderRadius.circular(6),
        border: Border.all(
            color: selected ? Colors.white : const Color(0xFF151515),
            width: selected ? 1.5 : 1),
      ),
      clipBehavior: Clip.antiAlias,
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        Container(
          height: headH,
          color: b.isTarget ? const Color(0xFF3A3A3A) : b.color,
          padding: const EdgeInsets.only(left: 4, right: 8),
          child: Row(children: [
            Icon(b.folded ? Icons.arrow_right : Icons.arrow_drop_down,
                size: 18, color: Colors.white70),
            if (b.obj != null) ...[
              Container(
                  width: 9,
                  height: 9,
                  decoration:
                      BoxDecoration(color: b.color, shape: BoxShape.circle)),
              const SizedBox(width: 6),
            ],
            Expanded(
                child: Text(b.title,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                        fontSize: 13,
                        fontWeight: FontWeight.w600,
                        color: muted ? ScColors.textSecondary : Colors.white,
                        decoration:
                            muted ? TextDecoration.lineThrough : null))),
            if (b.sub.isNotEmpty) ...[
              const SizedBox(width: 6),
              ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: 80),
                  child: Text(b.sub,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                          fontSize: 11, color: Colors.white60))),
            ],
          ]),
        ),
        if (!b.folded)
          for (final r in b.rows)
            SizedBox(
              height: rowH,
              child: Padding(
                padding:
                    const EdgeInsets.symmetric(horizontal: 10, vertical: 2),
                child: st.rowWidget(b, r),
              ),
            ),
      ]),
    );
  }
}

class _ToolButton extends StatelessWidget {
  final String tip;
  final IconData icon;
  final String? label;
  final VoidCallback? onTap;
  const _ToolButton(
      {super.key,
      required this.tip,
      required this.icon,
      this.label,
      this.onTap});
  @override
  Widget build(BuildContext context) => Tooltip(
        message: tip,
        child: Material(
          color: ScColors.surface2.withValues(alpha: 0.92),
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(8)),
          clipBehavior: Clip.antiAlias,
          child: InkWell(
            onTap: onTap,
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 9),
              child: Row(mainAxisSize: MainAxisSize.min, children: [
                Icon(icon,
                    size: 19, color: onTap == null ? ScColors.textDim : null),
                if (label != null) ...[const SizedBox(width: 4), Text(label!)],
              ]),
            ),
          ),
        ),
      );
}

// ------------------------------------------------------------------ Zeichnen
class _LinkPainter extends CustomPainter {
  final GraphPaneState st;
  final int n;
  final Offset? cur;
  final double tx, ty, k;
  _LinkPainter(this.st, this.n, this.cur, this.tx, this.ty, this.k);

  @override
  void paint(Canvas canvas, Size size) {
    // Raster
    final grid = Paint()..color = const Color(0xFF1B1B1B);
    canvas.drawRect(
        Offset.zero & size, Paint()..color = const Color(0xFF121212));
    final step = 20 * k * (k < 0.6 ? 5 : 1);
    for (var x = tx % step; x < size.width; x += step) {
      canvas.drawRect(Rect.fromLTWH(x, 0, 1, size.height), grid);
    }
    for (var y = ty % step; y < size.height; y += step) {
      canvas.drawRect(Rect.fromLTWH(0, y, size.width, 1), grid);
    }
    void wire(Offset a, Offset b, String type,
        {bool dash = false, bool bundle = false}) {
      final pts = st._curve(a, b);
      final paint = Paint()
        ..style = PaintingStyle.stroke
        ..strokeCap = StrokeCap.round
        ..color = (sockColors[type] ?? Colors.grey)
            .withValues(alpha: dash ? 0.7 : 0.95)
        ..strokeWidth = (bundle
                ? 4.4
                : type == 'snd'
                    ? 2.6
                    : 1.8) *
            math.max(0.6, k);
      final shadow = Paint()
        ..style = PaintingStyle.stroke
        ..color = Colors.black54
        ..strokeWidth = paint.strokeWidth + 2;
      final path = Path()..moveTo(pts[0].dx, pts[0].dy);
      for (var i = 1; i < pts.length; i++) {
        if (dash && i.isEven) {
          path.moveTo(pts[i].dx, pts[i].dy);
        } else {
          path.lineTo(pts[i].dx, pts[i].dy);
        }
      }
      if (!dash) canvas.drawPath(path, shadow);
      canvas.drawPath(path, paint);
      // Bündel von Stimmen (Klänge mit Position): als Doppelader gezeichnet, eine Summe als einfache
      if (bundle) {
        canvas.drawPath(
            path,
            Paint()
              ..style = PaintingStyle.stroke
              ..color = const Color(0xFF121212)
              ..strokeWidth = paint.strokeWidth * 0.3);
      }
    }

    for (final x in st.g.links) {
      final a = st.sockAt('${x['from'][0]}', true, '${x['from'][1]}');
      final b = st.sockAt('${x['to'][0]}', false, '${x['to'][1]}');
      if (a == null || b == null) continue;
      final from = st.layout.box('${x['from'][0]}')!;
      final type = from.def.output('${x['from'][1]}')?.type ?? 'num';
      wire(a, b, type,
          bundle: type == 'snd' && carriesVoices(st.g, st.l.catalog!, from.id));
    }
    final d = st._drag;
    if (d == null) return;
    if (d.mode == _Mode.link && d.end != null) {
      final fixed = st.sockAt(d.end!.owner, d.end!.out, d.end!.key);
      if (fixed != null) {
        d.end!.out
            ? wire(fixed, d.cur, d.end!.type, dash: true)
            : wire(d.cur, fixed, d.end!.type, dash: true);
      }
    }
  }

  @override
  bool shouldRepaint(_LinkPainter old) => true;
}

class _SockPainter extends CustomPainter {
  final GraphPaneState st;
  final Offset? cur;
  final double tx, ty, k;
  _SockPainter(this.st, this.cur, this.tx, this.ty, this.k);

  @override
  void paint(Canvas canvas, Size size) {
    final edge = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1
      ..color = Colors.black;
    final d = st._drag;
    for (final b in st.layout.boxes) {
      if (b.folded) continue;
      for (final r in b.rows) {
        if (r.kind != RowKind.input && r.kind != RowKind.output) continue;
        final out = r.kind == RowKind.output;
        final c =
            st.toScreen(Offset(b.x + (out ? nodeW : 0), b.y + r.y + rowH / 2));
        final type = r.sock!.type;
        final hot = d?.mode == _Mode.link &&
            st._fits(d!.end!, LinkEnd(b.id, r.key, type, out)) &&
            (c - d.cur).distance < 30 * math.max(1, k);
        final fill = Paint()..color = sockColors[type] ?? Colors.grey;
        final s = 5.0 * math.max(0.6, k) * (hot ? 1.5 : 1);
        if (type == 'snd') {
          // Ton: eckig; als Eingang länglich, weil er mehrere Verbindungen addiert
          final rr = RRect.fromRectAndRadius(
              Rect.fromCenter(
                  center: c, width: s * 1.7, height: out ? s * 1.7 : s * 3),
              Radius.circular(s * 0.4));
          canvas.drawRRect(rr, fill);
          canvas.drawRRect(rr, edge);
        } else if (type == 'trig') {
          final p = Path()
            ..moveTo(c.dx, c.dy - s * 1.2)
            ..lineTo(c.dx + s * 1.2, c.dy)
            ..lineTo(c.dx, c.dy + s * 1.2)
            ..lineTo(c.dx - s * 1.2, c.dy)
            ..close();
          canvas.drawPath(p, fill);
          canvas.drawPath(p, edge);
        } else {
          canvas.drawCircle(c, s, fill);
          canvas.drawCircle(c, s, edge);
        }
      }
    }
    if (d == null) return;
    if (d.mode == _Mode.box && d.moved) {
      final r = Rect.fromPoints(d.start, d.cur);
      canvas.drawRect(r, Paint()..color = const Color(0x224FB3FF));
      canvas.drawRect(
          r,
          Paint()
            ..style = PaintingStyle.stroke
            ..color = const Color(0xFF4FB3FF));
    }
    if (d.mode == _Mode.cut && d.pts.length > 1) {
      final p = Path()..moveTo(d.pts[0].dx, d.pts[0].dy);
      for (final q in d.pts.skip(1)) {
        p.lineTo(q.dx, q.dy);
      }
      canvas.drawPath(
          p,
          Paint()
            ..style = PaintingStyle.stroke
            ..strokeWidth = 1.5
            ..color = ScColors.error);
    }
  }

  @override
  bool shouldRepaint(_SockPainter old) => true;
}

// ------------------------------------------------------------------ Menü „Hinzufügen“
/// Gruppe eines Plugins in der Auswahl, aus der VST3-Kategorie („Fx|Dynamics|Stereo“ → „Dynamics“)
String _pluginGroup(String category) {
  final parts = category.split('|').where((x) => x.isNotEmpty).toList();
  if (parts.isEmpty) return 'Plugins';
  return parts.length > 1 && parts.first == 'Fx' ? parts[1] : parts.first;
}

/// Regler eines Plugins freigeben: Liste mit Suche und Haken; im Plugin-Fenster zuletzt bewegte stehen oben
class _ExposeDialog extends StatefulWidget {
  final List<String> names;
  final List<int> shown, touched;
  final Offset at;
  const _ExposeDialog(this.names, this.shown, this.touched, this.at);
  @override
  State<_ExposeDialog> createState() => _ExposeDialogState();
}

class _ExposeDialogState extends State<_ExposeDialog> {
  String q = '';
  late final List<int> picked = [...widget.shown];

  @override
  Widget build(BuildContext context) {
    final size = MediaQuery.of(context).size;
    final n = widget.names.length;
    final order = [
      for (final i in widget.touched)
        if (i < n) i,
      for (var i = 0; i < n; i++)
        if (!widget.touched.contains(i)) i,
    ];
    final hits = [
      for (final i in order)
        if (q.isEmpty ||
            widget.names[i].toLowerCase().contains(q.toLowerCase()))
          i
    ];
    const w = 280.0;
    final h = math.min(460.0, size.height - 40);
    return Stack(children: [
      Positioned(
        left: widget.at.dx.clamp(8.0, math.max(8.0, size.width - w - 8)),
        top: widget.at.dy.clamp(8.0, math.max(8.0, size.height - h - 8)),
        width: w,
        child: ConstrainedBox(
            constraints: BoxConstraints(maxHeight: h),
            child: Material(
              color: const Color(0xFF242424),
              elevation: 12,
              borderRadius: BorderRadius.circular(8),
              clipBehavior: Clip.antiAlias,
              child: Column(mainAxisSize: MainAxisSize.min, children: [
                Padding(
                  padding: const EdgeInsets.fromLTRB(10, 8, 10, 4),
                  child: TextField(
                    key: const Key('exposeSearch'),
                    autofocus: true,
                    style: const TextStyle(fontSize: 14),
                    decoration: InputDecoration(
                        isDense: true,
                        hintText: 'Regler freigeben ($n) – suchen …',
                        prefixIcon: const Icon(Icons.search, size: 18),
                        prefixIconConstraints:
                            const BoxConstraints(minWidth: 28)),
                    onChanged: (v) => setState(() => q = v.trim()),
                  ),
                ),
                Flexible(
                  child: ListView(
                      shrinkWrap: true,
                      padding: const EdgeInsets.only(bottom: 4),
                      children: [
                        if (hits.isEmpty)
                          const Padding(
                              padding: EdgeInsets.all(12),
                              child: Text('Nichts Passendes.',
                                  style: TextStyle(
                                      color: ScColors.textSecondary))),
                        for (final i in hits)
                          InkWell(
                            key: Key('expose:$i'),
                            onTap: () => setState(() => picked.contains(i)
                                ? picked.remove(i)
                                : picked.add(i)),
                            child: Padding(
                              padding: const EdgeInsets.symmetric(
                                  horizontal: 10, vertical: 5),
                              child: Row(children: [
                                Icon(
                                    picked.contains(i)
                                        ? Icons.check_box
                                        : Icons.check_box_outline_blank,
                                    size: 18,
                                    color: picked.contains(i)
                                        ? ScColors.active
                                        : ScColors.textSecondary),
                                const SizedBox(width: 8),
                                Expanded(
                                    child: Text(widget.names[i],
                                        style: const TextStyle(fontSize: 14),
                                        overflow: TextOverflow.ellipsis)),
                                if (widget.touched.contains(i))
                                  const Text('bewegt',
                                      style: TextStyle(
                                          fontSize: 11,
                                          color: ScColors.textSecondary)),
                              ]),
                            ),
                          ),
                      ]),
                ),
                Padding(
                  padding: const EdgeInsets.fromLTRB(10, 2, 10, 8),
                  child: Row(children: [
                    Expanded(
                        child: Text('${picked.length} freigegeben',
                            style: const TextStyle(
                                fontSize: 12, color: ScColors.textSecondary))),
                    TextButton(
                        key: const Key('exposeOk'),
                        onPressed: () => Navigator.pop(context, picked),
                        child: const Text('Übernehmen')),
                  ]),
                ),
              ]),
            )),
      ),
    ]);
  }
}

class _AddDialog extends StatefulWidget {
  final List<(String, String, String)> items;
  final Offset at;
  final String hint;
  const _AddDialog(this.items, this.at, {this.hint = 'Hinzufügen – suchen …'});
  @override
  State<_AddDialog> createState() => _AddDialogState();
}

class _AddDialogState extends State<_AddDialog> {
  String q = '';

  @override
  Widget build(BuildContext context) {
    final size = MediaQuery.of(context).size;
    final hits = [
      for (final i in widget.items)
        if (q.isEmpty ||
            i.$3.toLowerCase().contains(q.toLowerCase()) ||
            i.$1.toLowerCase().contains(q.toLowerCase()))
          i
    ];
    const w = 250.0;
    final h = math.min(420.0, size.height - 40);
    String? last;
    return Stack(children: [
      Positioned(
        left: widget.at.dx.clamp(8.0, math.max(8.0, size.width - w - 8)),
        top: widget.at.dy.clamp(8.0, math.max(8.0, size.height - h - 8)),
        width: w,
        child: ConstrainedBox(
            constraints: BoxConstraints(maxHeight: h),
            child: Material(
              color: const Color(0xFF242424),
              elevation: 12,
              borderRadius: BorderRadius.circular(8),
              clipBehavior: Clip.antiAlias,
              child: Column(mainAxisSize: MainAxisSize.min, children: [
                Padding(
                  padding: const EdgeInsets.fromLTRB(10, 8, 10, 4),
                  child: TextField(
                    key: const Key('addSearch'),
                    autofocus: true,
                    style: const TextStyle(fontSize: 14),
                    decoration: InputDecoration(
                        isDense: true,
                        hintText: widget.hint,
                        prefixIcon: const Icon(Icons.search, size: 18),
                        prefixIconConstraints:
                            const BoxConstraints(minWidth: 28)),
                    onChanged: (v) => setState(() => q = v.trim()),
                    onSubmitted: (_) {
                      if (hits.isNotEmpty) {
                        Navigator.pop(context, hits.first.$2);
                      }
                    },
                  ),
                ),
                Flexible(
                  child: ListView(
                      shrinkWrap: true,
                      padding: const EdgeInsets.only(bottom: 6),
                      children: [
                        if (hits.isEmpty)
                          const Padding(
                              padding: EdgeInsets.all(12),
                              child: Text('Nichts Passendes.',
                                  style: TextStyle(
                                      color: ScColors.textSecondary))),
                        for (final i in hits) ...[
                          if (i.$1 != last)
                            Padding(
                              padding: const EdgeInsets.fromLTRB(12, 8, 12, 2),
                              child: Text((last = i.$1).toUpperCase(),
                                  style: const TextStyle(
                                      fontSize: 11,
                                      letterSpacing: 1,
                                      color: ScColors.textSecondary)),
                            ),
                          InkWell(
                            key: Key('add:${i.$2}'),
                            onTap: () => Navigator.pop(context, i.$2),
                            child: Padding(
                              padding: const EdgeInsets.symmetric(
                                  horizontal: 12, vertical: 7),
                              child: Align(
                                  alignment: Alignment.centerLeft,
                                  child: Text(i.$3,
                                      style: const TextStyle(fontSize: 14))),
                            ),
                          ),
                        ],
                      ]),
                ),
              ]),
            )),
      ),
    ]);
  }
}
