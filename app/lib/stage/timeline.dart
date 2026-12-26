// Timeline unter dem Graph-Editor (nach Blender): die Szene ist eine Endlosschleife. Kurven-Knoten werden hier
// gezeichnet und bearbeitet, zeitgesteuerte Knoten (Pfad, Kreisen, Schwingung …) erscheinen mit ihrer Periode.
part of 'graph_editor.dart';

/// Knoten mit Periode und der Parameter, der sie hält
const tlPeriod = {
  'path': 'dur',
  'orbit': 'period',
  'randpos': 'interval',
  'clock': 'interval',
  'lfo': 'period',
  'noise': 'period',
  'rand': 'interval',
  'wander': 'period',
};
const tlInterp = {
  'smooth': 'weich',
  'lin': 'gerade',
  'hold': 'Stufe',
  'bez': 'Bézier'
};

/// Griff eines Punkts ([dt, dv] relativ zum Punkt; Stelle 3 = aus, 4 = ein) oder null
(double, double)? tlHandle(List k, int at) {
  final h = k.length > at ? k[at] : null;
  return h is List && h.length >= 2 ? (gnum(h[0]), gnum(h[1])) : null;
}

/// Bézier-Abschnitt wie `bez_eval` im Kern (Griffzeiten in den Abschnitt geklemmt, 40 Halbierungen)
double bezEval(double ta, double va, (double, double) p1, (double, double) p2,
    double tb, double vb, double tt) {
  final x1 = p1.$1.clamp(ta, tb), x2 = p2.$1.clamp(ta, tb);
  double cub(double a, double b, double c, double d, double u) {
    final m = 1 - u;
    return m * m * m * a +
        3 * m * m * u * b +
        3 * m * u * u * c +
        u * u * u * d;
  }

  var lo = 0.0, hi = 1.0;
  for (var i = 0; i < 40; i++) {
    final mid = 0.5 * (lo + hi);
    if (cub(ta, x1, x2, tb, mid) < tt) {
      lo = mid;
    } else {
      hi = mid;
    }
  }
  return cub(va, p1.$2, p2.$2, vb, 0.5 * (lo + hi));
}

const _tlHead = 150.0, _tlCurveH = 66.0, _tlPeriodH = 30.0, _tlRuler = 22.0;

/// Wert einer Kurve an der Stelle [tt] (wie `curve_eval` im Kern): Punkte [Zeit, Wert, Übergang]
double curveEval(List keys, double tt, double len, bool wrap) {
  (double, double, String) k(int i) {
    final e = keys[i] as List;
    return (
      gnum(e.isNotEmpty ? e[0] : 0),
      gnum(e.length > 1 ? e[1] : 0),
      e.length > 2 ? '${e[2]}' : 'lin'
    );
  }

  final n = keys.length;
  if (n == 0) return 0;
  if (n == 1) return k(0).$2;
  int? idx;
  for (var i = 0; i < n; i++) {
    if (k(i).$1 > tt) {
      idx = i;
      break;
    }
  }
  final (double, double, String) a, b;
  final double ta, tb;
  final edge = idx == null || idx == 0;
  final ia = edge ? n - 1 : idx - 1, ib = edge ? 0 : idx;
  if (idx == null) {
    (a, b) = (k(n - 1), k(0));
    (ta, tb) = (a.$1, b.$1 + len);
  } else if (idx == 0) {
    (a, b) = (k(n - 1), k(0));
    (ta, tb) = (a.$1 - len, b.$1);
  } else {
    (a, b) = (k(idx - 1), k(idx));
    (ta, tb) = (a.$1, b.$1);
  }
  if (edge && !wrap) return idx == null ? a.$2 : b.$2;
  final f = ((tt - ta) / math.max(tb - ta, 1e-6)).clamp(0.0, 1.0);
  return switch (a.$3) {
    'hold' => a.$2,
    'smooth' => a.$2 + (b.$2 - a.$2) * (0.5 - 0.5 * math.cos(math.pi * f)),
    'bez' => () {
        final th = (tb - ta) / 3;
        final o = tlHandle(keys[ia] as List, 3) ?? (th, 0.0);
        final i = tlHandle(keys[ib] as List, 4) ?? (-th, 0.0);
        return bezEval(ta, a.$2, (ta + o.$1, a.$2 + o.$2),
            (tb + i.$1, b.$2 + i.$2), tb, b.$2, tt);
      }(),
    _ => a.$2 + (b.$2 - a.$2) * f,
  };
}

bool _wrap(Map p) => !(p['wrap'] == false || p['wrap'] == 0);

String tlTime(double t) {
  final m = t ~/ 60, s = t - m * 60;
  final frac = (t * 10).round() % 10 != 0;
  return '$m:${s.toStringAsFixed(frac ? 1 : 0).padLeft(frac ? 4 : 2, '0')}';
}

/// Eine Spur: Kurve (Punkte) oder Knoten mit Periode
class TlLane {
  final GNode n;
  final String title, sub;

  /// Wertebereich der Kurve (vom verbundenen Regler, sonst „Anzeige von/bis“ des Knotens)
  final SockDef range;

  /// Kurzname (Regler am Ziel) und Ziel-Knoten (null: nicht verbunden); Farbe in einer gemeinsamen Spur
  final String short;
  final String? target;
  int color = 0;

  /// Höhe der Spur, in der die Kurve liegt (gemeinsame Spuren sind höher)
  double? rowH;
  TlLane(this.n, this.title, this.sub, this.range,
      {this.short = '', this.target});
  String get id => '${n['id']}';
  bool get curve => n['type'] == 'curve';
  double get height => rowH ?? (curve ? _tlCurveH : _tlPeriodH);
  List get keys => (n['p'] as Map)['keys'] is List
      ? (n['p'] as Map)['keys'] as List
      : const [];

  double y(double v, double h, {bool free = false}) {
    final r = range;
    final lo = r.min!, hi = r.max!;
    final f = r.log && lo > 0
        ? math.log(math.max(v, 1e-6) / lo) / math.log(hi / lo)
        : (v - lo) / (hi - lo);
    return 6 + (1 - (free ? f : f.clamp(0.0, 1.0))) * (h - 12);
  }

  /// Wert an der Höhe [y]; mit [free] auch außerhalb des Bereichs (für Bézier-Griffe)
  double v(double y, double h, {bool free = false}) {
    final r = range;
    final lo = r.min!, hi = r.max!;
    final f0 = 1 - (y - 6) / (h - 12);
    final f = free ? f0 : f0.clamp(0.0, 1.0);
    return r.log && lo > 0 ? lo * math.pow(hi / lo, f) : lo + f * (hi - lo);
  }
}

/// Eine Zeile der Timeline: eine Spur, bei mehreren Kurven auf dasselbe Ziel diese übereinander
class TlRow {
  final List<TlLane> lanes;
  TlRow(this.lanes);
  TlLane get first => lanes.first;
  bool get stacked => lanes.length > 1;
  String get id => stacked ? 'to:${first.target}' : first.id;
  double get height => first.height;
  String get title => stacked ? first.title.split(' · ').first : first.title;
  String get sub => stacked ? '${lanes.length} Kurven' : first.sub;
}

const tlColors = [
  Color(0xFF8FA3C8),
  Color(0xFFE0A63A),
  Color(0xFF5CC46A),
  Color(0xFFD46A8A),
  Color(0xFF62B8D9),
  Color(0xFFB58BE0),
];

