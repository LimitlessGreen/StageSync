// Steuergraph-Dokument in der App und die Bewegungen eines Objekts – wie ui/js/graphdoc.js und
// die Bewegungs-Knoten aus ui/js/nodes.js. Das Dokument bleibt roh (JSON-Maps), damit Felder, die
// die App nicht kennt (Knoten anderer Arten, Lage im Graph-Editor), unverändert zurückgehen.
import 'dart:convert';

/// Feld eines Bewegungs-Knotens: Zahl, Auswahl, Schalter oder Objekt.
class MotionField {
  final String key, kind, label, unit;
  final Object def;
  final double min, max, step;
  final Map<String, String> options;

  /// Eingang des Knotens (kann im Graphen verbunden sein, dann nicht von Hand)
  final bool input;
  const MotionField(this.key, this.kind, this.label, this.def,
      {this.min = -1e9,
      this.max = 1e9,
      this.step = 0.1,
      this.unit = '',
      this.options = const {},
      this.input = false});
}

/// Bewegungen, die der Inspektor anbietet (`MOTION` im Browser-Pult)
const motionNames = {
  'path': 'Pfad abfahren',
  'orbit': 'Kreisen',
  'randpos': 'Zufallspositionen',
  'wander': 'Umherwandern',
  'follow': 'Folgen',
};

/// Namen aller Bewegungs-Knoten (auch solche, die nur der Graph-Editor anlegt)
const motionNodeNames = {
  ...motionNames,
  'offset': 'Versetzen',
  'xy': 'x/y → Position',
};

const motionFields = <String, List<MotionField>>{
  'path': [
    MotionField('dur', 'num', 'Dauer je Runde', 20,
        min: 0.5, max: 3600, step: 0.5, unit: 's'),
    MotionField('mode', 'sel', 'Ablauf', 'pingpong', options: {
      'loop': 'im Kreis',
      'pingpong': 'hin und zurück',
      'once': 'einmal'
    }),
    MotionField('closed', 'bool', 'geschlossen', false),
    MotionField('smooth', 'bool', 'weiche Kurven', true),
  ],
  'orbit': [
    MotionField('rx', 'num', 'Radius quer', 10,
        min: 0, max: 500, step: 0.5, unit: 'm', input: true),
    MotionField('ry', 'num', 'Radius tief', 10,
        min: 0, max: 500, step: 0.5, unit: 'm', input: true),
    MotionField('period', 'num', 'Umlaufzeit', 20,
        min: 0.5, max: 3600, step: 0.5, unit: 's', input: true),
    MotionField('dir', 'sel', 'Richtung', 1,
        options: {'1': 'im Uhrzeigersinn', '-1': 'gegen den Uhrzeigersinn'}),
    MotionField('phase', 'num', 'Startstelle 0–1', 0,
        min: 0, max: 1, step: 0.05),
  ],
  'randpos': [
    MotionField('interval', 'num', 'Abstand', 8,
        min: 0.1, max: 600, step: 0.1, unit: 's', input: true),
    MotionField('glide', 'num', 'Gleitzeit', 0,
        min: 0, max: 120, step: 0.1, unit: 's', input: true),
    MotionField('shape', 'sel', 'Fläche', 'rect',
        options: {'rect': 'Rechteck', 'circle': 'Ellipse'}),
    MotionField('w', 'num', 'Breite', 20,
        min: 0, max: 2000, step: 0.5, unit: 'm'),
    MotionField('h', 'num', 'Tiefe', 20,
        min: 0, max: 2000, step: 0.5, unit: 'm'),
    MotionField('jitter', 'num', 'Unregelmäßigkeit', 0.3,
        min: 0, max: 1, step: 0.05),
  ],
  'wander': [
    MotionField('radius', 'num', 'Radius', 8,
        min: 0, max: 500, step: 0.5, unit: 'm', input: true),
    MotionField('period', 'num', 'Zeit je Abschnitt', 8,
        min: 0.5, max: 600, step: 0.5, unit: 's', input: true),
  ],
  'follow': [
    MotionField('target', 'obj', 'Ziel', ''),
    MotionField('lag', 'num', 'Trägheit', 0.5,
        min: 0, max: 20, step: 0.1, unit: 's', input: true),
  ],
};

