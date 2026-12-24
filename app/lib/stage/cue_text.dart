// Anzeige-Texte für Cues, wie im Browser-Pult (ui/js/showcore.js).
import 'package:material_ui/material_ui.dart';

import 'stage_link.dart';

class CueType {
  final String name;
  final IconData icon;
  final Color col;
  const CueType(this.name, this.icon, this.col);
}

/// Zeichen einer Cue-Art
class CueIcon extends StatelessWidget {
  final CueType type;
  final double size;
  const CueIcon(this.type, {super.key, this.size = 18});
  @override
  Widget build(BuildContext context) => Tooltip(
      message: type.name, child: Icon(type.icon, size: size, color: type.col));
}

const cueTypes = <String, CueType>{
  'audio': CueType('Audio', Icons.music_note, Color(0xFF4F8FD8)),
  'scene': CueType('Szene', Icons.blur_on, Color(0xFF3FB0A0)),
  'fade': CueType('Fade', Icons.trending_down, Color(0xFFB98CF0)),
  'stop': CueType('Stopp', Icons.stop, Color(0xFFE2574C)),
  'engine': CueType('Engine', Icons.memory, Color(0xFFC9733B)),
  'seq': CueType('Ablauf', Icons.timeline, Color(0xFFC9733B)),
  'ma3': CueType('MA3', Icons.lightbulb_outline, Color(0xFFE0C03A)),
  'osc': CueType('OSC', Icons.cell_tower, Color(0xFF5CC46A)),
  'midi': CueType('MIDI', Icons.piano, Color(0xFFD85A9A)),
  'msc': CueType('MSC', Icons.sync_alt, Color(0xFFD85A9A)),
  'wait': CueType('Warten', Icons.hourglass_empty, Color(0xFF8A93A2)),
  'memo': CueType('Notiz', Icons.sticky_note_2_outlined, Color(0xFF8A93A2)),
  'group': CueType('Gruppe', Icons.folder_outlined, Color(0xFF8FA3C8)),
  'start': CueType('Start', Icons.play_circle_outline, Color(0xFF5CC46A)),
  'goto': CueType('Gehe zu', Icons.subdirectory_arrow_right, Color(0xFF8FA3C8)),
};

CueType typeOf(Map<String, dynamic> c) =>
    cueTypes[c['type']] ?? const CueType('?', Icons.help_outline, Colors.grey);

/// „Danach“ eines Cues: null = wartet auf GO, sonst Zeichen und Erklärung
(IconData, String)? contOf(Map<String, dynamic> c) => switch (c['cont']) {
      'continue' => (Icons.south, 'nächster Cue startet mit'),
      'follow' => (
          Icons.vertical_align_bottom,
          'nächster folgt, wenn dieser fertig ist'
        ),
      _ => null
    };

String _s(Object? v) => v == null ? '' : '$v';
String _src(String s) => s.replaceFirst('src_', '').replaceFirst('lib:', '');

String cueName(Map<String, dynamic> c) {
  final n = _s(c['name']);
  if (n.isNotEmpty) return n;
  final alt = switch (c['type']) {
    'audio' => _src(_s(c['src'])),
    'scene' => _s(c['scene']),
    'seq' => _s(c['seq']),
    'ma3' => _s(c['cmd']),
    'osc' || 'engine' => _s(c['addr']),
    _ => '',
  };
  return alt.isNotEmpty ? alt : typeOf(c).name;
}

/// Nummer und Name, z. B. „3.1  Kaminfeuer“
String cueTitle(Map<String, dynamic> c) =>
    '${c['number'] ?? ''}  ${cueName(c)}'.trim();

/// Notiz ohne Nummer: Überschrift in der Liste („AKT 1“)
bool isHeading(Map<String, dynamic> c) =>
    c['type'] == 'memo' && _s(c['number']).isEmpty;

