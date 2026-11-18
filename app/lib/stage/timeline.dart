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
const tlInterp = {'smooth': 'weich', 'lin': 'gerade', 'hold': 'Stufe'};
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
  TlLane(this.n, this.title, this.sub, this.range);
  String get id => '${n['id']}';
  bool get curve => n['type'] == 'curve';
  double get height => curve ? _tlCurveH : _tlPeriodH;
  List get keys => (n['p'] as Map)['keys'] is List
      ? (n['p'] as Map)['keys'] as List
      : const [];

  double y(double v, double h) {
    final r = range;
    final lo = r.min!, hi = r.max!;
    final f = r.log && lo > 0
        ? math.log(math.max(v, 1e-6) / lo) / math.log(hi / lo)
        : (v - lo) / (hi - lo);
    return 6 + (1 - f.clamp(0.0, 1.0)) * (h - 12);
  }

  double v(double y, double h) {
    final r = range;
    final lo = r.min!, hi = r.max!;
    final f = (1 - (y - 6) / (h - 12)).clamp(0.0, 1.0);
    return r.log && lo > 0 ? lo * math.pow(hi / lo, f) : lo + f * (hi - lo);
  }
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
      var title = 'nicht verbunden';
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
      out.add(TlLane(n, title, sub, range));
    }
    out.sort((a, b) => a.title.compareTo(b.title));
    return out;
  }

  void tlAddCurve() {
    if (_locked) return;
    _snap();
    final def = l.catalog!.nodes['curve']!;
    final at =
        toGraph(_size.center(Offset.zero)) - const Offset(nodeW / 2, headH / 2);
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

  /// Gewählten Punkt löschen (mindestens einer bleibt)
  void tlDeleteKey() {
    final s = tlKey;
    if (s == null || _locked) return;
    final keys = g.node(s.$1)?['p']?['keys'];
    if (keys is! List || keys.length <= 1 || s.$2 >= keys.length) return;
    _snap();
    keys.removeAt(s.$2);
    tlKey = null;
    _commit();
  }

  /// Übergang des gewählten Punkts setzen (ohne Angabe: weich → gerade → Stufe → weich)
  void tlInterpKey([String? to]) {
    final s = tlKey;
    if (s == null || _locked) return;
    final keys = g.node(s.$1)?['p']?['keys'];
    if (keys is! List || s.$2 >= keys.length) return;
    final k = keys[s.$2] as List;
    _snap();
    final cur = k.length > 2 ? '${k[2]}' : 'lin';
    final next = to ??
        const {'smooth': 'lin', 'lin': 'hold', 'hold': 'smooth'}[cur] ??
        'smooth';
    if (k.length > 2) {
      k[2] = next;
    } else {
      k.add(next);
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
            if (st.tlKey != null && !narrow) ...[
              Text('Punkt: X löschen · T Übergang',
                  style: fieldDim.copyWith(fontSize: 11)),
              const SizedBox(width: 8),
            ],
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
    final lanes = st.tlLanes();
    return LayoutBuilder(builder: (context, box) {
      final w = math.max(50.0, box.maxWidth - _tlHead);
      final (va, vb) = st.tlView();
      return MouseRegion(
          onEnter: (_) => st.tlHover = true,
          onExit: (_) => st.tlHover = false,
          child: Listener(
              onPointerSignal: (e) => _wheel(e, w),
              child: Stack(children: [
                Column(children: [
                  Row(children: [
                    const SizedBox(width: _tlHead),
                    SizedBox(width: w, height: _tlRuler, child: _ruler(w)),
                  ]),
                  Expanded(
                    child: lanes.isEmpty
                        ? Padding(
                            padding: const EdgeInsets.all(12),
                            child: Text(
                                'Noch keine Spuren. „+ Kurve“ legt eine Kurve an (im Graphen mit einem Regler verbinden); '
                                'Bewegungen und Schwingungen erscheinen hier mit ihrer Dauer. Alles wiederholt sich '
                                'nach der Länge oben (${tlTime(len)}).',
                                style: fieldDim))
                        : ListView(
                            padding: EdgeInsets.zero,
                            children: [for (final ln in lanes) _lane(ln, w)]),
                  ),
                ]),
                // Abspielkopf über Lineal und Spuren
                Positioned(
                  left: _tlHead,
                  top: 0,
                  bottom: 0,
                  width: w,
                  child: IgnorePointer(
                      child: CustomPaint(painter: _HeadPainter(_now, va, vb))),
                ),
              ])));
    });
  }

  Widget _ruler(double w) {
    void seek(Offset p) => l.tlSeek(xt(p.dx, w).clamp(0.0, len - 0.01));
    final (a, b) = st.tlView();
    return Listener(
      onPointerSignal: (e) => _wheel(e, w, ruler: true),
      child: GestureDetector(
        key: const Key('tlRuler'),
        behavior: HitTestBehavior.opaque,
        onTapDown: st._locked ? null : (d) => seek(d.localPosition),
        onScaleStart: (d) {
          if (d.pointerCount >= 2) {
            final (a, b) = st.tlView();
            _pinchW = b - a;
            _pinchAt = xt(d.localFocalPoint.dx, w);
          } else {
            _pinchW = null;
            if (!st._locked) seek(d.localFocalPoint);
          }
        },
        onScaleUpdate: (d) {
          final pw = _pinchW;
          if (pw == null) {
            if (d.pointerCount == 1 && !st._locked) seek(d.localFocalPoint);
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
        onScaleEnd: (_) => _pinchW = null,
        child: CustomPaint(painter: _RulerPainter(a, b)),
      ),
    );
  }

  Widget _lane(TlLane ln, double w) {
    final on = st.sel.contains(ln.id);
    final head = GestureDetector(
      onTap: () => st.setTl(() {
        st.sel
          ..clear()
          ..add(ln.id);
        st.tlKey = null;
      }),
      child: Container(
        width: _tlHead,
        height: ln.height,
        padding: const EdgeInsets.symmetric(horizontal: 8),
        decoration: BoxDecoration(
            color: on ? ScColors.surface2 : null,
            border: const Border(
                bottom: BorderSide(color: ScColors.divider),
                right: BorderSide(color: ScColors.divider))),
        child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              Text(ln.title,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: fieldText.copyWith(fontSize: 11.5)),
              Text(ln.sub,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: fieldDim.copyWith(fontSize: 10.5)),
            ]),
      ),
    );
    final area = SizedBox(
      width: w,
      height: ln.height,
      child: ln.curve ? _curveArea(ln, w) : _periodArea(ln, w),
    );
    return Container(
      key: Key('lane:${ln.id}'),
      decoration: const BoxDecoration(
          border: Border(bottom: BorderSide(color: ScColors.divider))),
      child: Row(children: [head, area]),
    );
  }

  int? _hit(TlLane ln, Offset p, double w) {
    final keys = ln.keys;
    int? best;
    var bd = 14.0;
    for (var i = 0; i < keys.length; i++) {
      final k = keys[i] as List;
      final q = Offset(tx(gnum(k[0]), w), ln.y(gnum(k[1]), ln.height));
      final d = (q - p).distance;
      if (d < bd) {
        bd = d;
        best = i;
      }
    }
    return best;
  }

  void _pick(TlLane ln, int? i) => st.setTl(() {
        st.sel
          ..clear()
          ..add(ln.id);
        st.tlKey = i == null ? null : (ln.id, i);
      });

  /// Punkte nach der Zeit ordnen; der gezogene/gewählte Punkt behält die Auswahl
  void _sort(TlLane ln, List k) {
    final keys = ln.keys;
    keys.sort((a, b) => gnum((a as List)[0]).compareTo(gnum((b as List)[0])));
    st.tlKey = (ln.id, keys.indexOf(k));
  }

  Widget _curveArea(TlLane ln, double w) {
    final h = ln.height;
    final selI = st.tlKey?.$1 == ln.id ? st.tlKey!.$2 : null;
    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      // Punkt dort greifen, wo der Finger aufsetzt (nicht erst nach der Ziehschwelle)
      dragStartBehavior: DragStartBehavior.down,
      onTapUp: (d) => _pick(ln, _hit(ln, d.localPosition, w)),
      onDoubleTapDown: st._locked
          ? null
          : (d) {
              // neuer Punkt (weich) an der Stelle
              final p = d.localPosition;
              if (_hit(ln, p, w) != null) return;
              st._snap();
              final k = [
                double.parse(xt(p.dx, w).clamp(0.0, len).toStringAsFixed(2)),
                double.parse(ln.v(p.dy, h).toStringAsFixed(3)),
                'smooth'
              ];
              ln.keys.add(k);
              _sort(ln, k);
              st.sel
                ..clear()
                ..add(ln.id);
              st._commit();
            },
      onDoubleTap: () {},
      onSecondaryTapUp: (d) =>
          _menu(ln, _hit(ln, d.localPosition, w), d.globalPosition),
      onLongPressStart: (d) =>
          _menu(ln, _hit(ln, d.localPosition, w), d.globalPosition),
      onPanStart: st._locked
          ? null
          : (d) {
              final i = _hit(ln, d.localPosition, w);
              if (i == null) return;
              st._snap();
              l.graphBusy = true;
              _dragKey = ln.keys[i] as List;
              _pick(ln, i);
            },
      onPanUpdate: (d) {
        final k = _dragKey;
        if (k == null) return;
        final p = d.localPosition;
        k[0] = double.parse(xt(p.dx, w).clamp(0.0, len).toStringAsFixed(2));
        k[1] = double.parse(ln.v(p.dy, h).toStringAsFixed(3));
        _sort(ln, k);
        st._commit(now: false);
      },
      onPanEnd: (_) {
        if (_dragKey == null) return;
        _dragKey = null;
        l.graphBusy = false;
        st._commit();
      },
      child: CustomPaint(
          painter: _CurvePainter(
              ln.keys,
              ln.range,
              len,
              st.tlView(),
              _wrap(ln.n['p'] as Map),
              selI,
              st.sel.contains(ln.id),
              ln.y,
              ln.v)),
    );
  }

  Future<void> _menu(TlLane ln, int? i, Offset at) async {
    if (i == null || st._locked) return;
    _pick(ln, i);
    final k = ln.keys[i] as List;
    final cur = k.length > 2 ? '${k[2]}' : 'lin';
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
        const PopupMenuDivider(),
        PopupMenuItem(
            key: const Key('keyDelete'),
            value: '-',
            enabled: ln.keys.length > 1,
            child: const Text('Punkt löschen')),
      ],
    );
    if (pick == null || !mounted) return;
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
      onTap: () => _pick(ln, null),
      onHorizontalDragStart: st._locked
          ? null
          : (d) {
              st._snap();
              l.graphBusy = true;
              _dragLane = ln;
              _pick(ln, null);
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
  _RulerPainter(this.a, this.b);
  @override
  void paint(Canvas c, Size s) {
    const steps = [0.1, 0.25, 0.5, 1, 2, 5, 10, 15, 30, 60, 120, 300, 600];
    final span = b - a;
    final step = steps
        .firstWhere((x) => x / span * s.width > 44, orElse: () => 600)
        .toDouble();
    final line = Paint()..color = const Color(0xFF3A414D);
    for (var t = (a / step).ceil() * step; t <= b + 1e-6; t += step) {
      final x = (t - a) / span * s.width;
      c.drawLine(Offset(x, s.height - 8), Offset(x, s.height), line);
      final tp = TextPainter(
          text: TextSpan(
              text: tlTime(t),
              style: const TextStyle(fontSize: 10, color: Color(0xFF8A93A2))),
          textDirection: TextDirection.ltr)
        ..layout();
      tp.paint(c, Offset(x + 3, 1));
    }
  }

  @override
  bool shouldRepaint(_RulerPainter o) => o.a != a || o.b != b;
}