/// Absolute Lage der Griffe des Punkts [i] (Zeit, Wert): aus (Stelle 3) gilt, wenn der Punkt Bézier ist,
/// ein (Stelle 4), wenn der Punkt davor Bézier ist. Ohne gespeicherten Griff: ein Drittel des Abschnitts, flach.
Map<int, (double, double)> tlHandles(List keys, int i, double len) {
  final n = keys.length;
  final out = <int, (double, double)>{};
  if (n < 2 || i < 0 || i >= n) return out;
  final k = keys[i] as List;
  final t = gnum(k[0]), v = gnum(k[1]);
  String kind(List x) => x.length > 2 ? '${x[2]}' : 'lin';
  if (kind(k) == 'bez') {
    final tn = i + 1 < n
        ? gnum((keys[i + 1] as List)[0])
        : gnum((keys[0] as List)[0]) + len;
    final h = tlHandle(k, 3) ?? ((tn - t) / 3, 0.0);
    out[3] = (t + h.$1, v + h.$2);
  }
  final pk = keys[i > 0 ? i - 1 : n - 1] as List;
  if (kind(pk) == 'bez') {
    final tp = i > 0 ? gnum(pk[0]) : gnum(pk[0]) - len;
    final h = tlHandle(k, 4) ?? (-(t - tp) / 3, 0.0);
    out[4] = (t + h.$1, v + h.$2);
  }
  return out;
}

extension GraphTimeline on GraphPaneState {
  /// Spuren aus dem Graphen: Kurven und Knoten mit Periode, nach Ziel sortiert
  List<TlLane> tlLanes() {
    final c = l.catalog!;
    final out = <TlLane>[];
    for (final n in g.nodes) {
      final ty = '${n['type']}';
      if (ty != 'curve' && !tlPeriod.containsKey(ty)) continue;
      final id = '${n['id']}';
      final link =
          g.linksFrom(id).where((k) => '${k['to'][1]}' != 'snd').firstOrNull;
      var title = 'nicht verbunden', short = '';
      String? target;
      SockDef? spec;
      if (link != null) {
        final to = '${link['to'][0]}', sock = '${link['to'][1]}';
        final box = layout.box(to);
        final def = g.node(to) != null
            ? c.nodes['${g.node(to)!['type']}']
            : targetDef(c, l, to);
        spec = def?.ins.where((s) => s.key == sock).firstOrNull;
        final sname = spec?.name ??
            box?.rows.where((r) => r.key == sock).firstOrNull?.label ??
            (sock.startsWith('fx.') ? 'Plugin-Regler' : sock);
        title = '${box?.title ?? to} · $sname';
        short = sname;
        target = to;
        if (sock.startsWith('fx.')) {
          spec = SockDef(sock, 'num', sname, min: 0, max: 1, fmt: 'pct');
        }
      }
      final p = n['p'] as Map;
      final SockDef range;
      if (spec != null && spec.ranged && spec.max! > spec.min!) {
        range = spec;
      } else {
        final lo = gnum(p['lo']), hi0 = gnum(p['hi'], 1);
        range = SockDef('val', 'num', '',
            min: lo, max: hi0 == lo ? lo + 1 : hi0, step: 0.01);
      }
      final name = c.nodes[ty]?.name ?? ty;
      final sub = ty == 'curve'
          ? name
          : '$name · ${trimNum(gnum(p[tlPeriod[ty]], 1))} s';
      out.add(TlLane(n, title, sub, range, short: short, target: target));
    }
    out.sort((a, b) => a.title.compareTo(b.title));
    return out;
  }

  /// Zeilen der Timeline: Kurven auf dasselbe Ziel liegen übereinander in einer Spur (außer in [tlSplit])
  List<TlRow> tlRows() {
    final rows = <TlRow>[];
    final byTarget = <String, TlRow>{};
    for (final ln in tlLanes()) {
      final to = ln.target;
      if (ln.curve && to != null && !tlSplit.contains(to)) {
        final r = byTarget[to];
        if (r != null) {
          ln.color = r.lanes.length;
          r.lanes.add(ln);
          continue;
        }
        rows.add(byTarget[to] = TlRow([ln]));
      } else {
        rows.add(TlRow([ln]));
      }
    }
    // gemeinsame Spuren: Platz für die Namen im Kopf (höchstens vier, danach „+n“)
    for (final r in rows) {
      if (!r.stacked) continue;
      final h = math.max(_tlCurveH, 24 + 13.0 * math.min(r.lanes.length, 4));
      for (final ln in r.lanes) {
        ln.rowH = h;
      }
    }
    // geteilte Ziele: Farben trotzdem nach Reihenfolge, damit man die Kurven wiedererkennt
    final split = <String, int>{};
    for (final r in rows) {
      final ln = r.lanes.first;
      if (r.lanes.length == 1 &&
          ln.target != null &&
          tlSplit.contains(ln.target)) {
        ln.color = split.update(ln.target!, (v) => v + 1, ifAbsent: () => 0);
      }
    }
    return rows;
  }

  /// Wie viele Kurven auf das Ziel [to] gehen
  int tlCurvesOn(String to) =>
      tlLanes().where((x) => x.curve && x.target == to).length;

  void tlAddCurve() {
    if (_locked) return;
    _snap();
    final def = l.catalog!.nodes['curve']!;
    var at =
        toGraph(_size.center(Offset.zero)) - const Offset(nodeW / 2, headH / 2);
    // nicht auf einen vorhandenen Knoten legen: nach unten rücken, bis der Kasten frei ist
    bool hits(Offset p) => layout.boxes.any((b) =>
        b.rect.inflate(6).overlaps(Rect.fromLTWH(p.dx, p.dy, nodeW, 110)));
    for (var n = 0; n < 60 && hits(at); n++) {
      at += const Offset(0, 20);
    }
    final n = g.addRaw(
        'curve',
        {
          ...def.defaults,
          'keys': [
            [0, 0, 'smooth'],
            [g.len / 2, 1, 'smooth']
          ]
        },
        at.dx,
        at.dy);
    sel
      ..clear()
      ..add('${n['id']}');
    tlKey = null;
    _commit();
  }

  /// Der aktive Punkt (zuletzt angeklickt) oder null
  List? get tlActive {
    final s = tlKey;
    final keys = s == null ? null : g.node(s.$1)?['p']?['keys'];
    return keys is List && s!.$2 < keys.length ? keys[s.$2] as List : null;
  }

  /// Gewählte Punkte, die es noch gibt, je Kurve (Kennung → Punkt-Liste der Kurve, gewählte Punkte)
  Map<String, (List, List<List>)> tlSelected() {
    final out = <String, (List, List<List>)>{};
    final act = tlActive;
    for (final n in g.nodes) {
      final keys = (n['p'] as Map?)?['keys'];
      if (n['type'] != 'curve' || keys is! List) continue;
      final hit = [
        for (final k in keys)
          if (k is List && (tlSel.contains(k) || identical(k, act))) k
      ];
      if (hit.isNotEmpty) out['${n['id']}'] = (keys, hit);
    }
    return out;
  }

  /// Gewählte Punkte löschen; in jeder Kurve bleibt mindestens einer
  void tlDeleteKey() {
    if (_locked) return;
    final s = tlSelected();
    if (s.values.every((e) => e.$1.length <= 1)) return;
    _snap();
    for (final (keys, hit) in s.values) {
      for (final k in hit) {
        if (keys.length > 1) keys.remove(k);
      }
    }
    tlKey = null;
    tlSel.clear();
    _commit();
  }