/// Hinweis unter der Bewegung im Inspektor
String motionTip(String type, {bool trig = false}) => switch (type) {
      'path' =>
        'Punkte auf der Karte ziehen · zweimal auf die Linie tippen = neuer Punkt · '
            'Punkt lange drücken oder Rechtsklick = löschen',
      'orbit' => 'Mittelpunkt und Radien auf der Karte ziehen.',
      'wander' => 'Mittelpunkt und Radius auf der Karte ziehen.',
      'randpos' => trig
          ? 'Fläche auf der Karte ziehen. Bei jedem Sprung wird der Klang ausgelöst.'
          : 'Mittelpunkt und Größe der Fläche auf der Karte ziehen.',
      _ => '',
    };

typedef GNode = Map<String, dynamic>;

double _r(double v, [int d = 1]) {
  final f = d == 1 ? 10 : 100;
  return (v * f).round() / f;
}

double gnum(Object? v, [double def = 0]) =>
    v is num ? v.toDouble() : double.tryParse('$v') ?? def;

/// Der Steuergraph, wie ihn `/graph/state` liefert.
class GraphDoc {
  double len = 60;
  List<GNode> nodes = [];
  List<Map<String, dynamic>> links = [];
  Map<String, dynamic> ui = {};

  GraphDoc();

  factory GraphDoc.parse(String json) {
    final m = jsonDecode(json) as Map<String, dynamic>;
    final g = GraphDoc()..len = gnum(m['len'], 60);
    if (g.len <= 0) g.len = 60;
    g.nodes = [
      for (final n in (m['nodes'] as List?) ?? const [])
        if (n is Map) {...n.cast<String, dynamic>(), 'p': _map(n['p'])}
    ];
    g.links = [
      for (final k in (m['links'] as List?) ?? const [])
        if (k is Map && k['from'] is List && k['to'] is List)
          k.cast<String, dynamic>()
    ];
    g.ui = _map(m['ui']);
    return g;
  }

  static Map<String, dynamic> _map(Object? v) =>
      v is Map ? Map<String, dynamic>.from(v) : <String, dynamic>{};

  String toJson() =>
      jsonEncode({'len': len, 'nodes': nodes, 'links': links, 'ui': ui});

  static String tgt(String objId) => 'obj:$objId';
  static String _s(Object? v) => '$v';

  GNode? node(String id) {
    for (final n in nodes) {
      if (_s(n['id']) == id) return n;
    }
    return null;
  }

  Map<String, dynamic>? linkInto(String target, String sock) {
    for (final k in links) {
      if (_s(k['to'][0]) == target && _s(k['to'][1]) == sock) return k;
    }
    return null;
  }

  /// Gruppen für den Mischer: Knoten „Filter / Pegel“ in der Reihenfolge des Dokuments
  List<GNode> get groups => [
        for (final n in nodes)
          if (n['type'] == 'filter') n
      ];

  /// Was in den Ton-Eingang eines Knotens geht (Objekte ohne „obj:“)
  List<String> members(String id) => [
        for (final k in linksInto(id, 'snd'))
          _s(k['from'][0]).startsWith('obj:')
              ? _s(k['from'][0]).substring(4)
              : _s(k['from'][0])
      ];

  Iterable<Map<String, dynamic>> linksFrom(String id) =>
      links.where((k) => _s(k['from'][0]) == id);

  /// Knoten, der einen Objekt-Eingang treibt (oder null)
  GNode? driver(String objId, [String sock = 'pos']) {
    final k = linkInto(tgt(objId), sock);
    return k == null ? null : node(_s(k['from'][0]));
  }

  /// Objekte, deren Position der Graph bewegt
  Set<String> get driven => {
        for (final k in links)
          if (_s(k['to'][1]) == 'pos' && _s(k['to'][0]).startsWith('obj:'))
            _s(k['to'][0]).substring(4)
      };

  /// Neue Kennung: frei unter den Knoten und – falls ein Dokument Verbindungen ohne Knoten enthält – auch dort
  String _newId() {
    final used = {
      for (final k in links) ...[_s(k['from'][0]), _s(k['to'][0])]
    };
    var i = 1;
    while (node('n$i') != null || used.contains('n$i')) {
      i++;
    }
    return 'n$i';
  }

  GNode addNode(String type, Map<String, dynamic> p) {
    final d = <String, dynamic>{
      for (final f in motionFields[type] ?? const <MotionField>[])
        if (f.def != '') f.key: f.def,
    };
    final n = <String, dynamic>{
      'id': _newId(),
      'type': type,
      'p': {...d, ...p}
    };
    nodes.add(n);
    return n;
  }

  void removeNode(String id) {
    nodes.removeWhere((n) => _s(n['id']) == id);
    links.removeWhere((k) => _s(k['from'][0]) == id || _s(k['to'][0]) == id);
  }

