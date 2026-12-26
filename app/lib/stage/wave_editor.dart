// Wellenform einer Audio-Datei: Anfang und Ende, Abschnitte mit Wiederholzahl, Lautstärkekurve, Abspielstelle.
// Gezogen wird nur hier auf dem Bildschirm; der Server bekommt die Änderung beim Loslassen (ein Rückgängig-Schritt).
import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/gestures.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../showcontrol/ui/design_system/sc_colors.dart';
import '../showcontrol/ui/design_system/sc_typography.dart';
import 'cue_text.dart';
import 'media.dart';
import 'stage_link.dart';

const _ruler = 20.0, _chips = 26.0;

/// tiefster Wert der Lautstärkekurve; darunter gilt ein Punkt als still
const _envLow = -60.0, _envTop = 12.0;

class WaveEditor extends StatefulWidget {
  final StageLink l;
  final Map<String, dynamic> c;
  const WaveEditor(this.l, this.c, {super.key});
  @override
  State<WaveEditor> createState() => _WaveEditorState();
}

/// Was gerade gezogen wird
enum _Grab { none, start, end, slice, env, pan }

class _WaveEditorState extends State<WaveEditor> {
  StageLink get l => widget.l;
  Map<String, dynamic> get c => widget.c;
  String get id => '${c['id']}';

  Peaks? _peaks;
  String _for = '';

  /// sichtbarer Ausschnitt (s)
  double _a = 0, _b = 0;

  /// Kurve bearbeiten statt Abschnitte
  bool _env = false;

  /// Stelle, an der eine Marke gesetzt oder ab der geladen wird
  double _cursor = 0;

  _Grab _grab = _Grab.none;
  PointerDeviceKind _kind = PointerDeviceKind.mouse;
  Offset _at = Offset.zero;
  int _which = 0;

  // Stand während des Ziehens; null = wie im Cue
  double? _start, _end;
  List<(double, int)>? _slices;
  List<(double, double)>? _points;

  final _head = ValueNotifier<double?>(null);
  Timer? _tick;

  MediaFile? get _file => l.mediaOf('${c['src']}');
  double get _dur => _file?.sec ?? 0;

  @override
  void initState() {
    super.initState();
    _load();
    // nur die Abspielstelle zeichnet sich laufend neu, und nur, solange der Cue läuft
    _tick = Timer.periodic(const Duration(milliseconds: 50), (_) {
      final a = l.activeOf(id);
      final p = a == null ? null : filePos(l, a);
      _head.value = p?.clamp(0.0, _dur).toDouble();
    });
  }

  @override
  void dispose() {
    _tick?.cancel();
    _head.dispose();
    super.dispose();
  }

  @override
  void didUpdateWidget(WaveEditor old) {
    super.didUpdateWidget(old);
    if (_grab == _Grab.none) _start = _end = _slices = _points = null;
    _load();
  }

  void _load() {
    final f = _file;
    final key = f == null ? '' : '${f.name} ${f.stamp} ${f.sec} ${f.state}';
    if (key == _for) return;
    _for = key;
    _peaks = null;
    _a = 0;
    _b = _dur;
    if (f == null || f.sec <= 0) return;
    l.loadPeaks(f).then((p) {
      if (mounted && _for == key) setState(() => _peaks = p);
    });
  }

  // -------------------------------------------------------------- Werte
  double get start => _start ?? num0(c['start']);
  double get end {
    final e = _end ?? num0(c['end']);
    return e <= 0 || e > _dur ? _dur : e;
  }

  List<(double, int)> get slices =>
      _slices ?? (slicesOf(c)..sort((a, b) => a.$1.compareTo(b.$1)));
  List<(double, double)> get points =>
      _points ?? (envOf(c)..sort((a, b) => a.$1.compareTo(b.$1)));

  Map<String, dynamic> get _now => {
        ...c,
        'start': start,
        'end': end,
        'slices': [
          for (final s in slices) [s.$1, s.$2]
        ]
      };

  static double _ms(double s) => (s * 1000).roundToDouble() / 1000;

  void _set(Map<String, Object?> patch) => l.setCue(id, patch);

  void _putSlices(List<(double, int)> s) {
    s.sort((a, b) => a.$1.compareTo(b.$1));
    setState(() => _slices = s);
    _set({
      'slices': [
        for (final x in s) [_ms(x.$1), x.$2]
      ]
    });
  }