  /// Übergang der gewählten Punkte setzen (ohne Angabe nach dem aktiven: weich → gerade → Stufe → weich)
  void tlInterpKey([String? to]) {
    if (_locked) return;
    final all = [for (final e in tlSelected().values) ...e.$2];
    if (all.isEmpty) return;
    final k0 = tlActive ?? all.first;
    _snap();
    final cur = k0.length > 2 ? '${k0[2]}' : 'lin';
    final next = to ??
        const {
          'smooth': 'lin',
          'lin': 'hold',
          'hold': 'bez',
          'bez': 'smooth'
        }[cur] ??
        'smooth';
    for (final k in all) {
      if (k.length > 2) {
        k[2] = next;
      } else {
        k.add(next);
      }
    }
    _commit();
  }

  /// Sichtbarer Ausschnitt (Sekunden), an die Schleifenlänge angepasst; mindestens 0,5 s breit
  (double, double) tlView() {
    final len = g.len > 0 ? g.len : 60.0;
    var b = math.min(tlB ?? len, len);
    var a = tlA.clamp(0.0, len).toDouble();
    if (b - a < 0.5) {
      b = math.min(len, a + 0.5);
      a = math.max(0.0, b - 0.5);
    }
    return (a, b);
  }

  bool get tlZoomed {
    final (a, b) = tlView();
    return a > 0 || b < (g.len > 0 ? g.len : 60.0);
  }

  void tlShowAll() {
    tlA = 0;
    tlB = null;
  }

  /// Ausschnitt um die Stelle [at] (Sekunden) um [f] vergrößern (f > 1 = hinein) und um [shift] Sekunden schieben
  void tlZoom(double f, double at, [double shift = 0]) {
    final len = g.len > 0 ? g.len : 60.0;
    final (a, b) = tlView();
    final w = ((b - a) / f).clamp(0.5, len);
    var na = at - (at - a) * w / (b - a) + shift;
    na = na.clamp(0.0, len - w).toDouble();
    setTl(() {
      tlA = na;
      tlB = na + w >= len - 1e-6 ? null : na + w;
    });
  }

  /// Marker der Szene (`ui.markers` im Graph-Dokument: `[[Zeit, Name], …]`, nach der Zeit geordnet)
  List<List> get tlMarkers {
    final m = g.ui['markers'];
    if (m is! List) return const [];
    return [
      for (final x in m)
        if (x is List && x.isNotEmpty) x
    ];
  }

  /// Marker an der Stelle [t] setzen (Name M1, M2 …, ohne vorhandene zu wiederholen); gibt ihn zurück
  List tlAddMarker(double t) {
    _snap();
    final names = {for (final m in tlMarkers) m.length > 1 ? '${m[1]}' : ''};
    var i = tlMarkers.length + 1;
    while (names.contains('M$i')) {
      i++;
    }
    final m = <dynamic>[
      double.parse(t.clamp(0.0, g.len).toStringAsFixed(2)),
      'M$i'
    ];
    g.ui['markers'] = [...tlMarkers, m]
      ..sort((a, b) => gnum(a[0]).compareTo(gnum(b[0])));
    _commit();
    return m;
  }

  void tlSortMarkers() => g.ui['markers'] = [...tlMarkers]
    ..sort((a, b) => gnum(a[0]).compareTo(gnum(b[0])));

  void tlRenameMarker(List m, String name) {
    _snap();
    if (m.length > 1) {
      m[1] = name;
    } else {
      m.add(name);
    }
    _commit();
  }

  void tlDeleteMarker(List m) {
    _snap();
    g.ui['markers'] = [
      for (final x in tlMarkers)
        if (!identical(x, m)) x
    ];
    _commit();
  }

  /// Schleifenlänge (im Dokument; der Server übernimmt sie mit dem Graphen)
  void tlSetLen(double s, {bool now = false}) {
    g.len = s.clamp(2, 3600).toDouble();
    _commit(now: now);
  }
}

class TimelinePanel extends StatefulWidget {
  final GraphPaneState st;
  const TimelinePanel(this.st, {super.key});
  @override
  State<TimelinePanel> createState() => _TimelineState();
}

