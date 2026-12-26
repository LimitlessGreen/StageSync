// Anzeige-Texte für Cues, wie im Browser-Pult (ui/js/showcore.js).
import 'package:material_ui/material_ui.dart';

import '../showcontrol/ui/design_system/sc_colors.dart';
import 'media.dart';
import 'stage_link.dart';
import 'video.dart';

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
      message: type.name,
      child: Icon(type.icon, size: size, color: ScColors.textSecondary));
}

/// Farben der Zeitbalken. Sie meiden die Zustandsfarben (grün, blau, gelb, rot), damit ein Balken nie wie „läuft“ aussieht.
const _ton = Color(0xFFB39CFF),
    _licht = Color(0xFFFFAD6B),
    _szene = Color(0xFFD3C4A2),
    _bild = Color(0xFFF29BD0),
    _netz = Color(0xFF9CC9CF),
    _grau = Color(0xFFA3A3A1);

const cueTypes = <String, CueType>{
  'audio': CueType('Audio', Icons.volume_up_outlined, _ton),
  'video': CueType('Bild', Icons.videocam_outlined, _bild),
  'scene': CueType('Szene', Icons.landscape_outlined, _szene),
  'fade': CueType('Fade', Icons.trending_down, _ton),
  'stop': CueType('Stopp', Icons.stop, _grau),
  'engine': CueType('Engine', Icons.memory, _netz),
  'seq': CueType('Ablauf', Icons.timeline, _szene),
  'ma3': CueType('MA3', Icons.lightbulb_outline, _licht),
  'osc': CueType('OSC', Icons.cell_tower, _netz),
  'midi': CueType('MIDI', Icons.piano, _netz),
  'msc': CueType('MSC', Icons.sync_alt, _netz),
  'wait': CueType('Warten', Icons.hourglass_empty, _grau),
  'memo': CueType('Notiz', Icons.description_outlined, _grau),
  'group': CueType('Gruppe', Icons.folder_outlined, _grau),
  'start': CueType('Start', Icons.play_circle_outline, _grau),
  'goto': CueType('Gehe zu', Icons.subdirectory_arrow_right, _grau),
  'pause': CueType('Anhalten', Icons.pause, _grau),
  'load': CueType('Laden', Icons.start, _grau),
  'devamp': CueType('Schleife verlassen', Icons.redo, _grau),
  'reset': CueType('Zurücksetzen', Icons.restart_alt, _grau),
  'arm': CueType('Scharf', Icons.toggle_on_outlined, _grau),
  'disarm': CueType('Unscharf', Icons.toggle_off_outlined, _grau),
  'target': CueType('Zielwechsel', Icons.ads_click, _grau),
};

CueType typeOf(Map<String, dynamic> c) =>
    cueTypes[c['type']] ?? const CueType('?', Icons.help_outline, Colors.grey);

/// „Danach“ eines Cues: null = wartet auf GO, sonst Zeichen und Erklärung
(IconData, String)? contOf(Map<String, dynamic> c) => switch (c['cont']) {
      'continue' => (
          Icons.south,
          num0(c['post']) > 0
              ? 'nächster Cue startet nach ${secs(c['post'])}'
              : 'nächster Cue startet mit'
        ),
      'follow' => (
          Icons.vertical_align_bottom,
          'nächster folgt, wenn dieser fertig ist'
        ),
      _ => null
    };

String _s(Object? v) => v == null ? '' : '$v';
String _src(String s) => s.startsWith('file:')
    ? mediaTitle(s)
    : s.replaceFirst('src_', '').replaceFirst('lib:', '');

double num0(Object? v, [double d = 0]) =>
    v is num ? v.toDouble() : double.tryParse(_s(v)) ?? d;

/// Zahl ohne überflüssige Nullen, mit Komma: 2 · 2,5 · 0,25
String numText(Object? v) {
  final t = num0(v).toStringAsFixed(2);
  return t
      .replaceFirst(RegExp(r'\.?0+$'), '')
      .replaceFirst('.', ',')
      .replaceFirst(RegExp(r'^-0$'), '0');
}

String secs(Object? v) => '${numText(v)} s';
String db(Object? v) {
  final x = num0(v);
  return x <= -60 ? 'aus' : '${numText(x)} dB'.replaceFirst('-', '−');
}

/// Gruppenarten: was beim Start mit dem Inhalt geschieht
const groupModes = [
  ('all', 'alle zugleich'),
  ('first', 'der Reihe nach'),
  ('playlist', 'Playlist'),
  ('random', 'zufällig einer'),
  ('one', 'nur der erste'),
];