  /// Ton-Eingänge: „Ton ein“ und der Sidechain am Plugin-Knoten; dort werden Verbindungen addiert
  static const sndSocks = {'snd', 'sc'};

  /// Verbinden. Steuerwerte: je Eingang nur eine Verbindung; Ton (`snd`, `sc`) wird addiert.
  void link(String from, String fromSock, String target, String sock) {
    links.removeWhere((k) =>
        _s(k['to'][0]) == target &&
        _s(k['to'][1]) == sock &&
        (!sndSocks.contains(sock) ||
            (_s(k['from'][0]) == from && _s(k['from'][1]) == fromSock)));
    links.add({
      'from': [from, fromSock],
      'to': [target, sock]
    });
  }

  /// Alle Verbindungen in einen Eingang (bei Ton können es mehrere sein)
  List<Map<String, dynamic>> linksInto(String target, String sock) => [
        for (final k in links)
          if (_s(k['to'][0]) == target && _s(k['to'][1]) == sock) k
      ];

  /// Würde from → target eine Ton-Schleife über Knoten bilden? Objekte unterbrechen
  /// (ihr Ausgang ist die Quelle, ihr Eingang die Verräumlichung).
  bool sndCycle(String from, String target) {
    if (node(from) == null || node(target) == null) return false;
    final seen = <String>{};
    final stack = [target];
    while (stack.isNotEmpty) {
      final cur = stack.removeLast();
      if (cur == from) return true;
      if (!seen.add(cur)) continue;
      for (final k in links) {
        final to = _s(k['to'][0]);
        if (_s(k['from'][0]) == cur &&
            sndSocks.contains(_s(k['to'][1])) &&
            node(to) != null) {
          stack.add(to);
        }
      }
    }
    return false;
  }

  /// Neuer Knoten mit fertigen Werten (der Graph-Editor nimmt die Vorgaben aus dem Katalog)
  GNode addRaw(String type, Map<String, dynamic> p, double x, double y) {
    final n = <String, dynamic>{
      'id': _newId(),
      'type': type,
      'p': p,
      'ux': x.roundToDouble(),
      'uy': y.roundToDouble()
    };
    nodes.add(n);
    return n;
  }

  /// Verbindung lösen; ein Steuer-Knoten ohne weitere Abnehmer fliegt mit raus.
  void unlink(String target, String sock) {
    final k = linkInto(target, sock);
    if (k == null) return;
    links.remove(k);
    final src = _s(k['from'][0]);
    final n = node(src);
    if (n != null && !_soundNode(n) && linksFrom(src).isEmpty) removeNode(src);
  }

  static bool _soundNode(GNode n) =>
      const {'fxchain', 'verb', 'echo', 'filter'}.contains(n['type']);

  /// Alle Verbindungen eines Objekts entfernen (beim Entfernen des Objekts).
  void removeObjLinks(String objId) {
    final t = tgt(objId);
    for (final k in [
      ...links.where((k) => _s(k['to'][0]) == t && _s(k['to'][1]) != 'snd')
    ]) {
      unlink(t, _s(k['to'][1]));
    }
    links.removeWhere((k) => _s(k['to'][0]) == t || _s(k['from'][0]) == t);
    ui.remove(t);
  }

  /// Bewegung eines Objekts setzen ('' = fest). Liefert Befehle, die zusätzlich an den
  /// Server gehen (Doppler aus bei Sprüngen …).
  List<(String, List<Object?>)> setMotion(
      {required String objId,
      required double x,
      required double y,
      required String kind,
      bool trig = false,
      String smode = '',
      List<String> others = const []}) {
    final cur = driver(objId);
    if (cur != null && cur['type'] == kind) return const [];
    final t = tgt(objId);
    unlink(t, 'pos');
    if (linkInto(t, 'trigger') != null) unlink(t, 'trigger');
    if (!motionNames.containsKey(kind)) return const [];
    final cx = _r(x), cy = _r(y);
    final p = switch (kind) {
      'path' => {
          'pts': [
            [cx, cy],
            [cx + 10, cy]
          ],
          'dur': 20,
          'mode': 'pingpong'
        },
      'orbit' => {'cx': cx, 'cy': cy, 'rx': 8, 'ry': 8, 'period': 20},
      'randpos' => {
          'cx': cx,
          'cy': cy,
          'w': 20,
          'h': 20,
          'interval': 8,
          'glide': 0
        },
      'wander' => {'cx': cx, 'cy': cy, 'radius': 6, 'period': 6},
      _ => {
          'target': others.isEmpty ? '' : others.first,
          'lag': 0.5,
        },
    };
    final n = addNode(kind, p);
    link(n['id'] as String, 'pos', t, 'pos');
    final out = <(String, List<Object?>)>[];
    if (kind == 'randpos') {
      out.add(('/obj/$objId/doppler', [0]));
      if (trig) {
        link(n['id'] as String, 'trig', t, 'trigger');
        if (smode == 'scatter') out.add(('/obj/$objId/density', [0]));
      }
    }
    return out;
  }
}