  void _putEnv(List<(double, double)> p) {
    p.sort((a, b) => a.$1.compareTo(b.$1));
    setState(() => _points = p);
    _set({
      'env': [
        for (final x in p) [_ms(x.$1), (x.$2 * 10).roundToDouble() / 10]
      ]
    });
  }

  /// Marke an der Abspielstelle, sonst am Strich
  void _mark() {
    final at = _head.value ?? _cursor;
    if (at <= start + 0.05 ||
        at >= end - 0.05 ||
        slices.any((s) => (s.$1 - at).abs() < 0.05)) {
      return;
    }
    // vor der ersten Marke gilt weiter der erste Abschnitt
    _putSlices([...slices, (at, 1)]);
  }

  /// Durchgänge des Abschnitts ab [from] ändern
  void _count(double from, int n) {
    final s = [...slices];
    if (from <= start + 1e-6) {
      s.removeWhere((x) => x.$1 <= start + 1e-6);
      if (n != 1) s.add((0, n));
    } else {
      final i = s.indexWhere((x) => (x.$1 - from).abs() < 1e-6);
      if (i < 0) return;
      s[i] = (s[i].$1, n);
    }
    _putSlices(s);
  }

  void _drop(double from) =>
      _putSlices([...slices]..removeWhere((x) => (x.$1 - from).abs() < 1e-6));

  // -------------------------------------------------------------- Ansicht
  double _x(double s, double w) => (s - _a) / (_b - _a) * w;
  double _s(double x, double w) =>
      (_a + x / w * (_b - _a)).clamp(0.0, _dur).toDouble();
  double _y(double dbv, double h) =>
      (1 - (dbv.clamp(_envLow, _envTop) - _envLow) / (_envTop - _envLow)) * h;
  double _dbAt(double y, double h) =>
      (_envLow + (1 - y / h) * (_envTop - _envLow))
          .clamp(_envLow, _envTop)
          .toDouble();

  void _zoom(double f, double at) {
    final span = ((_b - _a) * f).clamp(math.min(0.2, _dur), _dur).toDouble();
    final k = _b > _a ? (at - _a) / (_b - _a) : 0.5;
    setState(() {
      _a = (at - k * span).clamp(0.0, _dur - span).toDouble();
      _b = _a + span;
    });
  }

  void _whole() => setState(() {
        _a = 0;
        _b = _dur;
      });

  void _pan(double ds) => setState(() {
        final span = _b - _a;
        _a = (_a + ds).clamp(0.0, math.max(0.0, _dur - span)).toDouble();
        _b = _a + span;
      });

  void _down(Offset p, Size z, PointerDeviceKind kind) {
    final near = kind == PointerDeviceKind.mouse ? 7.0 : 18.0;
    final w = z.width, h = z.height - _ruler;
    double d(double s) => (_x(s, w) - p.dx).abs();
    _grab = _Grab.pan;
    if (!l.canEdit) return;
    if (_env) {
      for (final (i, q) in points.indexed) {
        if ((Offset(_x(q.$1, w), _ruler + _y(q.$2, h)) - p).distance <
            near + 4) {
          _grab = _Grab.env;
          _which = i;
          _points = [...points];
          return;
        }
      }
      return;
    }
    // die Griffe für Anfang und Ende liegen über den Marken
    final ds = d(start), de = d(end);
    if (ds <= near && (ds <= de || p.dx < _x(start, w))) {
      _grab = _Grab.start;
      return;
    }
    if (de <= near) {
      _grab = _Grab.end;
      return;
    }
    for (final (i, s) in slices.indexed) {
      if (s.$1 > start && s.$1 < end && d(s.$1) <= near) {
        _grab = _Grab.slice;
        _which = i;
        _slices = [...slices];
        return;
      }
    }
  }

  void _move(Offset p, double dx, Size z) {
    final w = z.width, h = z.height - _ruler;
    final s = _s(p.dx, w);
    switch (_grab) {
      case _Grab.start:
        setState(() => _start = s.clamp(0.0, end - 0.05).toDouble());
      case _Grab.end:
        setState(() => _end = s.clamp(start + 0.05, _dur).toDouble());
      case _Grab.slice:
        final v = _slices!;
        final lo = _which > 0 ? math.max(start, v[_which - 1].$1) : start;
        final hi =
            _which + 1 < v.length ? math.min(end, v[_which + 1].$1) : end;
        if (hi - lo < 0.11) return;
        setState(() => v[_which] =
            (s.clamp(lo + 0.05, hi - 0.05).toDouble(), v[_which].$2));
      case _Grab.env:
        final v = _points!;
        final lo = _which > 0 ? v[_which - 1].$1 : 0.0;
        final hi = _which + 1 < v.length ? v[_which + 1].$1 : _dur;
        setState(() =>
            v[_which] = (s.clamp(lo, hi).toDouble(), _dbAt(p.dy - _ruler, h)));
      case _Grab.pan:
        _pan(-dx / w * (_b - _a));
      case _Grab.none:
    }
  }