/// zweites Auslösen, während der Cue schon läuft
const secondModes = [
  ('', 'neu starten'),
  ('none', 'nichts tun'),
  ('stop', 'ausblenden'),
  ('hardstop', 'sofort anhalten'),
  ('panic', 'langsam ausblenden (Zeit von „Alles aus“)'),
  ('devamp', 'Schleife verlassen'),
  ('next', 'nächster Titel (Playlist)'),
  ('prev', 'voriger Titel (Playlist)'),
];

const overModes = [
  ('', 'nichts'),
  ('peers', 'andere Cues der Gruppe'),
  ('list', 'andere Cues der Liste'),
  ('all', 'alle anderen Cues'),
];

/// Abschnitte einer Audio-Datei: (Anfang, Ende, Durchgänge), 0 = übersprungen, −1 = endlos.
/// Dieselbe Regel wie im Kern (`core/src/player.rs`, `segments`).
List<(double, double, int)> segments(Map<String, dynamic> c, double dur) {
  const minSeg = 0.05;
  var end = num0(c['end']);
  if (end <= 0 || end > dur) end = dur;
  final start =
      num0(c['start']).clamp(0.0, (end - minSeg).clamp(0.0, dur)).toDouble();
  final cut = <(double, int)>[(start, 1)];
  final marks = slicesOf(c)..sort((a, b) => a.$1.compareTo(b.$1));
  for (final (at, n) in marks) {
    if (at <= start + 1e-6) {
      cut[0] = (start, n);
    } else if (at < end - minSeg && at - cut.last.$1 >= minSeg) {
      cut.add((at, n));
    }
  }
  return [
    for (final (i, (a, n)) in cut.indexed)
      (a, i + 1 < cut.length ? cut[i + 1].$1 : end, n)
  ];
}

List<(double, int)> slicesOf(Map<String, dynamic> c) => [
      for (final x in (c['slices'] as List?) ?? const [])
        if (x is List && x.length >= 2) (num0(x[0]), num0(x[1]).toInt())
    ];

List<(double, double)> envOf(Map<String, dynamic> c) => [
      for (final x in (c['env'] as List?) ?? const [])
        if (x is List && x.length >= 2) (num0(x[0]), num0(x[1]))
    ];

/// Spieldauer eines Cues mit Datei in Sekunden; null = unbekannt, −1 = endlos
double? playTime(StageLink l, Map<String, dynamic> c) {
  final f = l.mediaOf(_s(c['src']));
  if (f == null || f.sec <= 0 || f.still) return null;
  var sum = 0.0;
  for (final (a, b, n) in segments(c, f.sec)) {
    if (n < 0) return -1;
    sum += (b - a) * n;
  }
  final loops = num0(c['loops'], 1).toInt();
  if (loops <= 0) return -1;
  final rate = num0(c['rate'], 1);
  return sum * loops / (rate <= 0 ? 1 : rate);
}

String _picAlt(Map<String, dynamic> c) => switch (picKind(c['src'])) {
      'file' => mediaTitle(_s(c['src'])),
      'text' => _s(c['text']).trim().replaceAll(RegExp(r'\s+'), ' '),
      'cam' => 'Kamera',
      'url' => 'Netzstrom',
      _ => 'Farbfläche'
    };