class _TimelineState extends State<TimelinePanel>
    with SingleTickerProviderStateMixin {
  late final Ticker _ticker;
  final _now = ValueNotifier<double>(0);
  // Ziehen eines Punkts / einer Periode
  List? _dragKey;
  TlLane? _dragLane;

  GraphPaneState get st => widget.st;
  StageLink get l => st.l;
  GraphDoc get g => st.g;
  double get len => g.len > 0 ? g.len : 60;

  /// Zeit ↔ x im sichtbaren Ausschnitt
  double tx(double t, double w) {
    final (a, b) = st.tlView();
    return (t - a) / (b - a) * w;
  }

  double xt(double x, double w) {
    final (a, b) = st.tlView();
    return a + x / w * (b - a);
  }

  // Rahmenauswahl (global) und gemeinsames Ziehen: Punkt → (Spur, Zeit, y in Bildpunkten) beim Aufsetzen
  final _bodyKey = GlobalKey();
  final _areaKeys = <String, GlobalKey>{};
  (Offset, Offset)? _box;
  bool _boxAdd = false;
  Offset? _moveFrom;
  List<(TlLane, List, double, double)> _moving = const [];

  // Zwei Finger auf dem Lineal: Breite und Mitte beim Aufsetzen
  double? _pinchW;
  double _pinchAt = 0;

  /// Mausrad: mit Strg (oder über dem Lineal) zoomen um die Maus, mit Umschalt schieben – sonst blättern die Spuren
  void _wheel(PointerSignalEvent e, double w, {bool ruler = false}) {
    if (e is! PointerScrollEvent) return;
    final hw = HardwareKeyboard.instance;
    final x = e.localPosition.dx - (ruler ? 0 : _tlHead);
    if (x < 0) return;
    final (a, b) = st.tlView();
    final dy = e.scrollDelta.dy != 0 ? e.scrollDelta.dy : e.scrollDelta.dx;
    if (hw.isShiftPressed) {
      GestureBinding.instance.pointerSignalResolver.register(e, (_) {
        st.tlZoom(1, a, dy / 400 * (b - a));
      });
    } else if (hw.isControlPressed || hw.isMetaPressed || ruler) {
      GestureBinding.instance.pointerSignalResolver.register(e, (_) {
        st.tlZoom(math.pow(1.0015, -dy).toDouble(), xt(x, w));
      });
    }
  }

  @override
  void initState() {
    super.initState();
    _ticker = createTicker((_) => _now.value = l.tlNow())..start();
  }

  @override
  void dispose() {
    _ticker.dispose();
    _now.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final open = st.tlOpen;
    return Container(
      key: const Key('timeline'),
      decoration: const BoxDecoration(
          color: ScColors.surface,
          border: Border(top: BorderSide(color: ScColors.divider))),
      child: Column(children: [
        _bar(open),
        if (open) Expanded(child: _body()),
      ]),
    );
  }

  Widget _bar(bool open) => LayoutBuilder(builder: (context, box) {
        // schmal (Handy): ohne Beschriftungen und Sprung an den Anfang
        final narrow = box.maxWidth < 560;
        return SizedBox(
          height: 32,
          child: Row(children: [
            IconButton(
                key: const Key('tlFold'),
                tooltip: open ? 'Timeline einklappen' : 'Timeline aufklappen',
                iconSize: 18,
                visualDensity: VisualDensity.compact,
                icon: Icon(open ? Icons.expand_more : Icons.expand_less),
                onPressed: () => st.setTl(() => st.tlOpenSet = !open)),
            IconButton(
                key: const Key('tlPlay'),
                tooltip: l.tlPlaying
                    ? 'Anhalten (Leertaste)'
                    : 'Abspielen (Leertaste)',
                iconSize: 20,
                visualDensity: VisualDensity.compact,
                color: l.tlPlaying ? ScColors.active : null,
                icon: Icon(l.tlPlaying ? Icons.pause : Icons.play_arrow),
                onPressed: st._locked ? null : () => l.tlPlay(!l.tlPlaying)),
            if (!narrow)
              IconButton(
                  key: const Key('tlStart'),
                  tooltip: 'An den Anfang',
                  iconSize: 18,
                  visualDensity: VisualDensity.compact,
                  icon: const Icon(Icons.skip_previous),
                  onPressed: st._locked ? null : () => l.tlSeek(0)),
            SizedBox(
              width: 52,
              child: ValueListenableBuilder<double>(
                  valueListenable: _now,
                  builder: (_, t, __) => Text(tlTime(t),
                      key: const Key('tlTime'),
                      style: fieldText.copyWith(
                          fontFeatures: const [FontFeature.tabularFigures()]))),
            ),
            SizedBox(
              width: 90,
              height: 22,
              child: DragField(
                  key: const Key('tlLen'),
                  spec: const SockDef('len', 'num', 'Länge',
                      min: 2, max: 3600, step: 1, unit: 's'),
                  value: len,
                  onStart: st._snap,
                  onChanged: st._locked ? null : (v) => st.tlSetLen(v),
                  onEnd: () => st.tlSetLen(len, now: true)),
            ),
            const Spacer(),
            if (st.tlZoomed)
              IconButton(
                  key: const Key('tlAll'),
                  tooltip: 'Ganze Schleife zeigen (Pos1 über der Timeline)',
                  iconSize: 18,
                  visualDensity: VisualDensity.compact,
                  icon: const Icon(Icons.zoom_out_map),
                  onPressed: () => st.setTl(st.tlShowAll)),
            if ((st.tlKey != null || st.tlSel.isNotEmpty) && !narrow) ...[
              Text(
                  st.tlSel.length > 1
                      ? '${st.tlSel.length} Punkte: X löschen · T Übergang'
                      : 'Punkt: X löschen · T Übergang',
                  style: fieldDim.copyWith(fontSize: 11)),
              const SizedBox(width: 8),
            ],
            IconButton(
                key: const Key('tlMarker'),
                tooltip: 'Marker an der Abspielstelle (M über der Timeline)',
                iconSize: 18,
                visualDensity: VisualDensity.compact,
                icon: const Icon(Icons.bookmark_add_outlined),
                onPressed: st._locked
                    ? null
                    : () => st.setTl(() => st.tlAddMarker(l.tlNow()))),
            TextButton.icon(
                key: const Key('tlAdd'),
                onPressed:
                    st._locked || l.catalog == null ? null : st.tlAddCurve,
                icon: const Icon(Icons.add, size: 16),
                label: Text(narrow ? '' : 'Kurve')),
            const SizedBox(width: 6),
          ]),
        );
      });

  Widget _body() {
    final rows = st.tlRows();
    return LayoutBuilder(builder: (context, box) {
      final w = math.max(50.0, box.maxWidth - _tlHead);
      final (va, vb) = st.tlView();
      return MouseRegion(
          onEnter: (_) => st.tlHover = true,
          onExit: (_) => st.tlHover = false,
          child: Listener(
              onPointerSignal: (e) => _wheel(e, w),
              child: Stack(key: _bodyKey, children: [
                Column(children: [
                  Row(children: [
                    const SizedBox(width: _tlHead),
                    SizedBox(width: w, height: _tlRuler, child: _ruler(w)),
                  ]),
                  Expanded(
                    child: rows.isEmpty
                        ? Padding(
                            padding: const EdgeInsets.all(12),
                            child: Text(
                                'Noch keine Spuren. „+ Kurve“ legt eine Kurve an (im Graphen mit einem Regler verbinden); '
                                'Bewegungen und Schwingungen erscheinen hier mit ihrer Dauer. Alles wiederholt sich '
                                'nach der Länge oben (${tlTime(len)}).',
                                style: fieldDim))
                        : ListView(
                            padding: EdgeInsets.zero,
                            // solange ein Punkt oder Griff gegriffen ist, blättert die Liste nicht
                            // (sonst gewinnt sie senkrechtes Ziehen)
                            physics: _grabbing ? const NeverScrollableScrollPhysics() : null,
                            children: [for (final r in rows) _lane(r, w)]),
                  ),
                ]),
                // Abspielkopf über Lineal und Spuren
                Positioned(
                  left: _tlHead,
                  top: 0,
                  bottom: 0,
                  width: w,
                  child: IgnorePointer(
                      child: CustomPaint(
                          painter: _HeadPainter(_now, va, vb,
                              [for (final m in st.tlMarkers) gnum(m[0])]))),
                ),
                if (_box != null) _boxOverlay(),
              ])));
    });
  }

  // Marker am Lineal: gewählter (zuletzt angefasster) und gezogener
  List? _mark;
  bool _markDrag = false;

  /// Stelle des Aufsetzens im Lineal (onScaleStart meldet sie erst nach der Ziehschwelle)
  double? _rulerDown;

  /// Marker unter der Stelle [x] im Lineal (± 7 Bildpunkte)
  List? _markAt(double x, double w) {
    List? best;
    var bd = 7.0;
    for (final m in st.tlMarkers) {
      final d = (tx(gnum(m[0]), w) - x).abs();
      if (d < bd) {
        bd = d;
        best = m;
      }
    }
    return best;
  }

  Future<void> _markMenu(List m, Offset at) async {
    if (st._locked) return;
    setState(() => _mark = m);
    final pick = await showMenu<String>(
      context: context,
      position: RelativeRect.fromLTRB(at.dx, at.dy, at.dx, at.dy),
      items: const [
        PopupMenuItem(
            key: Key('markRename'), value: 'name', child: Text('Umbenennen …')),
        PopupMenuItem(
            key: Key('markDelete'), value: '-', child: Text('Marker löschen')),
      ],
    );
    if (pick == null || !mounted) return;
    if (pick == '-') {
      st.setTl(() => st.tlDeleteMarker(m));
      return;
    }
    final name = await showDialog<String>(
        context: context,
        builder: (_) => _MarkerName(m.length > 1 ? '${m[1]}' : ''));
    if (name == null || !mounted) return;
    st.setTl(() => st.tlRenameMarker(m, name.trim()));
  }

  Widget _ruler(double w) {
    void seek(Offset p) => l.tlSeek(xt(p.dx, w).clamp(0.0, len - 0.01));
    final (a, b) = st.tlView();
    return Listener(
      onPointerSignal: (e) => _wheel(e, w, ruler: true),
      onPointerDown: (e) => _rulerDown = e.localPosition.dx,
      child: GestureDetector(
        key: const Key('tlRuler'),
        behavior: HitTestBehavior.opaque,
        onTapDown: st._locked
            ? null
            : (d) {
                // auf einem Marker: genau zu ihm springen
                final m = _markAt(d.localPosition.dx, w);
                if (m != null) {
                  setState(() => _mark = m);
                  l.tlSeek(gnum(m[0]).clamp(0.0, len - 0.01));
                } else {
                  seek(d.localPosition);
                }
              },
        onSecondaryTapUp: (d) {
          final m = _markAt(d.localPosition.dx, w);
          if (m != null) _markMenu(m, d.globalPosition);
        },
        onLongPressStart: (d) {
          final m = _markAt(d.localPosition.dx, w);
          if (m != null) _markMenu(m, d.globalPosition);
        },
        onScaleStart: (d) {
          _markDrag = false;
          if (d.pointerCount >= 2) {
            final (a, b) = st.tlView();
            _pinchW = b - a;
            _pinchAt = xt(d.localFocalPoint.dx, w);
          } else {
            _pinchW = null;
            if (st._locked) return;
            // Marker greifen (wo der Finger aufsetzte) und verschieben, sonst springen
            final m = _markAt(_rulerDown ?? d.localFocalPoint.dx, w);
            if (m != null) {
              st._snap();
              l.graphBusy = true;
              _markDrag = true;
              setState(() => _mark = m);
              return;
            }
            seek(d.localFocalPoint);
          }
        },
        onScaleUpdate: (d) {
          final pw = _pinchW;
          if (pw == null) {
            if (d.pointerCount != 1 || st._locked) return;
            final m = _mark;
            if (_markDrag && m != null) {
              m[0] = double.parse(xt(d.localFocalPoint.dx, w)
                  .clamp(0.0, len)
                  .toStringAsFixed(2));
              st.tlSortMarkers();
              st._commit(now: false);
              return;
            }
            seek(d.localFocalPoint);
            return;
          }
          // Breite aus dem Abstand der Finger, die Stelle unter den Fingern bleibt unter den Fingern
          final nw = (pw / math.max(0.05, d.horizontalScale)).clamp(0.5, len);
          final na = (_pinchAt - d.localFocalPoint.dx / w * nw)
              .clamp(0.0, len - nw)
              .toDouble();
          st.setTl(() {
            st.tlA = na;
            st.tlB = na + nw >= len - 1e-6 ? null : na + nw;
          });
        },
        onScaleEnd: (_) {
          _pinchW = null;
          if (_markDrag) {
            _markDrag = false;
            l.graphBusy = false;
            st._commit();
          }
        },
        child: CustomPaint(painter: _RulerPainter(a, b, st.tlMarkers, _mark)),
      ),
    );
  }

  /// Rahmen der Auswahl (im Körper der Timeline)
  Widget _boxOverlay() {
    final rb = _bodyKey.currentContext?.findRenderObject() as RenderBox?;
    if (rb == null) return const SizedBox();
    final r =
        Rect.fromPoints(rb.globalToLocal(_box!.$1), rb.globalToLocal(_box!.$2));
    return Positioned.fromRect(
      rect: r,
      child: IgnorePointer(
        child: Container(
          key: const Key('tlBox'),
          decoration: BoxDecoration(
              color: Colors.white.withValues(alpha: 0.06),
              border: Border.all(color: Colors.white70)),
        ),
      ),
    );
  }

  /// Rahmen fertig: alle Punkte darin wählen (mit Umschalt dazu), über alle Kurven-Spuren
  void _boxSelect(double w) {
    final box = _box;
    if (box == null) return;
    final r = Rect.fromPoints(box.$1, box.$2);
    st.setTl(() {
      if (!_boxAdd) {
        st.tlSel.clear();
        st.tlKey = null;
      }
      for (final row in st.tlRows()) {
        if (!row.first.curve) continue;
        final rb =
            _areaKeys[row.id]?.currentContext?.findRenderObject() as RenderBox?;
        if (rb == null || !rb.attached) continue;
        for (final ln in row.lanes) {
          for (final k in ln.keys) {
            final p = rb.localToGlobal(Offset(
                tx(gnum((k as List)[0]), w), ln.y(gnum(k[1]), ln.height)));
            if (r.contains(p)) st.tlSel.add(k);
          }
        }
      }
      _box = null;
    });
  }

  /// Die Kurve einer Zeile, auf der gearbeitet wird: gewählter Knoten, sonst die mit dem aktiven Punkt, sonst die erste
  TlLane _activeLane(TlRow row) =>
      row.lanes.where((x) => st.sel.contains(x.id)).firstOrNull ??
      row.lanes.where((x) => x.id == st.tlKey?.$1).firstOrNull ??
      row.first;

  void _selectNode(String id) => st.setTl(() {
        st.sel
          ..clear()
          ..add(id);
        st.tlKey = null;
        st.tlSel.clear();
      });

  Widget _lane(TlRow row, double w) {
    final ln = row.first;
    final on = row.lanes.any((x) => st.sel.contains(x.id));
    final to = ln.target;
    final canStack = ln.curve && to != null && st.tlCurvesOn(to) > 1;
    final head = GestureDetector(
      onTap: () => _selectNode(_activeLane(row).id),
      child: Container(
        width: _tlHead,
        height: row.height,
        padding: const EdgeInsets.only(left: 8),
        decoration: BoxDecoration(
            color: on ? ScColors.surface2 : null,
            border: const Border(
                bottom: BorderSide(color: ScColors.divider),
                right: BorderSide(color: ScColors.divider))),
        child: Row(children: [
          Expanded(
            child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  Text(row.title,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: fieldText.copyWith(fontSize: 11.5)),
                  if (!row.stacked)
                    Text(row.sub,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: fieldDim.copyWith(fontSize: 10.5))
                  else
                    // je Kurve ein Name in ihrer Farbe; Antippen wählt sie
                    for (final x
                        in row.lanes.take(row.lanes.length > 4 ? 3 : 4))
                      GestureDetector(
                        key: Key('tlCurve:${x.id}'),
                        onTap: () => _selectNode(x.id),
                        child: Text('● ${x.short}',
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: fieldDim.copyWith(
                                fontSize: 10.5,
                                color: tlColors[x.color % tlColors.length],
                                fontWeight: st.sel.contains(x.id)
                                    ? FontWeight.w700
                                    : null)),
                      ),
                  if (row.stacked && row.lanes.length > 4)
                    Text('+ ${row.lanes.length - 3} weitere',
                        style: fieldDim.copyWith(fontSize: 10.5)),
                ]),
          ),
          if (canStack)
            IconButton(
                key: Key('tlStack:$to'),
                tooltip: row.stacked
                    ? 'Kurven einzeln zeigen'
                    : 'Kurven übereinander in einer Spur',
                iconSize: 15,
                visualDensity: VisualDensity.compact,
                padding: EdgeInsets.zero,
                constraints: const BoxConstraints(minWidth: 24, minHeight: 24),
                icon: Icon(row.stacked ? Icons.unfold_more : Icons.unfold_less),
                onPressed: () => st.setTl(() => st.tlSplit.contains(to)
                    ? st.tlSplit.remove(to)
                    : st.tlSplit.add(to))),
        ]),
      ),
    );
    final area = SizedBox(
      key: _areaKeys.putIfAbsent(row.id, GlobalKey.new),
      width: w,
      height: row.height,
      child: ln.curve ? _curveArea(row, w) : _periodArea(ln, w),
    );
    return Container(
      key: Key('lane:${row.id}'),
      decoration: const BoxDecoration(
          border: Border(bottom: BorderSide(color: ScColors.divider))),
      child: Row(children: [head, area]),
    );
  }

  /// Nächster Punkt unter [p] in der Zeile; die aktive Kurve gewinnt bei Gleichstand
  (TlLane, int)? _hit(TlRow row, Offset p, double w) {
    final act = _activeLane(row);
    (TlLane, int)? best;
    var bd = 14.0;
    for (final ln in [act, ...row.lanes.where((x) => x != act)]) {
      final keys = ln.keys;
      for (var i = 0; i < keys.length; i++) {
        final k = keys[i] as List;
        final q = Offset(tx(gnum(k[0]), w), ln.y(gnum(k[1]), ln.height));
        final d = (q - p).distance;
        if (d < bd) {
          bd = d;
          best = (ln, i);
        }
      }
    }
    return best;
  }

  /// Griff des aktiven Punkts unter [p]: (Spur, Punkt, 3 = aus / 4 = ein)
  (TlLane, List, int)? _hitHandle(TlRow row, Offset p, double w) {
    final s = st.tlKey;
    if (s == null) return null;
    final ln = row.lanes.where((x) => x.id == s.$1).firstOrNull;
    if (ln == null || s.$2 >= ln.keys.length) return null;
    for (final e in tlHandles(ln.keys, s.$2, len).entries) {
      final q =
          Offset(tx(e.value.$1, w), ln.y(e.value.$2, ln.height, free: true));
      if ((q - p).distance < 10) return (ln, ln.keys[s.$2] as List, e.key);
    }
    return null;
  }

  /// Punkt wählen. Mit [add] (Umschalt) wie in Blender dazu bzw. wieder heraus; ohne Punkt: Auswahl aufheben.
  void _pick(TlRow row, (TlLane, int)? hit, {bool add = false}) => st.setTl(() {
        final ln = hit?.$1 ?? _activeLane(row);
        final i = hit?.$2;
        st.sel
          ..clear()
          ..add(ln.id);
        final k = i == null ? null : ln.keys[i] as List;
        if (!add) {
          st.tlSel.clear();
          st.tlKey = k == null ? null : (ln.id, i!);
          if (k != null) st.tlSel.add(k);
          return;
        }
        if (k == null) return;
        if (st.tlSel.remove(k)) {
          if (st.tlKey == (ln.id, i)) st.tlKey = null;
        } else {
          st.tlSel.add(k);
          st.tlKey = (ln.id, i!);
        }
      });

  bool get _shift => HardwareKeyboard.instance.isShiftPressed;

  /// Punkte nach der Zeit ordnen; der aktive Punkt behält seine Stelle in [tlKey]
  void _sort(TlLane ln, [List? k]) {
    final keys = ln.keys;
    final act = k ?? (st.tlKey?.$1 == ln.id ? st.tlActive : null);
    keys.sort((a, b) => gnum((a as List)[0]).compareTo(gnum((b as List)[0])));
    if (act != null) st.tlKey = (ln.id, keys.indexOf(act));
  }

  // Ziehen eines Bézier-Griffs: Spur, Punkt, Stelle (3/4)
  (TlLane, List, int)? _dragHandle;

  /// Griff [at] des Punkts [k] auf die Bildstelle [p] setzen. Ohne Alt bleibt der Gegengriff auf einer Linie
  /// (gleiche Länge in Bildpunkten wie vorher), wie „ausgerichtet“ in Blender.
  void _moveHandle(TlLane ln, List k, int at, Offset p, double w) {
    final h = ln.height;
    final t = gnum(k[0]), v = gnum(k[1]);
    final kp = Offset(tx(t, w), ln.y(v, h));
    // aus nur nach rechts, ein nur nach links
    final x = at == 3 ? math.max(p.dx, kp.dx) : math.min(p.dx, kp.dx);
    final pp = Offset(x, p.dy);
    double r2(double x) => double.parse(x.toStringAsFixed(3));
    // Griffe vor dem Ändern festhalten: ein fehlender „aus“ wird mit seiner bisherigen Lage gefüllt
    final i0 = ln.keys.indexOf(k);
    final before = tlHandles(ln.keys, i0, len);
    void put(int j, Offset q) {
      final hv = <dynamic>[
        r2(xt(q.dx, w) - t),
        r2(ln.v(q.dy, h, free: true) - v)
      ];
      if (k.length < 3) k.add('lin');
      if (j == 4 && k.length < 4) {
        final o = before[3];
        k.add(<dynamic>[
          o == null ? 0.0 : r2(o.$1 - t),
          o == null ? 0.0 : r2(o.$2 - v)
        ]);
      }
      if (k.length <= j) {
        k.add(hv);
      } else {
        k[j] = hv;
      }
    }

    put(at, pp);
    if (HardwareKeyboard.instance.isAltPressed) return;
    final other = before[at == 3 ? 4 : 3];
    if (other == null) return;
    final op = Offset(tx(other.$1, w), ln.y(other.$2, h, free: true));
    final d = pp - kp;
    if (d.distance < 1) return;
    put(at == 3 ? 4 : 3, kp - d / d.distance * (op - kp).distance);
  }

  bool _grabbing = false;

  Widget _curveArea(TlRow row, double w) {
    final h = row.height;
    final act = _activeLane(row);
    void grab(bool on) {
      if (_grabbing != on) setState(() => _grabbing = on);
    }

    return Listener(
        onPointerDown: (e) => grab(!st._locked &&
            (_hitHandle(row, e.localPosition, w) != null ||
                _hit(row, e.localPosition, w) != null)),
        onPointerUp: (_) => grab(false),
        onPointerCancel: (_) => grab(false),
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          // Punkt dort greifen, wo der Finger aufsetzt (nicht erst nach der Ziehschwelle)
          dragStartBehavior: DragStartBehavior.down,
          onTapUp: (d) =>
              _pick(row, _hit(row, d.localPosition, w), add: _shift),
          onDoubleTapDown: st._locked
              ? null
              : (d) {
                  // neuer Punkt (weich) an der Stelle, in der aktiven Kurve der Spur
                  final p = d.localPosition;
                  if (_hit(row, p, w) != null) return;
                  final ln = act;
                  st._snap();
                  final k = [
                    double.parse(
                        xt(p.dx, w).clamp(0.0, len).toStringAsFixed(2)),
                    double.parse(ln.v(p.dy, h).toStringAsFixed(3)),
                    'smooth'
                  ];
                  ln.keys.add(k);
                  _sort(ln, k);
                  st.sel
                    ..clear()
                    ..add(ln.id);
                  st.tlSel
                    ..clear()
                    ..add(k);
                  st._commit();
                },
          onDoubleTap: () {},
          onSecondaryTapUp: (d) =>
              _menu(row, _hit(row, d.localPosition, w), d.globalPosition),
          onLongPressStart: (d) =>
              _menu(row, _hit(row, d.localPosition, w), d.globalPosition),
          onPanStart: st._locked
              ? null
              : (d) {
                  final hh = _hitHandle(row, d.localPosition, w);
                  if (hh != null) {
                    st._snap();
                    l.graphBusy = true;
                    _dragHandle = hh;
                    return;
                  }
                  final hit = _hit(row, d.localPosition, w);
                  if (hit == null) {
                    // freie Stelle: Rahmen aufziehen (mit Umschalt zur Auswahl dazu)
                    _boxAdd = _shift;
                    setState(() => _box = (d.globalPosition, d.globalPosition));
                    return;
                  }
                  final (ln, i) = hit;
                  final k = ln.keys[i] as List;
                  // ungewählten Punkt greifen = nur ihn wählen; gewählten greifen = alle gewählten mitnehmen
                  if (!st.tlSel.contains(k)) _pick(row, hit);
                  st.setTl(() => st.tlKey = (ln.id, i));
                  st._snap();
                  l.graphBusy = true;
                  _dragKey = k;
                  _dragLane = ln;
                  _moveFrom = d.localPosition;
                  final lanes = {for (final x in st.tlLanes()) x.id: x};
                  _moving = [
                    for (final e in st.tlSelected().entries)
                      if (lanes[e.key] != null)
                        for (final q in e.value.$2)
                          (
                            lanes[e.key]!,
                            q,
                            gnum(q[0]),
                            lanes[e.key]!.y(gnum(q[1]), lanes[e.key]!.height)
                          )
                  ];
                },
          onPanUpdate: (d) {
            if (_box != null) {
              setState(() => _box = (_box!.$1, d.globalPosition));
              return;
            }
            final hd = _dragHandle;
            if (hd != null) {
              _moveHandle(hd.$1, hd.$2, hd.$3, d.localPosition, w);
              st._commit(now: false);
              return;
            }
            final from = _moveFrom;
            if (_dragKey == null || from == null) return;
            final p = d.localPosition;
            final dt = xt(p.dx, w) - xt(from.dx, w), dy = p.dy - from.dy;
            for (final (lane, q, t0, y0) in _moving) {
              q[0] = double.parse((t0 + dt).clamp(0.0, len).toStringAsFixed(2));
              q[1] =
                  double.parse(lane.v(y0 + dy, lane.height).toStringAsFixed(3));
            }
            for (final lane in {for (final m in _moving) m.$1}) {
              _sort(lane, lane.id == _dragLane?.id ? _dragKey : null);
            }
            st._commit(now: false);
          },
          onPanEnd: (_) {
            if (_box != null) {
              _boxSelect(w);
              return;
            }
            if (_dragHandle != null) {
              _dragHandle = null;
              l.graphBusy = false;
              st._commit();
              return;
            }
            if (_dragKey == null) return;
            _dragKey = null;
            _dragLane = null;
            _moveFrom = null;
            _moving = const [];
            l.graphBusy = false;
            st._commit();
          },
          child: CustomPaint(
              painter: _CurvePainter([
            // die aktive Kurve zuletzt, also obenauf
            for (final ln in [...row.lanes.where((x) => x != act), act])
              _CurveLayer(
                  ln.keys,
                  ln.range,
                  _wrap(ln.n['p'] as Map),
                  st.tlKey?.$1 == ln.id ? st.tlKey!.$2 : null,
                  {
                    for (var i = 0; i < ln.keys.length; i++)
                      if (st.tlSel.contains(ln.keys[i])) i
                  },
                  st.sel.contains(ln.id),
                  ln == act,
                  row.stacked ? tlColors[ln.color % tlColors.length] : null,
                  ln.y)
          ], len, st.tlView())),
        ));
  }

  Future<void> _menu(TlRow row, (TlLane, int)? hit, Offset at) async {
    if (hit == null || st._locked) return;
    final (ln, i) = hit;
    _pick(row, hit);
    final k = ln.keys[i] as List;
    final cur = k.length > 2 ? '${k[2]}' : 'lin';
    final hasHandles = k.length > 3;
    final pick = await showMenu<String>(
      context: context,
      position: RelativeRect.fromLTRB(at.dx, at.dy, at.dx, at.dy),
      items: [
        for (final e in tlInterp.entries)
          CheckedPopupMenuItem(
              key: Key('interp:${e.key}'),
              value: e.key,
              checked: e.key == cur,
              child: Text(e.value)),
        if (hasHandles)
          const PopupMenuItem(
              key: Key('keyFlat'),
              value: 'flat',
              child: Text('Griffe zurücksetzen')),
        const PopupMenuDivider(),
        PopupMenuItem(
            key: const Key('keyDelete'),
            value: '-',
            enabled: ln.keys.length > 1,
            child: const Text('Punkt löschen')),
      ],
    );
    if (pick == null || !mounted) return;
    if (pick == 'flat') {
      st._snap();
      k.removeRange(3, k.length);
      st._commit();
      return;
    }
    pick == '-' ? st.tlDeleteKey() : st.tlInterpKey(pick);
  }

  Widget _periodArea(TlLane ln, double w) {
    final ty = '${ln.n['type']}', key = tlPeriod[ty]!;
    final p = ln.n['p'] as Map;
    final color = l.catalog!.nodes[ty]?.cat == 'Bewegung'
        ? const Color(0xFF5CC46A)
        : const Color(0xFFE0A63A);
    void set(Offset at) {
      p[key] = double.parse(xt(at.dx, w).clamp(0.2, 3600.0).toStringAsFixed(1));
      st._commit(now: false);
    }

    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: () => _selectNode(ln.id),
      onHorizontalDragStart: st._locked
          ? null
          : (d) {
              st._snap();
              l.graphBusy = true;
              _dragLane = ln;
              _selectNode(ln.id);
              set(d.localPosition);
            },
      onHorizontalDragUpdate: (d) {
        if (_dragLane == ln) set(d.localPosition);
      },
      onHorizontalDragEnd: (_) {
        if (_dragLane == null) return;
        _dragLane = null;
        l.graphBusy = false;
        st._commit();
      },
      child: Tooltip(
        message: 'Ziehen: Dauer ändern',
        waitDuration: const Duration(milliseconds: 600),
        child: CustomPaint(
            painter: _PeriodPainter(
                math.max(0.05, gnum(p[key], 1)), len, st.tlView(), color)),
      ),
    );
  }
}