  void _up() {
    final g = _grab;
    _grab = _Grab.none;
    switch (g) {
      case _Grab.start when _start != null:
        _set({'start': _ms(_start!)});
      case _Grab.end when _end != null:
        // ganz am Schluss heißt: bis zum Ende der Datei, auch wenn sie ersetzt wird
        _set({'end': _end! >= _dur - 0.005 ? 0 : _ms(_end!)});
      case _Grab.slice when _slices != null:
        _putSlices(_slices!);
      case _Grab.env when _points != null:
        _putEnv(_points!);
      default:
    }
  }

  void _tap(Offset p, Size z) {
    final w = z.width, h = z.height - _ruler;
    final s = _s(p.dx, w);
    if (_env && p.dy > _ruler && l.canEdit) {
      final hit = points.indexWhere(
          (q) => (Offset(_x(q.$1, w), _ruler + _y(q.$2, h)) - p).distance < 14);
      if (hit < 0) _putEnv([...points, (s, _dbAt(p.dy - _ruler, h))]);
      return;
    }
    setState(() => _cursor = s);
    // läuft der Cue, springt er dorthin
    if (l.activeOf(id) != null && l.connected && !l.standby) {
      l.send('/show/seek', [id, _ms(s)]);
    }
  }

  void _dropPoint(Offset p, Size z) {
    if (!_env || !l.canEdit) return;
    final w = z.width, h = z.height - _ruler;
    final i = points.indexWhere(
        (q) => (Offset(_x(q.$1, w), _ruler + _y(q.$2, h)) - p).distance < 16);
    if (i >= 0) _putEnv([...points]..removeAt(i));
  }

  Widget _btn(IconData i, String tip, VoidCallback? f,
          {Key? key, bool on = false}) =>
      IconButton(
          key: key,
          tooltip: tip,
          isSelected: on,
          visualDensity: VisualDensity.compact,
          style: on
              ? IconButton.styleFrom(backgroundColor: ScColors.selected)
              : null,
          icon: Icon(i, size: 18),
          onPressed: f);