/// Punkte eines Pfads als veränderbare Liste [[x, y], …]
List<List<double>> pathPts(GNode n) {
  final p = n['p'] as Map<String, dynamic>;
  final raw = (p['pts'] as List?) ?? const [];
  final pts = [
    for (final q in raw)
      if (q is List && q.length >= 2) [gnum(q[0]), gnum(q[1])]
  ];
  p['pts'] = pts;
  return pts;
}

/// Bewegung als Ganzes verschieben (getriebenes Objekt auf der Karte gezogen).
bool shiftMotion(GNode n, double dx, double dy) {
  final p = n['p'] as Map<String, dynamic>;
  if (n['type'] == 'path') {
    p['pts'] = [
      for (final q in pathPts(n)) [_r(q[0] + dx, 2), _r(q[1] + dy, 2)]
    ];
    return true;
  }
  if (p.containsKey('cx') ||
      const ['orbit', 'randpos', 'wander'].contains(n['type'])) {
    p['cx'] = _r(gnum(p['cx']) + dx, 2);
    p['cy'] = _r(gnum(p['cy']) + dy, 2);
    return true;
  }
  return false;
}

/// Neuen Punkt in den Pfad einfügen: hinter dem Abschnitt, der (x, y) am nächsten liegt.
void insertPathPoint(GNode n, double x, double y) {
  final pts = pathPts(n);
  if (pts.isEmpty) return;
  final closed = (n['p'] as Map)['closed'] == true;
  var best = pts.length, bd = double.infinity;
  final segs = closed ? pts.length : pts.length - 1;
  for (var i = 0; i < segs; i++) {
    final a = pts[i], b = pts[(i + 1) % pts.length];
    final vx = b[0] - a[0], vy = b[1] - a[1];
    final l2 = vx * vx + vy * vy;
    final t = l2 == 0
        ? 0.0
        : (((x - a[0]) * vx + (y - a[1]) * vy) / l2).clamp(0.0, 1.0);
    final dx = x - a[0] - vx * t, dy = y - a[1] - vy * t;
    final d = dx * dx + dy * dy;
    if (d < bd) {
      bd = d;
      best = i + 1;
    }
  }
  pts.insert(best, [_r(x), _r(y)]);
}

/// Punkt am Ende anhängen, in Fortsetzung der letzten Richtung.
void appendPathPoint(GNode n) {
  final pts = pathPts(n);
  if (pts.isEmpty) return;
  final last = pts.last;
  final prev = pts.length > 1 ? pts[pts.length - 2] : [last[0] - 5, last[1]];
  var nx = last[0] + (last[0] - prev[0]) * 0.6;
  if (nx == last[0]) nx += 5;
  pts.add([_r(nx), _r(last[1] + (last[1] - prev[1]) * 0.6)]);
}

/// Weiche Kurve (Catmull-Rom) für die Vorschau auf der Karte – wie im Browser-Pult.
List<List<double>> catmull(List<List<double>> pts, bool closed) {
  final n = pts.length;
  List<double> at(int i) =>
      closed ? pts[((i % n) + n) % n] : pts[i.clamp(0, n - 1)];
  final out = <List<double>>[];
  final segs = closed ? n : n - 1;
  for (var i = 0; i < segs; i++) {
    final p0 = at(i - 1), p1 = at(i), p2 = at(i + 1), p3 = at(i + 2);
    for (var k = 0; k < 12; k++) {
      final t = k / 12, t2 = t * t, t3 = t2 * t;
      out.add([
        for (var d = 0; d < 2; d++)
          0.5 *
              (2 * p1[d] +
                  (p2[d] - p0[d]) * t +
                  (2 * p0[d] - 5 * p1[d] + 4 * p2[d] - p3[d]) * t2 +
                  (p3[d] - p0[d] + 3 * (p1[d] - p2[d])) * t3)
      ]);
    }
  }
  out.add(closed ? pts[0] : pts[n - 1]);
  return out;
}