class _RulerPainter extends CustomPainter {
  final double a, b;
  final List<List> marks;
  final List? active;
  _RulerPainter(this.a, this.b, this.marks, this.active);
  @override
  void paint(Canvas c, Size s) {
    _ticks(c, s);
    // Marker: Dreieck unten am Lineal und Name daneben
    for (final m in marks) {
      final t = gnum(m[0]);
      if (t < a || t > b) continue;
      final x = (t - a) / (b - a) * s.width;
      final on = identical(m, active);
      final col = on ? const Color(0xFFFFA033) : const Color(0xFFF1F1EF);
      c.drawPath(
          Path()
            ..moveTo(x - 5, s.height - 9)
            ..lineTo(x + 5, s.height - 9)
            ..lineTo(x, s.height)
            ..close(),
          Paint()..color = col);
      final name = m.length > 1 ? '${m[1]}' : '';
      if (name.isEmpty) continue;
      final tp = TextPainter(
          text: TextSpan(
              text: name,
              style: TextStyle(
                  fontFamily: ScText.font,
                  fontSize: 9.5,
                  color: col,
                  fontWeight: FontWeight.w600)),
          textDirection: TextDirection.ltr,
          maxLines: 1)
        ..layout(maxWidth: 90);
      tp.paint(c, Offset(x + 6, s.height - 12));
    }
  }