  Widget _bar() {
    final can = l.canEdit;
    final on = l.connected && !l.standby;
    final run = l.activeOf(id) != null;
    final mid =
        _head.value ?? (_cursor > _a && _cursor < _b ? _cursor : (_a + _b) / 2);
    final len = playTime(l, _now);
    return SizedBox(
      height: 38,
      child: Row(children: [
        const SizedBox(width: 6),
        Expanded(
          child: SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            child: Row(children: [
              _btn(
                  run ? Icons.stop : Icons.play_arrow,
                  run
                      ? 'Anhalten'
                      : _cursor > 0
                          ? 'Ab dem Strich spielen'
                          : 'Spielen',
                  !on
                      ? null
                      : () {
                          if (run) {
                            l.send('/show/stop', [id, 0.05]);
                          } else {
                            if (_cursor > 0) {
                              l.send('/show/load', [id, _ms(_cursor)]);
                            }
                            l.send('/show/fire', [id]);
                          }
                        },
                  key: const Key('wavePlay')),
              if (run && loopsOn(c))
                _btn(Icons.redo, 'Schleife verlassen',
                    on ? () => l.send('/show/devamp', [id]) : null),
              const SizedBox(width: 8),
              _btn(
                  Icons.bookmark_add_outlined,
                  'Abschnitt teilen: an der Abspielstelle, sonst am Strich (Taste M)',
                  can && !_env ? _mark : null,
                  key: const Key('waveMark')),
              _btn(
                  Icons.first_page,
                  'Anfang auf den Strich setzen',
                  can && _cursor < end - 0.05
                      ? () => _set({'start': _ms(_cursor)})
                      : null),
              _btn(
                  Icons.last_page,
                  'Ende auf den Strich setzen',
                  can && _cursor > start + 0.05
                      ? () => _set({'end': _ms(_cursor)})
                      : null),
              const SizedBox(width: 8),
              _btn(
                  Icons.show_chart,
                  _env
                      ? 'Lautstärkekurve: tippen setzt einen Punkt, Doppelklick löscht ihn'
                      : 'Lautstärkekurve bearbeiten',
                  () => setState(() => _env = !_env),
                  key: const Key('waveEnv'),
                  on: _env),
              if (_env)
                _btn(Icons.layers_clear, 'Kurve löschen',
                    can && points.isNotEmpty ? () => _putEnv([]) : null),
              const SizedBox(width: 8),
              _btn(Icons.zoom_out, 'Verkleinern', () => _zoom(2, mid)),
              _btn(Icons.zoom_in, 'Vergrößern', () => _zoom(0.5, mid)),
              _btn(Icons.fit_screen_outlined, 'Ganze Datei zeigen', _whole),
            ]),
          ),
        ),
        ValueListenableBuilder(
            valueListenable: _head,
            builder: (_, h, __) => Text(
                '${fmtT(h ?? _cursor)}  /  ${len == null ? '–' : len < 0 ? 'endlos' : fmtT(len)}',
                style: const TextStyle(
                    color: ScColors.textSecondary,
                    fontFeatures: [FontFeature.tabularFigures()]))),
        const SizedBox(width: 12),
      ]),
    );
  }

  /// Schilder über den Abschnitten: Durchgänge, antippen zum Ändern
  List<Widget> _sections(double w) {
    final out = <Widget>[];
    for (final (i, (a, b, n)) in segments(_now, _dur).indexed) {
      final x0 = _x(a, w).clamp(0.0, w), x1 = _x(b, w).clamp(0.0, w);
      if (x1 - x0 < 24) continue;
      out.add(Positioned(
        left: x0 + 3,
        bottom: 3,
        width: math.min(x1 - x0 - 6, 84),
        height: _chips - 4,
        child: PopupMenuButton<int>(
          key: Key('seg:$i'),
          enabled: l.canEdit,
          tooltip: 'Wie oft läuft dieser Abschnitt?',
          onSelected: (v) => v == -9 ? _drop(a) : _count(a, v),
          itemBuilder: (_) => [
            for (final (v, t) in [
              (1, 'einmal'),
              (2, '2-mal'),
              (3, '3-mal'),
              (4, '4-mal'),
              (8, '8-mal'),
              (-1, 'endlos (bis „Schleife verlassen“)'),
              (0, 'überspringen'),
              if (i > 0) (-9, 'Teilung entfernen')
            ])
              PopupMenuItem(
                  value: v,
                  child: Text(t,
                      style: v == n
                          ? const TextStyle(fontWeight: FontWeight.w700)
                          : null)),
          ],
          child: Align(
            alignment: Alignment.centerLeft,
            child: Container(
              padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
              decoration: BoxDecoration(
                  color: ScColors.bg.withValues(alpha: 0.85),
                  borderRadius: BorderRadius.circular(5),
                  border: Border.all(color: ScColors.divider)),
              child: Text(
                  n < 0
                      ? '∞'
                      : n == 0
                          ? 'aus'
                          : '$n×',
                  maxLines: 1,
                  style: TextStyle(
                      fontSize: 12,
                      color: n == 1
                          ? ScColors.textSecondary
                          : ScColors.textPrimary,
                      fontWeight: FontWeight.w600)),
            ),
          ),
        ),
      ));
    }
    return out;
  }

  @override
  Widget build(BuildContext context) {
    final f = _file;
    if (f == null || f.failed || f.sec <= 0) {
      return Center(
          child: Padding(
              padding: const EdgeInsets.all(16),
              child: Text(
                  f == null
                      ? 'Die Datei „${l.soundName('${c['src']}')}“ liegt nicht auf dem Server.'
                      : f.failed
                          ? 'Die Datei ist nicht lesbar: ${f.err}'
                          : 'Die Datei wird vorbereitet …',
                  textAlign: TextAlign.center,
                  style: TextStyle(
                      color: f != null && !f.failed
                          ? ScColors.textSecondary
                          : ScColors.warn))));
    }
    return Focus(
      onKeyEvent: (_, e) {
        if (e is KeyDownEvent &&
            e.logicalKey == LogicalKeyboardKey.keyM &&
            l.canEdit &&
            !_env) {
          _mark();
          return KeyEventResult.handled;
        }
        return KeyEventResult.ignored;
      },
      child: Column(children: [
        _bar(),
        Expanded(
          child: LayoutBuilder(builder: (_, box) {
            final z = Size(box.maxWidth, box.maxHeight);
            return ClipRect(
              child: Listener(
                onPointerDown: (e) {
                  _kind = e.kind;
                  _at = e.localPosition;
                },
                onPointerSignal: (e) {
                  if (e is! PointerScrollEvent) return;
                  final d = e.scrollDelta;
                  if (d.dx != 0 || HardwareKeyboard.instance.isShiftPressed) {
                    _pan((d.dx != 0 ? d.dx : d.dy) / z.width * (_b - _a));
                  } else {
                    _zoom(
                        d.dy > 0 ? 1.25 : 0.8, _s(e.localPosition.dx, z.width));
                  }
                },
                child: GestureDetector(
                  key: const Key('wave'),
                  behavior: HitTestBehavior.opaque,
                  dragStartBehavior: DragStartBehavior.down,
                  onTapUp: (d) => _tap(d.localPosition, z),
                  onDoubleTapDown:
                      _env ? (d) => _dropPoint(d.localPosition, z) : null,
                  onDoubleTap: _env ? () {} : null,
                  onLongPressStart:
                      _env ? (d) => _dropPoint(d.localPosition, z) : null,
                  onScaleStart: (d) => d.pointerCount > 1
                      ? _grab = _Grab.pan
                      : _down(_at, z, _kind),
                  onScaleUpdate: (d) {
                    if (d.pointerCount > 1) {
                      _zoom((1 / d.scale.clamp(0.9, 1.1)).toDouble(),
                          _s(d.localFocalPoint.dx, z.width));
                    }
                    _move(d.localFocalPoint, d.focalPointDelta.dx, z);
                  },
                  onScaleEnd: (_) => _up(),
                  child: Stack(fit: StackFit.expand, children: [
                    RepaintBoundary(
                      child: CustomPaint(
                        painter: _WavePainter(
                            peaks: _peaks,
                            a: _a,
                            b: _b,
                            dur: _dur,
                            segs: segments(_now, _dur),
                            start: start,
                            end: end,
                            cursor: _cursor,
                            points: points,
                            env: _env),
                      ),
                    ),
                    if (!_env) ..._sections(z.width),
                    IgnorePointer(
                      child: CustomPaint(
                          painter: _HeadPainter(_head, (s) => _x(s, z.width))),
                    ),
                  ]),
                ),
              ),
            );
          }),
        ),
      ]),
    );
  }
}