class _HeadPainter extends CustomPainter {
  final ValueNotifier<double> now;
  final double a, b;
  _HeadPainter(this.now, this.a, this.b) : super(repaint: now);
  @override
  void paint(Canvas c, Size s) {
    final t = now.value;
    if (t < a - 1e-6 || t > b + 1e-6) return; // außerhalb des Ausschnitts
    final x = (t - a) / (b - a) * s.width;
    c.drawLine(
        Offset(x, 0),
        Offset(x, s.height),
        Paint()
          ..color = const Color(0xFF4772B3)
          ..strokeWidth = 1.5);
    c.drawPath(
        Path()
          ..moveTo(x - 5, 0)
          ..lineTo(x + 5, 0)
          ..lineTo(x, 7)
          ..close(),
        Paint()..color = const Color(0xFF4772B3));
  }

  @override
  bool shouldRepaint(_HeadPainter o) => o.a != a || o.b != b;
}

class _CurvePainter extends CustomPainter {
  final List keys;
  final SockDef range;
  final double len;
  final (double, double) view;
  final bool wrap, on;
  final int? selI;
  final double Function(double, double) y;
  final double Function(double, double) v;
  _CurvePainter(this.keys, this.range, this.len, this.view, this.wrap,
      this.selI, this.on, this.y, this.v);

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