  void _ticks(Canvas c, Size s) {
    const steps = [0.1, 0.25, 0.5, 1, 2, 5, 10, 15, 30, 60, 120, 300, 600];
    final span = b - a;
    final step = steps
        .firstWhere((x) => x / span * s.width > 44, orElse: () => 600)
        .toDouble();
    final line = Paint()..color = const Color(0xFF444446);
    for (var t = (a / step).ceil() * step; t <= b + 1e-6; t += step) {
      final x = (t - a) / span * s.width;
      c.drawLine(Offset(x, s.height - 8), Offset(x, s.height), line);
      final tp = TextPainter(
          text: TextSpan(
              text: tlTime(t),
              style: const TextStyle(
                  fontFamily: ScText.font,
                  fontSize: 10,
                  color: Color(0xFFA3A3A1))),
          textDirection: TextDirection.ltr)
        ..layout();
      tp.paint(c, Offset(x + 3, 1));
    }
  }

  @override
  bool shouldRepaint(_RulerPainter o) => true;
}

class _HeadPainter extends CustomPainter {
  final ValueNotifier<double> now;
  final double a, b;
  final List<double> marks;
  _HeadPainter(this.now, this.a, this.b, this.marks) : super(repaint: now);
  @override
  void paint(Canvas c, Size s) {
    // Marker: gestrichelte Linien über die Spuren (unter dem Lineal)
    final mp = Paint()
      ..color = const Color(0x66F1F1EF)
      ..strokeWidth = 1;
    for (final m in marks) {
      if (m < a || m > b) continue;
      final x = (m - a) / (b - a) * s.width;
      for (var y = _tlRuler; y < s.height; y += 8) {
        c.drawLine(Offset(x, y), Offset(x, math.min(y + 4, s.height)), mp);
      }
    }
    final t = now.value;
    if (t < a - 1e-6 || t > b + 1e-6) return; // außerhalb des Ausschnitts
    final x = (t - a) / (b - a) * s.width;
    c.drawLine(
        Offset(x, 0),
        Offset(x, s.height),
        Paint()
          ..color = const Color(0xFF5CB0FF)
          ..strokeWidth = 1.5);
    c.drawPath(
        Path()
          ..moveTo(x - 5, 0)
          ..lineTo(x + 5, 0)
          ..lineTo(x, 7)
          ..close(),
        Paint()..color = const Color(0xFF5CB0FF));
  }