class _WavePainter extends CustomPainter {
  final Peaks? peaks;
  final double a, b, dur, start, end, cursor;
  final List<(double, double, int)> segs;
  final List<(double, double)> points;
  final bool env;
  _WavePainter(
      {required this.peaks,
      required this.a,
      required this.b,
      required this.dur,
      required this.segs,
      required this.start,
      required this.end,
      required this.cursor,
      required this.points,
      required this.env});

  static const _wave = Color(0xFFB39CFF);

  @override
  void paint(Canvas canvas, Size size) {
    final w = size.width, h = size.height - _ruler;
    final mid = _ruler + h / 2;
    double x(double s) => (s - a) / (b - a) * w;
    canvas.drawRect(Offset.zero & size, Paint()..color = ScColors.bg);

    // Abschnitte: Schleifen heller, Übersprungenes und alles außerhalb dunkel
    for (final (s, e, n) in segs) {
      if (n == 1) continue;
      canvas.drawRect(Rect.fromLTRB(x(s), _ruler, x(e), size.height),
          Paint()..color = n == 0 ? ScColors.stage : ScColors.surface2);
    }

    // Zeitleiste
    final step = _step((b - a) / w * 80);
    final grid = Paint()..color = ScColors.line;
    for (var t = (a / step).ceil() * step; t <= b; t += step) {
      final gx = x(t);
      canvas.drawLine(Offset(gx, _ruler - 5), Offset(gx, size.height), grid);
      final tp = TextPainter(
          text: TextSpan(
              text: step < 1 ? fmtT(t) : fmtT(t).split(',').first,
              style: const TextStyle(
                  fontFamily: ScText.font,
                  color: ScColors.textDim,
                  fontSize: 10)),
          textDirection: TextDirection.ltr)
        ..layout();
      tp.paint(canvas, Offset(gx + 3, 3));
      tp.dispose();
    }

    // Wellenform, je Bildpunkt ein Strich
    final p = peaks;
    if (p != null) {
      final lit = Path(), dim = Path();
      bool plays(double s) {
        for (final (f, e, n) in segs) {
          if (s >= f && s < e) return n != 0;
        }
        return false;
      }

      final per = (b - a) / w;
      for (var i = 0.0; i < w; i++) {
        final s = a + i * per;
        final (lo, hi) = p.range(s, s + per);
        (plays(s) ? lit : dim).addRect(Rect.fromLTRB(
            i,
            mid - math.max(hi * h / 2, 0.5),
            i + 1,
            mid - math.min(lo * h / 2, -0.5)));
      }
      canvas.drawPath(dim, Paint()..color = ScColors.textDisabled);
      canvas.drawPath(
          lit, Paint()..color = env ? _wave.withValues(alpha: 0.45) : _wave);
    }

    // Teilungen
    final cut = Paint()
      ..color = ScColors.textSecondary
      ..strokeWidth = 1.5;
    for (final g in segs.skip(1)) {
      canvas.drawLine(
          Offset(x(g.$1), _ruler), Offset(x(g.$1), size.height), cut);
    }

    // Anfang und Ende mit Griff
    final edge = Paint()
      ..color = ScColors.textPrimary
      ..strokeWidth = 2;
    for (final (s, dir) in [(start, 1.0), (end, -1.0)]) {
      final ex = x(s);
      canvas.drawLine(Offset(ex, _ruler), Offset(ex, size.height), edge);
      canvas.drawPath(
          Path()
            ..moveTo(ex, _ruler)
            ..lineTo(ex + 10 * dir, _ruler)
            ..lineTo(ex, _ruler + 12)
            ..close(),
          edge);
    }

    // Lautstärkekurve
    if (env || points.isNotEmpty) {
      double y(double v) =>
          _ruler +
          (1 - (v.clamp(_envLow, _envTop) - _envLow) / (_envTop - _envLow)) * h;
      final line = Path();
      if (points.isEmpty) {
        line
          ..moveTo(0, y(0))
          ..lineTo(w, y(0));
      } else {
        line.moveTo(math.min(0, x(0)), y(points.first.$2));
        for (final q in points) {
          line.lineTo(x(q.$1), y(q.$2));
        }
        line.lineTo(math.max(w, x(dur)), y(points.last.$2));
      }
      const col = ScColors.textPrimary;
      canvas.drawPath(
          line,
          Paint()
            ..color = env ? col : col.withValues(alpha: 0.6)
            ..style = PaintingStyle.stroke
            ..strokeWidth = env ? 2 : 1.2);
      if (env) {
        for (final q in points) {
          final o = Offset(x(q.$1), y(q.$2));
          canvas.drawCircle(o, 6, Paint()..color = col);
          canvas.drawCircle(o, 3, Paint()..color = ScColors.bg);
        }
      }
    }

    // Strich
    if (cursor > 0) {
      canvas.drawLine(
          Offset(x(cursor), _ruler - 8),
          Offset(x(cursor), size.height),
          Paint()..color = ScColors.next.withValues(alpha: 0.8));
    }
  }