String cueName(Map<String, dynamic> c) {
  final n = _s(c['name']);
  if (n.isNotEmpty) return n;
  final alt = switch (c['type']) {
    'audio' => _src(_s(c['src'])),
    'video' => _picAlt(c),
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
      if (_s(c['src']).isEmpty) return 'kein Klang gewählt';
      final len = playTime(l, c);
      return [
        l.soundName(_s(c['src'])),
        if (len != null) len < 0 ? 'endlos' : fmtLen(len),
        db(c['gain']),
      ].join(' · ');
    case 'video':
      final m = l.mediaOf(_s(c['src']));
      final len = isMovie(m) ? playTime(l, c) : null;
      final dur = num0(c['dur']);
      return [
        picName(l, c),
        if (len != null)
          len < 0 ? 'endlos' : fmtLen(len)
        else if (!isMovie(m) && dur > 0)
          secs(dur),
        if (l.stages.length > 1) l.stageOf(c).name,
        if (num0(c['layer']) != 0) 'Ebene ${num0(c['layer']).toInt()}',
        if (c['hold'] == true) 'bleibt stehen',
      ].join(' · ');
    case 'scene':
      return _s(c['scene']).isEmpty
          ? 'keine Szene gewählt'
          : '${c['scene']} · ${secs(c['fade'])}';
    case 'fade':
      final o = _s(c['obj']);
      final to = c['rel'] == true
          ? 'um ${n(c['gain']) > 0 ? '+' : ''}${db(c['gain'])}'
          : '→ ${db(c['gain'])}';
      final p = [
        for (final e in ((c['pic'] as Map?) ?? const {}).entries)
          if (picKeys['${e.key}'] case (final n, _, final k, final u))
            '$n ${numText(num0(e.value) * k)} $u'
      ];
      if (p.isNotEmpty || c['only'] == 'pic') {
        final what = [
          o.isNotEmpty ? o : ref(c['target']),
          ...p,
          if (c['only'] != 'pic') db(c['gain']),
        ].join(' · ');
        return '$what in ${secs(c['time'])}${c['stop'] == true ? ', dann Stopp' : ''}';
      }
      return '${o.isNotEmpty ? o : ref(c['target'])} $to in ${secs(c['time'])}${c['stop'] == true ? ', dann Stopp' : ''}';
    case 'stop':
      return _s(c['target']).isNotEmpty
          ? '${ref(c['target'])} · ${secs(c['time'])}'
          : 'alle Cues · ${secs(c['time'])}';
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
      return secs(c['time']);
    case 'group':
      final m = groupModes.firstWhere((x) => x.$1 == c['mode'],
          orElse: () => groupModes.first);
      return [
        m.$2,
        if (c['mode'] == 'playlist') ...[
          if (c['shuffle'] == true) 'gemischt',
          if (c['loop'] == true) 'von vorn',
          if (n(c['xfade']) > 0) 'Überblenden ${secs(c['xfade'])}',
        ]
      ].join(' · ');
    case 'start':
    case 'goto':
    case 'arm':
    case 'disarm':
      return ref(c['target']);
    case 'pause':
      return _s(c['target']).isEmpty ? 'alle laufenden Cues' : ref(c['target']);
    case 'reset':
      return _s(c['target']).isEmpty ? 'ganze Show' : ref(c['target']);
    case 'load':
      final at = n(c['at']);
      return '${ref(c['target'])} · ${at < 0 ? '${secs(-at)} vor Schluss' : 'ab ${fmtLen(at.toDouble())}'}';
    case 'devamp':
      return '${ref(c['target'])}${c['next'] == true ? ', dann nächster Cue' : ''}${c['halt'] == true ? ', dann Stopp' : ''}';
    case 'target':
      return '${ref(c['target'])} zielt auf ${ref(c['to'])}';
  }
  return '';
}

/// Wirkung in Kurzform für Listen, in denen Name und Länge schon stehen: bei Ton der Pegel, sonst wie [cueInfo]
String cueShort(StageLink l, Map<String, dynamic> c) => switch (c['type']) {
      'audio' => db(c['gain']),
      'scene' =>
        _s(c['scene']).isEmpty ? 'keine Szene gewählt' : _s(c['scene']),
      'ma3' => _s(c['cmd']).isEmpty ? 'kein Befehl' : _s(c['cmd']),
      'wait' => '',
      _ => cueInfo(l, c)
    };

/// Länge: 3:25 · unter zehn Sekunden mit Zehntel (0:03,6)
String fmtLen(double s) {
  if (s < 9.95) return fmtT(s).replaceFirst(',0', '');
  final t = s.round(), m = t ~/ 60;
  String two(int x) => x.toString().padLeft(2, '0');
  return t >= 3600
      ? '${t ~/ 3600}:${two(m % 60)}:${two(t % 60)}'
      : '$m:${two(t % 60)}';
}

/// „3:25,4“, „12,5“ oder „1:02:03“ → Sekunden; null, wenn es keine Zeit ist
double? parseTime(String t) {
  var neg = false;
  var s = t.trim().replaceAll(',', '.').replaceAll('−', '-');
  if (s.startsWith('-')) {
    neg = true;
    s = s.substring(1);
  }
  if (s.isEmpty) return 0;
  var sum = 0.0;
  final parts = s.split(':');
  if (parts.length > 3) return null;
  for (final p in parts) {
    final x = double.tryParse(p.trim());
    if (x == null || x < 0) return null;
    sum = sum * 60 + x;
  }
  return neg ? -sum : sum;
}

/// Zeitpunkt zum Bearbeiten: 12,5 · 3:25,4
String timeField(double s) {
  if (s < 0) return '-${timeField(-s)}';
  if (s < 60) return numText(s);
  final m = s ~/ 60;
  final r = numText(s - m * 60);
  return '$m:${r.split(',').first.length < 2 ? '0' : ''}$r';
}