  @override
  bool shouldRepaint(_HeadPainter o) =>
      o.a != a || o.b != b || !listEquals(o.marks, marks);
}

/// Eine Kurve zum Zeichnen; [color] nur in gemeinsamen Spuren
class _CurveLayer {
  final List keys;
  final SockDef range;
  final bool wrap, on, active;
  final int? selI;
  final Set<int> marked;
  final Color? color;
  final double Function(double, double, {bool free}) y;
  _CurveLayer(this.keys, this.range, this.wrap, this.selI, this.marked, this.on,
      this.active, this.color, this.y);
}

class _CurvePainter extends CustomPainter {
  final List<_CurveLayer> layers;
  final double len;
  final (double, double) view;
  _CurvePainter(this.layers, this.len, this.view);

  @override
  void paint(Canvas c, Size s) {
    final h = s.height, w = s.width;
    final lab = TextStyle(
        fontSize: 9.5, color: ScColors.textSecondary.withValues(alpha: 0.7));
    void label(String t, double yy) {
      (TextPainter(
              text: TextSpan(text: t, style: lab),
              textDirection: TextDirection.ltr)
            ..layout())
          .paint(c, Offset(3, yy));
    }

    // Beschriftung nach der aktiven (obersten) Kurve
    final top = layers.last;
    label(top.range.show(top.range.max!), 1);
    label(top.range.show(top.range.min!), h - 13);
    final (a, b) = view;
    double px(double t) => (t - a) / (b - a) * w;
    for (final ly in layers) {
      _paintLayer(c, ly, w, h, a, b, px);
    }
  }