  static double _step(double min) {
    for (final s in const [
      0.05, 0.1, 0.25, 0.5, 1.0, 2.0, 5.0, 10.0, 15.0, 30.0, //
      60.0, 120.0, 300.0, 600.0, 1800.0
    ]) {
      if (s >= min) return s;
    }
    return 3600;
  }

  @override
  bool shouldRepaint(_WavePainter o) =>
      o.peaks != peaks ||
      o.a != a ||
      o.b != b ||
      o.start != start ||
      o.end != end ||
      o.cursor != cursor ||
      o.env != env ||
      !_same(o.segs, segs) ||
      !_same(o.points, points);

  static bool _same(List x, List y) {
    if (x.length != y.length) return false;
    for (var i = 0; i < x.length; i++) {
      if (x[i] != y[i]) return false;
    }
    return true;
  }
}

class _HeadPainter extends CustomPainter {
  final ValueNotifier<double?> pos;
  final double Function(double) x;
  _HeadPainter(this.pos, this.x) : super(repaint: pos);
  @override
  void paint(Canvas canvas, Size size) {
    final p = pos.value;
    if (p == null) return;
    canvas.drawLine(
        Offset(x(p), 0),
        Offset(x(p), size.height),
        Paint()
          ..color = ScColors.active
          ..strokeWidth = 2);
  }

  @override
  bool shouldRepaint(_HeadPainter o) => true;
}