/// laufende Zeit: 1:05,3
String fmtT(double s) {
  final t = s < 0 ? 0 : (s * 10).floor();
  return '${t ~/ 600}:${(t ~/ 10 % 60).toString().padLeft(2, '0')},${t % 10}';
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

/// Cue, der nach dem Zeiger drankommt: was eine Gruppe selbst startet und mitlaufende Cues einer Kette übersprungen
/// (wie im Server, `Runner::go`)
Map<String, dynamic>? cueAfter(StageLink l, Map<String, dynamic> c) {
  final list = l.cuesOf(l.listOf(c));
  final i = list.indexOf(c);
  if (i < 0) return null;
  if (c['type'] == 'goto') return l.cue(_s(c['target']));
  var chain = contOf(c) != null;
  final inFirst = c['type'] == 'group' && c['mode'] == 'first';
  var skipKid = inFirst; // „der Reihe nach“: das GO nimmt das erste Kind mit
  for (final x in list.skip(i + 1)) {
    if (l.byGroup(x)) continue;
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

/// Wie lange ein Cue läuft: −1 = endlos, 0 = löst nur etwas aus, null = unbekannt oder ohne Dauer
double? cueLen(StageLink l, Map<String, dynamic> c) {
  switch (c['type']) {
    case 'wait' || 'fade' || 'stop':
      return num0(c['time']);
    case 'scene':
      return num0(c['fade']);
    case 'audio':
      if (_s(c['src']).startsWith('file:')) return playTime(l, c);
      final mode = l.sources
          .where((x) => x.$1 == _s(c['src']))
          .map((x) => x.$3)
          .firstOrNull;
      return mode == null || mode == 'oneshot' ? null : -1;
    case 'video':
      if (isMovie(l.mediaOf(_s(c['src'])))) {
        return c['hold'] == true ? -1 : playTime(l, c);
      }
      final d = num0(c['dur']);
      return d > 0 ? d : -1;
    case 'memo' || 'group':
      return null;
  }
  return 0;
}

/// Balken in der Zeitspalte: wann der Cue nach dem GO losgeht und wie lange er läuft (wie [cueLen])
typedef CueBar = ({double at, double len});

/// Balken aller Cues der gezeigten Liste, ab dem GO, das sie auslöst. Ketten rechnen wie der Server:
/// „startet mit“ ab dem Lauf, „folgt“ ab dem Ende, jeweils plus Nachlauf.
Map<String, CueBar> cueBars(StageLink l) {
  const never = double.infinity; // Vorgänger endet nie von selbst
  final out = <String, CueBar>{};
  final run = <String, double>{}, next = <String, double>{};
  for (final c in l.listCues) {
    final id = _s(c['id']), up = _s(c['group']);
    final base = run[up] ?? 0;
    final at = (next[up] ?? base) + num0(c['pre']);
    run[id] = at;
    final len = cueLen(l, c);
    if (len != null && at.isFinite) out[id] = (at: at, len: len);
    final end = len == null || len < 0 ? never : at + len;
    final g = up.isEmpty ? null : l.cue(up);
    final double? then = switch (g?['mode']) {
      null || 'first' => switch (c['cont']) {
          'continue' => at + num0(c['post']),
          'follow' => end + num0(c['post']),
          _ => null
        },
      'playlist' => end -
          (end.isFinite
              ? num0(g?['xfade']).clamp(0.0, (len ?? 0) / 2).toDouble()
              : 0),
      _ => null
    };
    then == null ? next.remove(up) : next[up] = then;
  }
  return out;
}

/// Zeiten, die schon vorher feststehen: geladene Stelle, Vorlauf, Blendzeit, Länge der Datei
String plannedText(StageLink l, Map<String, dynamic> c) {
  final at = l.loaded[c['id']];
  if (at != null) return 'ab ${fmtLen(at < 0 ? -at : at)}';
  final pre = num0(c['pre']) > 0 ? '+${numText(c['pre'])} s' : '';
  final len = switch (c['type']) {
    'fade' || 'wait' => '${numText(c['time'])} s',
    'scene' => '${numText(c['fade'])} s',
    'audio' || 'video' => switch (playTime(l, c)) {
        null => '',
        < 0 => 'endlos',
        final x => fmtLen(x)
      },
    _ => ''
  };
  return [pre, len].where((x) => x.isNotEmpty).join(' · ');
}

/// Farbe eines Cues; ist er schon gelaufen und hat eine zweite Farbe, dann diese
Color? cueColor(StageLink l, Map<String, dynamic> c) =>
    (l.ran.contains('${c['id']}') ? parseColor(c['color2']) : null) ??
    parseColor(c['color']);

/// Stelle in der Datei jetzt, zwischen zwei Meldungen hochgerechnet; null = spielt keine Datei
double? filePos(StageLink l, ActiveCue a) => a.pos < 0
    ? null
    : a.hold || a.state == 'pre'
        ? a.pos
        : a.pos +
            a.rate * DateTime.now().difference(l.stateAt).inMilliseconds / 1000;

/// Hat der laufende Cue eine Schleife, die man verlassen kann?
bool loopsOn(Map<String, dynamic> c) =>
    _s(c['src']).startsWith('file:') &&
    (num0(c['loops'], 1).toInt() != 1 ||
        slicesOf(c).any((x) => x.$2 < 0 || x.$2 > 1));