  void _paintLayer(Canvas c, _CurveLayer ly, double w, double h, double a,
      double b, double Function(double) px) {
    final keys = ly.keys, y = ly.y;
    final base = ly.color ?? const Color(0xFF8FA3C8);
    final dim = !ly.active;
    final n = math.max(40, (w / 3).round());
    final path = Path();
    for (var i = 0; i <= n; i++) {
      final t = a + i / n * (b - a);
      final yy = y(curveEval(keys, math.min(t, len - 1e-4), len, ly.wrap), h);
      i == 0 ? path.moveTo(0, yy) : path.lineTo(px(t), yy);
    }
    c.drawPath(
        path,
        Paint()
          ..style = PaintingStyle.stroke
          ..strokeWidth = ly.on ? 2 : (dim ? 1.2 : 1.6)
          ..color = dim ? base.withValues(alpha: 0.55) : base);
    for (var i = 0; i < keys.length; i++) {
      final k = keys[i] as List;
      final p = Offset(px(gnum(k[0])), y(gnum(k[1]), h));
      if (p.dx < -8 || p.dx > w + 8) continue; // außerhalb des Ausschnitts
      final kind = k.length > 2 ? '${k[2]}' : 'lin';
      final sel = i == ly.selI || ly.marked.contains(i);
      final fill = Paint()
        ..color = sel
            ? const Color(0xFFFFA033)
            : kind == 'hold'
                ? const Color(0xFF101011)
                : kind == 'lin'
                    ? base
                    : kind == 'bez'
                        ? const Color(0xFFC9C9C7)
                        : const Color(0xFFF1F1EF);
      final edge = Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = 2
        ..color = sel ? Colors.white : base;
      // Raute wie die Schlüsselbilder in Blender (Bézier: rund)
      final r = sel ? 6.0 : (dim ? 4.0 : 5.0);
      if (kind == 'bez') {
        c.drawCircle(p, r - 0.5, fill);
        c.drawCircle(p, r - 0.5, edge);
      } else {
        final d = Path()
          ..moveTo(p.dx, p.dy - r)
          ..lineTo(p.dx + r, p.dy)
          ..lineTo(p.dx, p.dy + r)
          ..lineTo(p.dx - r, p.dy)
          ..close();
        c.drawPath(d, fill);
        c.drawPath(d, edge);
      }
    }
    // Griffe am aktiven Punkt
    final si = ly.selI;
    if (si == null || si >= keys.length) return;
    final k = keys[si] as List;
    final kp = Offset(px(gnum(k[0])), y(gnum(k[1]), h));
    for (final e in tlHandles(keys, si, len).entries) {
      final q = Offset(px(e.value.$1), y(e.value.$2, h, free: true));
      c.drawLine(
          kp,
          q,
          Paint()
            ..color = const Color(0xFFFFC27A)
            ..strokeWidth = 1.2);
      c.drawCircle(q, 4, Paint()..color = const Color(0xFFFFC27A));
      c.drawCircle(
          q,
          4,
          Paint()
            ..style = PaintingStyle.stroke
            ..color = Colors.white70);
    }
  }

  @override
  bool shouldRepaint(_CurvePainter o) => true;
}

class _PeriodPainter extends CustomPainter {
  final double per, len;
  final (double, double) view;
  final Color color;
  _PeriodPainter(this.per, this.len, this.view, this.color);
  @override
  void paint(Canvas c, Size s) {
    final (a, b) = view;
    final bw = per / (b - a) * s.width;
    if (bw < 3) {
      c.drawRect(Rect.fromLTWH(0, 6, s.width, s.height - 12),
          Paint()..color = color.withValues(alpha: 0.15));
      return;
    }
    final first = (a / per).floor();
    final last = math.min((len / per).ceil(), (b / per).ceil());
    for (var i = first; i < last && i - first < 400; i++) {
      final x = (i * per - a) / (b - a) * s.width;
      final r = RRect.fromRectAndRadius(
          Rect.fromLTWH(x + 1, 6, math.max(1, math.min(bw, s.width - x) - 2),
              s.height - 12),
          const Radius.circular(3));
      c.drawRRect(
          r, Paint()..color = color.withValues(alpha: i == 0 ? 0.3 : 0.12));
      c.drawRRect(
          r,
          Paint()
            ..style = PaintingStyle.stroke
            ..color = color.withValues(alpha: 0.5));
    }
    // Griff am Ende der ersten Periode (nur wenn sie im Ausschnitt endet)
    final gx = (per - a) / (b - a) * s.width;
    if (gx >= 0 && gx <= s.width) {
      c.drawRRect(
          RRect.fromRectAndRadius(
              Rect.fromLTWH((gx - 4).clamp(0, s.width - 8), 3, 8, s.height - 6),
              const Radius.circular(2)),
          Paint()..color = color);
    }
  }

  @override
  bool shouldRepaint(_PeriodPainter o) =>
      o.per != per || o.len != len || o.view != view || o.color != color;
}

/// Dialog zum Benennen eines Markers (hält seinen Controller selbst, bis er ganz ausgeblendet ist)
class _MarkerName extends StatefulWidget {
  final String name;
  const _MarkerName(this.name);
  @override
  State<_MarkerName> createState() => _MarkerNameState();
}

class _MarkerNameState extends State<_MarkerName> {
  late final _c = TextEditingController(text: widget.name);

  @override
  void dispose() {
    _c.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
        title: const Text('Marker benennen'),
        content: TextField(
            key: const Key('markName'),
            controller: _c,
            autofocus: true,
            onSubmitted: (v) => Navigator.pop(context, v)),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(context),
              child: const Text('Abbrechen')),
          TextButton(
              key: const Key('markOk'),
              onPressed: () => Navigator.pop(context, _c.text),
              child: const Text('OK')),
        ],
      );
}