String cueInfo(StageLink l, Map<String, dynamic> c) {
  String ref(Object? id) {
    final t = l.cue(_s(id));
    return t == null ? '–' : '${t['number']} ${cueName(t)}'.trim();
  }

  String patch(Object? id) {
    final ps =
        ((l.doc?['settings']?['patches'] as List?) ?? const []).cast<Map>();
    for (final p in ps) {
      if (p['id'] == id) return _s(p['name']);
    }
    return _s(id).isEmpty ? 'kein Ziel' : _s(id);
  }

  num n(Object? v) => v is num ? v : num.tryParse(_s(v)) ?? 0;
  switch (c['type']) {
    case 'audio':
      return _s(c['src']).isEmpty
          ? 'kein Klang gewählt'
          : '${l.soundName(_s(c['src']))} · ${n(c['gain']).toStringAsFixed(0)} dB';
    case 'scene':
      return _s(c['scene']).isEmpty
          ? 'keine Szene gewählt'
          : '${c['scene']} · ${c['fade']} s';
    case 'fade':
      final o = _s(c['obj']);
      return '${o.isNotEmpty ? o : ref(c['target'])} → ${c['gain']} dB in ${c['time']} s${c['stop'] == true ? ', dann Stopp' : ''}';
    case 'stop':
      return _s(c['target']).isNotEmpty
          ? '${ref(c['target'])} · ${c['time']} s'
          : 'alle Cues · ${c['time']} s';
    case 'engine':
      return '${c['addr']} ${c['args']}';
    case 'seq':
      return _s(c['seq']).isEmpty ? 'kein Ablauf gewählt' : _s(c['seq']);
    case 'ma3':
      return '${patch(c['patch'])}: ${c['cmd']}';
    case 'osc':
      return '${patch(c['patch'])}: ${c['addr']} ${c['args']}';
    case 'midi':
      final k = {
            'note_on': 'Note an',
            'note_off': 'Note aus',
            'cc': 'Controller',
            'pc': 'Programm'
          }[c['kind']] ??
          '';
      return '$k Kanal ${c['ch']} · ${c['d1']}${c['kind'] == 'pc' ? '' : ' / ${c['d2']}'}';
    case 'msc':
      final cue = _s(c['cue']), list = _s(c['list']);
      return '${_s(c['cmd']).toUpperCase()}${cue.isNotEmpty ? ' Cue $cue' : ''}${list.isNotEmpty ? ' Liste $list' : ''} · Gerät ${c['dev']}';
    case 'wait':
      return '${c['time']} s';
    case 'group':
      return c['mode'] == 'all' ? 'alle zugleich' : 'der Reihe nach';
    case 'start':
    case 'goto':
      return ref(c['target']);
  }
  return '';
}

String fmtT(double s) {
  if (s < 0) s = 0;
  final m = s ~/ 60;
  return '$m:${(s - m * 60).toStringAsFixed(1).padLeft(4, '0')}';
}

/// Fortschritt eines laufenden Cues, zwischen zwei Meldungen hochgerechnet.
({bool pre, bool open, double el, double total, double frac}) progress(
    StageLink l, ActiveCue a) {
  final el = a.hold
      ? a.el
      : a.el + DateTime.now().difference(l.stateAt).inMilliseconds / 1000;
  if (a.state == 'pre') {
    return (
      pre: true,
      open: false,
      el: el,
      total: a.pre,
      frac: a.pre > 0 ? (el / a.pre).clamp(0.0, 1.0) : 1.0
    );
  }
  return (
    pre: false,
    open: a.dur < 0,
    el: el,
    total: a.dur,
    frac: a.dur > 0 ? (el / a.dur).clamp(0.0, 1.0) : 0.0
  );
}

String timeText(StageLink l, ActiveCue a) {
  final p = progress(l, a);
  if (p.pre) return '−${fmtT(p.total - p.el)}';
  if (p.open) return fmtT(p.el);
  return fmtT(p.total - p.el);
}

Color? parseColor(Object? v) {
  final s = _s(v);
  if (!s.startsWith('#') || (s.length != 7)) return null;
  final x = int.tryParse(s.substring(1), radix: 16);
  return x == null ? null : Color(0xFF000000 | x);
}

/// Anzeigename eines Klangobjekts: der Klang eines Audio-Cues heißt wie sein Cue, alles andere wie seine Kennung
String objName(StageLink l, String id) {
  if (!id.startsWith('cue_')) return id;
  final c = l.cue(id.substring(4));
  return c == null ? id : '${c['number']} ${cueName(c)}'.trim();
}

/// Cue, der nach dem Zeiger drankommt: Kinder einer „alle zugleich“-Gruppe und mitlaufende Cues einer Kette übersprungen
/// (wie im Server, `Runner::go`)
Map<String, dynamic>? cueAfter(StageLink l, Map<String, dynamic> c) {
  final list = l.cues;
  bool hidden(Map<String, dynamic> x) {
    final g = l.cue(_s(x['group']));
    return g != null && g['type'] == 'group' && g['mode'] != 'first';
  }

  final i = list.indexOf(c);
  if (i < 0) return null;
  if (c['type'] == 'goto') return l.cue(_s(c['target']));
  var chain = contOf(c) != null;
  final inFirst = c['type'] == 'group' && c['mode'] == 'first';
  var skipKid = inFirst; // „der Reihe nach“: das GO nimmt das erste Kind mit
  for (final x in list.skip(i + 1)) {
    if (hidden(x)) continue;
    if (skipKid && x['group'] == c['id']) {
      skipKid = false;
      chain = contOf(x) != null;
      continue;
    }
    if (!chain) return x;
    chain = contOf(x) != null;
  }
  return null;
}