    label(range.show(range.max!), 1);
    label(range.show(range.min!), h - 13);
    final (a, b) = view;
    double px(double t) => (t - a) / (b - a) * w;
    final n = math.max(40, (w / 3).round());
    final path = Path();
    for (var i = 0; i <= n; i++) {
      final t = a + i / n * (b - a);
      final yy = y(curveEval(keys, math.min(t, len - 1e-4), len, wrap), h);
      i == 0 ? path.moveTo(0, yy) : path.lineTo(px(t), yy);
    }
    c.drawPath(
        path,
        Paint()
          ..style = PaintingStyle.stroke
          ..strokeWidth = on ? 2 : 1.6
          ..color = const Color(0xFF8FA3C8));
    for (var i = 0; i < keys.length; i++) {
      final k = keys[i] as List;
      final p = Offset(px(gnum(k[0])), y(gnum(k[1]), h));
      if (p.dx < -8 || p.dx > w + 8) continue; // außerhalb des Ausschnitts
      final kind = k.length > 2 ? '${k[2]}' : 'lin';
      final sel = i == selI;
      final fill = Paint()
        ..color = sel
            ? const Color(0xFFFFA033)
            : kind == 'hold'
                ? const Color(0xFF0C0E11)
                : kind == 'lin'
                    ? const Color(0xFF8FA3C8)
                    : const Color(0xFFE4E7EC);
      final edge = Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = 2
        ..color = sel ? Colors.white : const Color(0xFF8FA3C8);
      // Raute wie die Schlüsselbilder in Blender
      final r = sel ? 6.0 : 5.0;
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
