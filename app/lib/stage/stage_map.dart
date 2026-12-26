// Bühnen-Ansicht: Gelände von oben wie im Browser-Pult (ui/js/map.js). Objekte ziehen, Objekt und
// Lautsprecher im Inspektor einstellen, Klang aus der Bibliothek als neues Objekt setzen, Bewegungen
// (Pfad, Kreis, Fläche, Wandern, Folgen) wählen und mit Griffen auf der Karte formen, Abhörplatz 🎧 ziehen.
// Das Einrichten des Geländes bleibt vorerst im Browser-Pult.
import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/gestures.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../showcontrol/ui/design_system/sc_colors.dart';
import '../showcontrol/ui/design_system/sc_typography.dart';
import 'cue_text.dart';
import 'fields.dart';
import 'motion.dart';
import 'prop_cards.dart';
import 'scene_panel.dart';
import 'stage_link.dart';

// ------------------------------------------------------------------ Namen, Farben, Regler
const _modeNames = {
  'loop': 'Schleife',
  'textur': 'Textur',
  'scatter': 'Streuung',
  'oneshot': 'Einzelton',
  'synth': 'Synthese',
  'input': 'Eingang'
};
const _roleNames = {
  'main': 'Front',
  'ff': 'Frontfill',
  'delay': 'Delay-Linie',
  'surr': 'Surround',
  'sub': 'Sub'
};
const _srcColors = {
  'src_loco': Color(0xFFFF7B3A),
  'src_waves': Color(0xFF4F8FD8),
  'src_gulls': Color(0xFFE8E8E8),
  'src_engine': Color(0xFFC9733B),
  'src_bell': Color(0xFFE0C03A),
  'src_bigben': Color(0xFFC8A24A),
  'src_whistle': Color(0xFFD85A9A),
};
const _modeColors = {
  'loop': Color(0xFF4F8FD8),
  'textur': Color(0xFF3FB0A0),
  'scatter': Color(0xFFD9DDE4),
  'oneshot': Color(0xFFE0C03A),
  'input': Color(0xFFB98CF0),
};
const _selColor = Color(0xFF4FB3FF);

Color objColor(StageObj o) => o.isMic
    ? const Color(0xFF5CC46A)
    : _srcColors[o.src] ?? _modeColors[o.mode] ?? const Color(0xFFAAAAAA);

String _pct(double v) => '${(v * 100).round()} %';
String _hz(double v) =>
    v >= 1000 ? '${(v / 1000).toStringAsFixed(1)} kHz' : '${v.round()} Hz';

/// Regler eines Objekts (Befehlsname, Anzeige, Bereich) wie `PARAMS` im Browser-Pult.
class ObjParam {
  final String key, name, tip;
  final double min, max, step;
  final bool log;
  final String Function(double) fmt;
  const ObjParam(this.key, this.name, this.min, this.max, this.fmt, this.tip,
      {this.step = 0, this.log = false});
}

final objParams = <ObjParam>[
  ObjParam('gain', 'Pegel', -60, 24, (v) => '${v.toStringAsFixed(1)} dB',
      'Lautstärke des Objekts (gilt für 10 m Abstand)',
      step: 0.5),
  ObjParam(
      'density', 'Dichte', 0, 1, _pct, 'Häufigkeit der Ereignisse bzw. Körnung',
      step: 0.01),
  ObjParam('width', 'Breite', 0, 80, (v) => '${v.toStringAsFixed(1)} m',
      'Radius der Klangfläche: 0 = Punkt, groß = umhüllend',
      step: 0.5),
  ObjParam('rev', 'Hall', 0, 3, _pct,
      'Anteil im Raumhall (100 % = normal, wächst mit der Entfernung)',
      step: 0.05),
  ObjParam('lpf', 'Höhen', 200, 20000, _hz,
      'Tiefpass: dumpfer = weiter weg / hinter einer Wand',
      log: true),
  ObjParam('hpf', 'Tiefen', 20, 4000, _hz, 'Hochpass: dünner', log: true),
  ObjParam('pitch', 'Tonhöhe', 0.5, 2, (v) => '×${v.toStringAsFixed(2)}',
      'Abspieltempo/Tonhöhe (nur Aufnahmen)',
      step: 0.01),
  ObjParam('lfe', 'Sub', 0, 2, _pct, 'Anteil auf dem Subwoofer', step: 0.05),
  ObjParam('doppler', 'Doppler', 0, 1.5, _pct,
      'Laufzeit-Effekt bei Bewegung: 0 = aus, 100 % = physikalisch',
      step: 0.05),
];

/// Welche Regler ein Objekt nicht hat (Regel aus dem Browser-Pult).
bool objParamHidden(StageObj o, String k) {
  if (o.isMic) return k != 'gain';
  if (k == 'density') {
    return o.src == 'src_loco' ||
        const ['loop', 'oneshot', 'input'].contains(o.mode) ||
        (o.mode == 'synth' && o.trig);
  }
  if (k == 'pitch') return const ['synth', 'input'].contains(o.mode);
  return false;
}

// ------------------------------------------------------------------ Kartenausschnitt
/// Ausschnitt der Karte: Mitte in Metern und die Strecke, die auf die kürzere Seite passt.
class MapView {
  double cx, cy, span;
  MapView({this.cx = 0, this.cy = 18, this.span = 70});

  double scale(Size s) => math.min(s.width, s.height) / span;
  Offset toPx(double x, double y, Size s) => Offset(
      s.width / 2 + (x - cx) * scale(s), s.height / 2 + (y - cy) * scale(s));
  (double, double) toM(Offset p, Size s) => (
        cx + (p.dx - s.width / 2) / scale(s),
        cy + (p.dy - s.height / 2) / scale(s)
      );

  /// Auf das Gelände einpassen (Zone „area“, sonst die erste).
  void fit(List<StageZone> zones) {
    if (zones.isEmpty) {
      cx = 0;
      cy = 18;
      span = 70;
      return;
    }
    final a = zones.firstWhere((z) => z.kind == 'area', orElse: () => zones[0]);
    cx = a.x + a.w / 2;
    cy = a.y + a.h / 2;
    span = math.max(a.w, a.h) * 1.18;
  }
}

/// Was in der Bühnen-Ansicht gewählt ist.
typedef StageSel = ({bool spk, String id});

/// Griff einer Bewegung auf der Karte (Ort in Metern); [point] = Nummer des Pfadpunkts.
class MotionHandle {
  final double x, y;
  final bool square;
  final int? point;
  final void Function(double x, double y) move;
  const MotionHandle(this.x, this.y, this.move,
      {this.square = false, this.point});
}

/// Griffe der Bewegung [n] (wie `drawGizmo` im Browser-Pult)
List<MotionHandle> motionHandles(GraphDoc g, GNode n) {
  final p = n['p'] as Map<String, dynamic>;
  final id = '${n['id']}';
  if (n['type'] == 'path') {
    final pts = pathPts(n);
    return [
      for (var i = 0; i < pts.length; i++)
        MotionHandle(pts[i][0], pts[i][1], (x, y) {
          pts[i][0] = _r1(x);
          pts[i][1] = _r1(y);
        }, square: i == 0, point: i)
    ];
  }
  final cx = gnum(p['cx']), cy = gnum(p['cy']);
  final out = <MotionHandle>[];
  switch (n['type']) {
    case 'orbit':
      out.add(MotionHandle(cx + gnum(p['rx']), cy,
          (x, _) => p['rx'] = _r1((x - gnum(p['cx'])).abs())));
      out.add(MotionHandle(cx, cy - gnum(p['ry']),
          (_, y) => p['ry'] = _r1((y - gnum(p['cy'])).abs())));
    case 'randpos':
      out.add(
          MotionHandle(cx + gnum(p['w']) / 2, cy + gnum(p['h']) / 2, (x, y) {
        p['w'] = _r1((x - gnum(p['cx'])).abs() * 2);
        p['h'] = _r1((y - gnum(p['cy'])).abs() * 2);
      }));
    case 'wander':
      out.add(MotionHandle(cx + gnum(p['radius']), cy,
          (x, _) => p['radius'] = _r1((x - gnum(p['cx'])).abs())));
    default:
      return out;
  }
  if (g.linkInto(id, 'center') == null) {
    out.add(MotionHandle(cx, cy, (x, y) {
      p['cx'] = _r1(x);
      p['cy'] = _r1(y);
    }, square: true));
  }
  return out;
}

/// Linienzug eines Pfads in Metern, wie er gefahren wird (weich oder eckig)
List<List<double>> pathLine(GNode n) {
  final p = n['p'] as Map<String, dynamic>;
  final pts = pathPts(n);
  final closed = p['closed'] == true;
  if (p['smooth'] != false && pts.length > 2) return catmull(pts, closed);
  return closed && pts.isNotEmpty ? [...pts, pts.first] : pts;
}

// ------------------------------------------------------------------ Ansicht
/// Auf der Bühne ist etwas gewählt: dann hebt Esc zuerst die Auswahl auf, statt die Show zu stoppen
bool stageHasSelection = false;

class StagePane extends StatefulWidget {
  final StageLink l;
  const StagePane(this.l, {super.key});
  @override
  State<StagePane> createState() => StagePaneState();
}

class StagePaneState extends State<StagePane> {
  final view = MapView();
  StageSel? _sel;
  bool _scene = false; // schmal: Szenen-Inspektor über den Knopf auf der Karte
  bool _fitted = false;
  Size _size = Size.zero;

  // Ziehen: Objekt (eigene Position hält, bis der Server nachzieht) oder Karte
  String? _dragObj;
  (double, double)? _hold;
  Timer? _release;
  DateTime _lastSend = DateTime(0);
  double _span0 = 70;
  (double, double) _grab = (0, 0);
  bool _noPan = false;
  Offset? _down;

  // Ziehen einer Bewegung: Griff, oder das getriebene Objekt verschiebt die ganze Bewegung
  MotionHandle? _dragHandle;
  (double, double)? _shiftAt;
  // Abhörplatz ziehen
  (double, double)? _mon;
  bool _monDrag = false;
  // zweimaliges Tippen auf eine Pfadlinie erkennen (ohne onDoubleTap, das jeden Tipp verzögert)
  DateTime _lastTap = DateTime(0);
  Offset _lastTapAt = Offset.zero;

  StageLink get l => widget.l;
  bool get _locked => !l.connected;

  @override
  void initState() {
    super.initState();
    FocusManager.instance.addEarlyKeyEventHandler(_onKey);
    if (l.zones.isEmpty && l.connected) l.loadLayout();
  }

  @override
  void dispose() {
    FocusManager.instance.removeEarlyKeyEventHandler(_onKey);
    _release?.cancel();
    stageHasSelection = false;
    super.dispose();
  }

  /// Tasten wie im Browser-Pult: Esc Auswahl aufheben · M stumm · T auslösen · Entf entfernen
  KeyEventResult _onKey(KeyEvent e) {
    if (e is! KeyDownEvent || _locked || !keysFree(context)) {
      return KeyEventResult.ignored;
    }
    final hw = HardwareKeyboard.instance;
    if (hw.isControlPressed || hw.isMetaPressed || hw.isAltPressed) {
      return KeyEventResult.ignored;
    }
    final k = e.logicalKey;
    if (k == LogicalKeyboardKey.escape && _sel != null) {
      setState(() => _sel = null);
      return KeyEventResult.handled;
    }
    final o = _selObj;
    if (o == null) return KeyEventResult.ignored;
    if (k == LogicalKeyboardKey.keyM) {
      l.send('${o.path}/mute', [o.mute ? 0 : 1]);
      return KeyEventResult.handled;
    }
    if (k == LogicalKeyboardKey.keyT && o.trig) {
      l.send('/obj/${o.id}/trigger');
      return KeyEventResult.handled;
    }
    if ((k == LogicalKeyboardKey.delete || k == LogicalKeyboardKey.backspace) &&
        !o.isMic &&
        !l.locked) {
      removeObj(context, l, o);
      return KeyEventResult.handled;
    }
    return KeyEventResult.ignored;
  }

  StageObj? get _selObj => _sel == null || _sel!.spk ? null : l.obj(_sel!.id);

  /// Bewegung des gewählten Objekts (für die Griffe)
  GNode? get _gizmo {
    final o = _selObj;
    return o == null || o.isMic ? null : l.graph.driver(o.id);
  }

  MotionHandle? _hitHandle(Offset p) {
    final n = _gizmo;
    if (n == null) return null;
    MotionHandle? best;
    var bd = 16.0;
    for (final h in motionHandles(l.graph, n)) {
      final d = (view.toPx(h.x, h.y, _size) - p).distance;
      if (d < bd) {
        bd = d;
        best = h;
      }
    }
    return best;
  }

  bool _hitMonitor(Offset p) {
    final m = _mon ?? l.monitor;
    return m != null && (view.toPx(m.$1, m.$2, _size) - p).distance < 16;
  }

  /// Liegt [p] auf der Pfadlinie der gewählten Bewegung?
  bool _onPath(Offset p) {
    final n = _gizmo;
    if (n == null || n['type'] != 'path') return false;
    final line = pathLine(n).map((q) => view.toPx(q[0], q[1], _size)).toList();
    for (var i = 0; i + 1 < line.length; i++) {
      final a = line[i], b = line[i + 1], v = b - a;
      final l2 = v.distanceSquared;
      final t = l2 == 0
          ? 0.0
          : (((p - a).dx * v.dx + (p - a).dy * v.dy) / l2).clamp(0.0, 1.0);
      if ((a + v * t - p).distance < 12) return true;
    }
    return false;
  }

  void _tap(TapUpDetails d) {
    final p = d.localPosition;
    final now = DateTime.now();
    final twice =
        now.difference(_lastTap) < const Duration(milliseconds: 400) &&
            (p - _lastTapAt).distance < 20;
    _lastTap = now;
    _lastTapAt = p;
    if (!_locked && _onPath(p) && _hitHandle(p) == null) {
      if (twice) {
        final (x, y) = view.toM(p, _size);
        insertPathPoint(_gizmo!, x, y);
        l.commitGraph(now: true);
        _lastTap = DateTime(0);
      }
      return; // Tipp auf die Linie hebt die Auswahl nicht auf
    }
    if (_hitHandle(p) != null) return;
    setState(() => _sel = _hit(p));
  }

  /// Pfadpunkt löschen (lange drücken oder Rechtsklick); mindestens zwei bleiben.
  void _deletePoint(Offset p) {
    if (_locked) return;
    final h = _hitHandle(p);
    final n = _gizmo;
    if (h?.point == null || n == null) return;
    final pts = pathPts(n);
    if (pts.length <= 2) return;
    pts.removeAt(h!.point!);
    l.commitGraph(now: true);
  }

  (double, double) _posOf(StageObj o) =>
      o.id == _dragObj && _hold != null ? _hold! : (o.x, o.y);

  /// Was liegt unter dem Finger? Objekte zuerst (liegen oben), dann Lautsprecher.
  StageSel? _hit(Offset p) {
    StageSel? best;
    var bd = 22.0;
    for (final o in l.objs) {
      final (x, y) = _posOf(o);
      final d = (_clampPx(view.toPx(x, y, _size), _size) - p).distance;
      if (d < bd) {
        bd = d;
        best = (spk: false, id: o.id);
      }
    }
    if (best != null) return best;
    bd = 18.0;
    for (final sp in l.speakers) {
      final d = (view.toPx(sp.x, sp.y, _size) - p).distance;
      if (d < bd) {
        bd = d;
        best = (spk: true, id: sp.name);
      }
    }
    return best;
  }

  void _start(ScaleStartDetails d) {
    _span0 = view.span;
    _grab = view.toM(d.localFocalPoint, _size);
    _dragObj = null;
    _dragHandle = null;
    _shiftAt = null;
    _monDrag = false;
    _noPan = false;
    if (d.pointerCount != 1 || _locked) return;
    // Treffer dort prüfen, wo der Finger aufgesetzt hat: die Geste beginnt erst nach den
    // ersten Pixeln Bewegung, bei schnellem Ziehen schon neben dem Objekt
    final at = _down ?? d.localFocalPoint;
    final gh = _hitHandle(at);
    if (gh != null) {
      _dragHandle = gh;
      l.graphBusy = true;
      return;
    }
    final h = _hit(at);
    if (h == null || h.spk) {
      if (_hitMonitor(at)) {
        _monDrag = true;
        _mon = l.monitor;
      }
      return;
    }
    setState(() => _sel = h);
    // vom Graphen bewegte Objekte: Ziehen verschiebt die ganze Bewegung (Pfad, Mittelpunkt);
    // Bewegungen ohne festen Ort (Folgen …) bleiben stehen, die Karte rutscht dabei nicht weg
    if (l.driven.contains(h.id)) {
      _noPan = true;
      final n = l.graph.driver(h.id);
      if (n != null &&
          const {'path', 'orbit', 'randpos', 'wander'}.contains(n['type'])) {
        _shiftAt = view.toM(at, _size);
        l.graphBusy = true;
      }
      return;
    }
    final o = l.obj(h.id)!;
    _release?.cancel();
    _dragObj = h.id;
    _hold = (o.x, o.y);
  }

  void _update(ScaleUpdateDetails d) {
    if (_dragHandle != null) {
      final (x, y) = view.toM(d.localFocalPoint, _size);
      _dragHandle!.move(x, y);
      l.commitGraph();
      return;
    }
    final n = _shiftAt == null ? null : _gizmo;
    if (n != null) {
      final (x, y) = view.toM(d.localFocalPoint, _size);
      if (shiftMotion(n, x - _shiftAt!.$1, y - _shiftAt!.$2)) {
        _shiftAt = (x, y);
        l.commitGraph();
      }
      return;
    }
    if (_monDrag) {
      setState(() => _mon = view.toM(d.localFocalPoint, _size));
      return;
    }
    final o = _dragObj == null ? null : l.obj(_dragObj!);
    if (o != null) {
      final (x, y) = view.toM(d.localFocalPoint, _size);
      setState(() => _hold = (x, y));
      final now = DateTime.now();
      if (now.difference(_lastSend) > const Duration(milliseconds: 33)) {
        _lastSend = now;
        l.send('${o.path}/pos', [_r2(x), _r2(y)]);
      }
      return;
    }
    if (_noPan && d.pointerCount == 1) return;
    setState(() {
      // zwei Finger: zoomen; der Punkt unter den Fingern bleibt, wo er ist
      view.span = (_span0 / d.scale).clamp(8.0, 5000.0);
      final (x, y) = view.toM(d.localFocalPoint, _size);
      view.cx += _grab.$1 - x;
      view.cy += _grab.$2 - y;
    });
  }

  void _end(ScaleEndDetails d) {
    if (_dragHandle != null || _shiftAt != null) {
      _dragHandle = null;
      _shiftAt = null;
      l.graphBusy = false;
      l.commitGraph(now: true);
      return;
    }
    if (_monDrag) {
      _monDrag = false;
      final m = _mon;
      if (m != null) {
        l.send('/monitor/pos', [_r2(m.$1), _r2(m.$2)]);
        // kurz halten, bis der Stand des Servers den neuen Platz zeigt
        _release = Timer(const Duration(milliseconds: 400), () {
          if (mounted) setState(() => _mon = null);
        });
      }
      return;
    }
    final o = _dragObj == null ? null : l.obj(_dragObj!);
    if (o != null && _hold != null) {
      l.send('${o.path}/pos', [_r2(_hold!.$1), _r2(_hold!.$2)]);
      // kurz halten, bis der Stand des Servers die neue Position zeigt
      _release = Timer(const Duration(milliseconds: 250), () {
        if (mounted) setState(() => _dragObj = _hold = null);
      });
    } else {
      _dragObj = _hold = null;
    }
  }

  void _wheel(PointerSignalEvent e) {
    if (e is! PointerScrollEvent) return;
    setState(() {
      final (mx, my) = view.toM(e.localPosition, _size);
      final span =
          (view.span * math.exp(e.scrollDelta.dy * 0.0015)).clamp(8.0, 5000.0);
      final k = span / view.span;
      view.cx = mx + (view.cx - mx) * k;
      view.cy = my + (view.cy - my) * k;
      view.span = span;
    });
  }

  void _addObj(String def) {
    l.send('/add', [def, _r1(view.cx), _r1(view.cy), 0]);
  }

  @override
  Widget build(BuildContext context) {
    if (!_fitted && l.zones.isNotEmpty) {
      _fitted = true;
      view.fit(l.zones);
    }
    final sel = _sel;
    stageHasSelection = sel != null;
    final o = _selObj;
    final spk = sel != null && sel.spk
        ? l.speakers.indexWhere((s) => s.name == sel.id)
        : -1;
    final Widget? inspector = o != null
        ? ObjInspector(l, o, key: ValueKey('obj:${o.id}'), onClose: _close)
        : spk >= 0
            ? SpkInspector(l, spk,
                key: ValueKey('spk:${sel!.id}'), onClose: _close)
            : _scene
                ? SceneInspector(l,
                    key: const Key('sceneInspector'),
                    onClose: () => setState(() => _scene = false))
                : null;

    final map = LayoutBuilder(builder: (context, box) {
      _size = box.biggest;
      return Listener(
        onPointerSignal: _wheel,
        onPointerDown: (e) => _down = e.localPosition,
        child: GestureDetector(
          key: const Key('stageMap'),
          behavior: HitTestBehavior.opaque,
          onTapUp: _tap,
          // lange drücken löscht erst beim Loslassen und nur ohne Bewegung
          onLongPressEnd: (d) {
            if ((d.localPosition - (_down ?? d.localPosition)).distance < 8) {
              _deletePoint(d.localPosition);
            }
          },
          onSecondaryTapUp: (d) => _deletePoint(d.localPosition),
          onScaleStart: _start,
          onScaleUpdate: _update,
          onScaleEnd: _end,
          child: CustomPaint(
            size: Size.infinite,
            painter: _MapPainter(l, view, sel, _dragObj, _hold,
                gizmo: _gizmo, monitor: _mon ?? l.monitor),
          ),
        ),
      );
    });

    final stage = Stack(children: [
      Positioned.fill(child: ClipRect(child: map)),
      Positioned(
        left: 24,
        top: 24,
        child: Row(children: [
          _AddButton(l, enabled: !_locked && !l.locked, onAdd: _addObj),
          const SizedBox(width: 4),
          _MapButton(
              key: const Key('fit'),
              tip: 'Ganzes Gelände zeigen',
              icon: Icons.fit_screen,
              onTap: () => setState(() => view.fit(l.zones))),
          const SizedBox(width: 4),
          _MapButton(
              key: const Key('sceneBtn'),
              tip: 'Szene und Raumhall',
              icon: Icons.tune,
              onTap: () => setState(() {
                    _sel = null;
                    _scene = !_scene;
                  })),
        ]),
      ),
    ]);

    return LayoutBuilder(builder: (context, box) {
      if (box.maxWidth >= 820) {
        return Row(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          Expanded(child: stage),
          Container(
            width: 360,
            decoration: const BoxDecoration(
                color: ScColors.surface,
                border: Border(left: BorderSide(color: ScColors.divider))),
            child: inspector ??
                (l.connected
                    ? SceneInspector(l, key: const Key('sceneInspector'))
                    : null) ??
                const Padding(
                    padding: EdgeInsets.all(20),
                    child: Text(
                        'Objekt ziehen = Position. Objekt oder Lautsprecher antippen = einstellen. '
                        '🎧 ziehen = Abhörplatz der Kopfhörer-Vorschau. Mausrad oder zwei Finger = Zoom.',
                        style: TextStyle(color: ScColors.textSecondary))),
          ),
        ]);
      }
      return Column(children: [
        Expanded(child: stage),
        if (inspector != null)
          Container(
            height: math.min(box.maxHeight * 0.5, 360),
            decoration: const BoxDecoration(
                color: ScColors.surface,
                border: Border(top: BorderSide(color: ScColors.divider))),
            child: inspector,
          ),
      ]);
    });
  }

  void _close() => setState(() => _sel = null);
}

double _r1(double v) => (v * 10).round() / 10;
double _r2(double v) => (v * 100).round() / 100;

/// Objekte außerhalb des Ausschnitts bleiben am Rand sichtbar.
Offset _clampPx(Offset p, Size s) {
  const pad = 14.0;
  if (p.dx >= pad &&
      p.dy >= pad &&
      p.dx <= s.width - pad &&
      p.dy <= s.height - pad) {
    return p;
  }
  return Offset(
      p.dx.clamp(pad, math.max(pad, s.width - pad)),
      p.dy.clamp(
          math.min(pad + 38, s.height / 2), math.max(pad, s.height - pad)));
}

/// Objekt entfernen (blendet 2 s aus); fragt vorher nach, weil es kein Rückgängig gibt.
Future<void> removeObj(BuildContext context, StageLink l, StageObj o) async {
  final ok = await showDialog<bool>(
    context: context,
    builder: (c) => AlertDialog(
      title: Text('„${o.id}“ entfernen?'),
      content:
          const Text('Das Objekt blendet in 2 s aus und verlässt die Szene.'),
      actions: [
        TextButton(
            onPressed: () => Navigator.pop(c, false),
            child: const Text('Abbrechen')),
        FilledButton(
            onPressed: () => Navigator.pop(c, true),
            child: const Text('Entfernen')),
      ],
    ),
  );
  if (ok != true) return;
  // Bewegungen und andere Verbindungen des Objekts mit entfernen (wie im Browser-Pult)
  l.graph.removeObjLinks(o.id);
  l.commitGraph(now: true);
  l.send('/obj/${o.id}/remove', [2]);
}

class _MapButton extends StatelessWidget {
  final String tip;
  final IconData icon;
  final VoidCallback? onTap;
  const _MapButton(
      {super.key, required this.tip, required this.icon, this.onTap});
  @override
  Widget build(BuildContext context) => Material(
        color: ScColors.surface2.withValues(alpha: 0.9),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
        clipBehavior: Clip.antiAlias,
        child: IconButton(
            tooltip: tip,
            icon: Icon(icon, size: 18),
            style: IconButton.styleFrom(
                fixedSize: const Size.square(40),
                minimumSize: const Size.square(40),
                tapTargetSize: MaterialTapTargetSize.shrinkWrap),
            padding: EdgeInsets.zero,
            onPressed: onTap),
      );
}

/// „＋ Objekt“: Klang aus der Bibliothek in die Mitte des Ausschnitts setzen.
class _AddButton extends StatelessWidget {
  final StageLink l;
  final bool enabled;
  final ValueChanged<String> onAdd;
  const _AddButton(this.l, {required this.enabled, required this.onAdd});
  @override
  Widget build(BuildContext context) => Material(
        color: ScColors.surface2.withValues(alpha: 0.9),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
        clipBehavior: Clip.antiAlias,
        child: PopupMenuButton<String>(
          key: const Key('addObj'),
          enabled: enabled && l.sources.isNotEmpty,
          tooltip: 'Klang als neues Objekt in die Mitte der Karte setzen',
          onSelected: onAdd,
          itemBuilder: (_) => [
            for (final s in l.sources)
              PopupMenuItem(
                key: Key('src:${s.$1}'),
                value: s.$1,
                height: 36,
                child: Row(children: [
                  Expanded(child: Text(s.$2, overflow: TextOverflow.ellipsis)),
                  const SizedBox(width: 10),
                  Text(_modeNames[s.$3] ?? s.$3,
                      style: const TextStyle(
                          color: ScColors.textSecondary, fontSize: 12)),
                ]),
              ),
          ],
          child: const Padding(
            padding: EdgeInsets.symmetric(horizontal: 14, vertical: 10),
            child: Row(mainAxisSize: MainAxisSize.min, children: [
              Icon(Icons.add, size: 16),
              SizedBox(width: 4),
              Text('Objekt', style: TextStyle(fontSize: 13)),
            ]),
          ),
        ),
      );
}

// ------------------------------------------------------------------ Zeichnen
class _MapPainter extends CustomPainter {
  final StageLink l;
  final MapView v;
  final StageSel? sel;
  final String? dragObj;
  final (double, double)? hold;
  final GNode? gizmo;
  final (double, double)? monitor;
  _MapPainter(this.l, this.v, this.sel, this.dragObj, this.hold,
      {this.gizmo, this.monitor});

  static const _gizmoColor = Color(0xFF5CC46A);

  /// Gestrichelte Linie durch [pts] (Bildpunkte)
  static void _dashed(Canvas c, List<Offset> pts, Paint paint) {
    const on = 5.0, off = 4.0;
    var draw = true, left = on;
    for (var i = 0; i + 1 < pts.length; i++) {
      var a = pts[i];
      final b = pts[i + 1];
      var seg = (b - a).distance;
      while (seg > 0) {
        final st = math.min(left, seg);
        final nb = a + (b - a) * (st / seg);
        if (draw) c.drawLine(a, nb, paint);
        seg -= st;
        left -= st;
        a = nb;
        if (left <= 0) {
          draw = !draw;
          left = draw ? on : off;
        }
      }
    }
  }

  static List<Offset> _ellipse(Offset m, double rx, double ry) => [
        for (var i = 0; i <= 64; i++)
          m +
              Offset(rx * math.cos(i / 64 * 2 * math.pi),
                  ry * math.sin(i / 64 * 2 * math.pi))
      ];

  void _paintGizmo(Canvas c, Size s, GNode n) {
    final k = v.scale(s);
    final p = n['p'] as Map<String, dynamic>;
    final line = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1.5
      ..color = _gizmoColor;
    final fill = Paint()..color = _gizmoColor.withValues(alpha: 0.06);
    final m = v.toPx(gnum(p['cx']), gnum(p['cy']), s);
    switch (n['type']) {
      case 'path':
        _dashed(c, [for (final q in pathLine(n)) v.toPx(q[0], q[1], s)], line);
      case 'orbit':
        _dashed(c, _ellipse(m, gnum(p['rx']) * k, gnum(p['ry']) * k), line);
      case 'randpos':
        final w = gnum(p['w']) * k, h = gnum(p['h']) * k;
        if (p['shape'] == 'circle') {
          c.drawOval(Rect.fromCenter(center: m, width: w, height: h), fill);
          _dashed(c, _ellipse(m, w / 2, h / 2), line);
        } else {
          final r = Rect.fromCenter(center: m, width: w, height: h);
          c.drawRect(r, fill);
          _dashed(
              c,
              [r.topLeft, r.topRight, r.bottomRight, r.bottomLeft, r.topLeft],
              line);
        }
      case 'wander':
        final r = gnum(p['radius']) * k;
        c.drawCircle(m, r, fill);
        _dashed(c, _ellipse(m, r, r), line);
    }
    final hFill = Paint()..color = const Color(0xFF101011);
    final hLine = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = 2
      ..color = _gizmoColor;
    for (final h in motionHandles(l.graph, n)) {
      final q = v.toPx(h.x, h.y, s);
      if (h.square) {
        final r = Rect.fromCenter(center: q, width: 10, height: 10);
        c.drawRect(r, hFill);
        c.drawRect(r, hLine);
      } else {
        c.drawCircle(q, 5.5, hFill);
        c.drawCircle(q, 5.5, hLine);
      }
    }
  }

  static const _zoneStyle = {
    'area': (Color(0xFF141D17), Color(0xFF2D4A33)),
    'stage': (Color(0xFF2A2418), Color(0xFF6B5830)),
    'audience': (Color(0x00000000), Color(0xFF3B6A47)),
  };

  void _text(Canvas c, String s, Offset at, Color col,
      {double size = 11,
      bool right = false,
      bool outline = false,
      bool bold = false,
      bool caps = false}) {
    final tp = TextPainter(
      text: TextSpan(
          text: s,
          style: TextStyle(
              fontFamily: ScText.font,
              color: col,
              fontSize: size,
              fontWeight: bold ? FontWeight.w600 : FontWeight.w400,
              letterSpacing: caps ? 0.8 : 0,
              fontFeatures: const [
                FontFeature.tabularFigures()
              ],
              shadows: [
                if (outline)
                  const Shadow(color: Color(0xFF101011), blurRadius: 3),
                if (outline)
                  const Shadow(color: Color(0xFF101011), blurRadius: 3),
              ])),
      textDirection: TextDirection.ltr,
    )..layout();
    tp.paint(c, right ? at - Offset(tp.width, 0) : at);
  }

  /// Namensschild: Text auf abgerundeter Fläche, links oder rechts von [at]
  void _tag(Canvas c, String s, Offset at, Color fg, Color bg,
      {bool left = false, Color? border}) {
    final tp = TextPainter(
      text: TextSpan(
          text: s,
          style: TextStyle(
              fontFamily: ScText.font,
              color: fg,
              fontSize: 11,
              fontWeight: FontWeight.w500)),
      textDirection: TextDirection.ltr,
    )..layout();
    final w = tp.width + 10, h = tp.height + 4;
    final r = RRect.fromRectAndRadius(
        Rect.fromLTWH(left ? at.dx - w : at.dx, at.dy - h / 2, w, h),
        const Radius.circular(3));
    c.drawRRect(r, Paint()..color = bg);
    if (border != null) {
      c.drawRRect(
          r,
          Paint()
            ..style = PaintingStyle.stroke
            ..color = border);
    }
    tp.paint(c, Offset(r.left + 5, r.top + 2));
  }

  @override
  void paint(Canvas c, Size s) {
    if (s.width < 10) return;
    final k = v.scale(s);
    c.drawRect(Offset.zero & s, Paint()..color = const Color(0xFF101011));

    // Raster: feine Linien je Schritt, kräftigere alle 5 Schritte, Achsen hervorgehoben
    final step = const <double>[1, 2, 5, 10, 25, 50, 100, 250, 500, 1000]
        .firstWhere((st) => st * k > 22, orElse: () => 1000);
    final (x0, y0) = v.toM(Offset.zero, s);
    final (x1, y1) = v.toM(Offset(s.width, s.height), s);
    final grid = Paint()..strokeWidth = 1;
    Color gc(double m) => m.abs() < 1e-6
        ? const Color(0xFF39393B)
        : (m / step).round() % 5 == 0
            ? const Color(0xFF222223)
            : const Color(0xFF18181A);
    for (var x = (x0 / step).ceil() * step; x < x1; x += step) {
      final px = v.toPx(x, 0, s).dx;
      c.drawLine(Offset(px, 0), Offset(px, s.height), grid..color = gc(x));
    }
    for (var y = (y0 / step).ceil() * step; y < y1; y += step) {
      final py = v.toPx(0, y, s).dy;
      c.drawLine(Offset(0, py), Offset(s.width, py), grid..color = gc(y));
    }
    // Zonen: Gelände, Publikum, Bühne
    const order = {'area': 0, 'audience': 1, 'stage': 2};
    final zones = [...l.zones]
      ..sort((a, b) => (order[a.kind] ?? 3).compareTo(order[b.kind] ?? 3));
    for (final z in zones) {
      final st = _zoneStyle[z.kind] ?? _zoneStyle['audience']!;
      final r = Rect.fromLTWH(
          v.toPx(z.x, z.y, s).dx, v.toPx(z.x, z.y, s).dy, z.w * k, z.h * k);
      c.drawRect(r, Paint()..color = st.$1);
      c.drawRect(
          r,
          Paint()
            ..style = PaintingStyle.stroke
            ..color = st.$2);
      _text(c, (z.name.isEmpty ? z.kind : z.name).toUpperCase(),
          r.topRight + const Offset(-6, 4), st.$2,
          size: 10, bold: true, caps: true, right: true);
    }

    // Lautsprecher mit Pegel
    for (var i = 0; i < l.speakers.length; i++) {
      final sp = l.speakers[i];
      final p = v.toPx(sp.x, sp.y, s);
      final lv = i < l.meters.length ? l.meters[i] : 0.0;
      final db = lv > 0 ? 20 * math.log(lv) / math.ln10 : -99.0;
      final t = ((db + 50) / 50).clamp(0.0, 1.0);
      final mute = i < l.spkMute.length && l.spkMute[i];
      final test = i < l.spkTest.length && l.spkTest[i];
      final on = sel != null && sel!.spk && sel!.id == sp.name;
      // Pegelbalken rechts neben dem Lautsprecher
      final mb = Rect.fromLTWH(p.dx + 8, p.dy - 7, 3, 14);
      c.drawRect(mb, Paint()..color = const Color(0xFF262627));
      if (t > 0) {
        c.drawRect(
            Rect.fromLTRB(
                mb.left, mb.bottom - mb.height * t, mb.right, mb.bottom),
            Paint()
              ..color = db > -3
                  ? const Color(0xFFE2574C)
                  : db > -12
                      ? const Color(0xFFE0C03A)
                      : const Color(0xFF4CC46A));
      }
      final box = RRect.fromRectAndRadius(
          Rect.fromCenter(center: p, width: 11, height: 11),
          const Radius.circular(2));
      c.drawRRect(
          box,
          Paint()
            ..color = mute
                ? const Color(0xFF5A2A2A)
                : test
                    ? const Color(0xFFE0A63A)
                    : sp.role == 'sub'
                        ? const Color(0xFF6D7FA8)
                        : const Color(0xFFB0B0AE));
      if (on) {
        c.drawRRect(
            box,
            Paint()
              ..style = PaintingStyle.stroke
              ..strokeWidth = 2
              ..color = _selColor);
      }
      _text(c, sp.name + (mute ? ' · stumm' : ''), p + const Offset(-6, 9),
          on ? _selColor : const Color(0xFF757577),
          size: 9.5, bold: on);
    }

    // Abhörplatz der Kopfhörer-Vorschau
    final m = monitor;
    if (m != null) {
      final q = v.toPx(m.$1, m.$2, s);
      c.drawCircle(q, 11, Paint()..color = const Color(0xE6202021));
      c.drawCircle(
          q,
          11,
          Paint()
            ..style = PaintingStyle.stroke
            ..color = const Color(0xFFA3A3A1));
      final ic = TextPainter(
          text: TextSpan(
              text: String.fromCharCode(Icons.headphones.codePoint),
              style: TextStyle(
                  fontFamily: Icons.headphones.fontFamily,
                  package: Icons.headphones.fontPackage,
                  fontSize: 14,
                  color: Colors.white)),
          textDirection: TextDirection.ltr)
        ..layout();
      ic.paint(c, q - Offset(ic.width / 2, ic.height / 2));
    }

    // Bewegung des gewählten Objekts mit ihren Griffen
    if (gizmo != null) _paintGizmo(c, s, gizmo!);
    final rulerK = k;

    // Objekte
    for (final o in l.objs) {
      final (ox, oy) = o.id == dragObj && hold != null ? hold! : (o.x, o.y);
      final raw = v.toPx(ox, oy, s);
      final p = _clampPx(raw, s);
      final off = p != raw;
      final col = objColor(o).withValues(alpha: o.mute ? 0.35 : 1);
      final on = sel != null && !sel!.spk && sel!.id == o.id;
      if (o.width > 0 && !off) {
        c.drawCircle(
            p, o.width * k, Paint()..color = col.withValues(alpha: 0.06));
        c.drawCircle(
            p,
            o.width * k,
            Paint()
              ..style = PaintingStyle.stroke
              ..color = col.withValues(alpha: 0.3));
      }
      if (on) {
        c.drawCircle(
            p,
            14,
            Paint()
              ..style = PaintingStyle.stroke
              ..strokeWidth = 1.5
              ..color = _selColor);
      }
      if (!off) c.drawCircle(p, 8, Paint()..color = col);
      c.drawCircle(
          p,
          8,
          Paint()
            ..style = PaintingStyle.stroke
            ..strokeWidth = 2
            ..color = col);
      if (l.driven.contains(o.id)) {
        // Punkt = wird vom Graphen bewegt
        c.drawCircle(p, 3, Paint()..color = const Color(0xFF101011));
      }
      final flip = p.dx > s.width - 150;
      final dist = math
          .sqrt(
              math.pow(ox - l.listener.$1, 2) + math.pow(oy - l.listener.$2, 2))
          .round();
      _tag(
          c,
          off ? '${objName(l, o.id)} · $dist m' : objName(l, o.id),
          p + Offset(flip ? -13 : 13, 0),
          on
              ? Colors.white
              : const Color(0xFFDADAD8).withValues(alpha: o.mute ? 0.5 : 1),
          on ? const Color(0xE61B3A55) : const Color(0xD9202021),
          left: flip,
          border: on ? _selColor : col.withValues(alpha: 0.45));
    }
    _rulers(c, s, rulerK);
  }

  /// Lineal am oberen und linken Rand, Maßstabsbalken unten links
  void _rulers(Canvas c, Size s, double k) {
    const band = 16.0, col = Color(0xFF6B6B6D);
    final bg = Paint()..color = const Color(0xE6101011);
    c.drawRect(Rect.fromLTWH(0, 0, s.width, band), bg);
    c.drawRect(Rect.fromLTWH(0, band, band, s.height - band), bg);
    final major = const <double>[1, 2, 5, 10, 25, 50, 100, 250, 500, 1000]
        .firstWhere((st) => st * k > 70, orElse: () => 1000);
    final (x0, y0) = v.toM(Offset.zero, s);
    final (x1, y1) = v.toM(Offset(s.width, s.height), s);
    final tick = Paint()
      ..color = const Color(0xFF444446)
      ..strokeWidth = 1;
    String lab(double m) =>
        m == m.roundToDouble() ? '${m.round()}' : m.toStringAsFixed(1);
    for (var x = (x0 / major).ceil() * major; x < x1; x += major) {
      final px = v.toPx(x, 0, s).dx;
      if (px < band + 4) continue;
      c.drawLine(Offset(px, band - 5), Offset(px, band), tick);
      _text(c, lab(x), Offset(px + 3, 2), col, size: 9.5);
    }
    for (var y = (y0 / major).ceil() * major; y < y1; y += major) {
      final py = v.toPx(0, y, s).dy;
      if (py < band + 4) continue;
      c.drawLine(Offset(band - 5, py), Offset(band, py), tick);
      c.save();
      c.translate(2, py - 3);
      c.rotate(-math.pi / 2);
      _text(c, lab(y), Offset.zero, col, size: 9.5, right: true);
      c.restore();
    }
    c.drawLine(Offset(0, band), Offset(s.width, band), tick);
    c.drawLine(Offset(band, band), Offset(band, s.height), tick);
    // Maßstab
    final bar = major * k;
    final o = Offset(band + 12, s.height - 14);
    final p = Paint()
      ..color = const Color(0xFFA3A3A1)
      ..strokeWidth = 1.5;
    c.drawLine(o, o + Offset(bar, 0), p);
    c.drawLine(o + const Offset(0, -4), o + const Offset(0, 2), p);
    c.drawLine(o + Offset(bar, -4), o + Offset(bar, 2), p);
    _text(
        c, '${lab(major)} m', o + Offset(bar + 6, -7), const Color(0xFFA3A3A1),
        size: 10, outline: true);
  }

  @override
  bool shouldRepaint(_MapPainter old) =>
      true; // Pegel und Positionen ändern sich laufend
}

// ------------------------------------------------------------------ Inspektor: Objekt
class ObjInspector extends StatelessWidget {
  final StageLink l;
  final StageObj o;
  final VoidCallback onClose;
  const ObjInspector(this.l, this.o, {super.key, required this.onClose});

  @override
  Widget build(BuildContext context) {
    final locked = !l.connected;
    final driven = l.driven.contains(o.id);
    final mode = _modeNames[o.mode];
    return ListView(
        padding: const EdgeInsets.fromLTRB(12, 6, 6, 12),
        children: [
          Row(children: [
            Container(
                width: 12,
                height: 12,
                decoration:
                    BoxDecoration(color: objColor(o), shape: BoxShape.circle)),
            const SizedBox(width: 8),
            Expanded(
              child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(objName(l, o.id),
                        key: const Key('objName'),
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(
                            fontSize: 15, fontWeight: FontWeight.w600)),
                    Text(
                        o.isMic
                            ? 'Mikroport'
                            : mode == null
                                ? o.srcName
                                : '${o.srcName} · $mode',
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(
                            color: ScColors.textSecondary, fontSize: 12)),
                  ]),
            ),
            if (o.trig)
              IconButton(
                  key: const Key('objTrig'),
                  tooltip: 'Jetzt auslösen',
                  icon: const Icon(Icons.play_arrow),
                  onPressed:
                      locked ? null : () => l.send('/obj/${o.id}/trigger')),
            TextButton(
              key: const Key('objMute'),
              style: TextButton.styleFrom(
                minimumSize: const Size(44, 36),
                backgroundColor: o.mute ? ScColors.error : ScColors.surface2,
                foregroundColor: o.mute ? Colors.black : ScColors.textPrimary,
              ),
              onPressed: locked
                  ? null
                  : () => l.send('${o.path}/mute', [o.mute ? 0 : 1]),
              child: const Text('M'),
            ),
            if (!o.isMic)
              IconButton(
                  key: const Key('objDel'),
                  tooltip: 'Entfernen (blendet 2 s aus)',
                  icon: const Icon(Icons.delete_outline, size: 20),
                  onPressed: locked || l.locked
                      ? null
                      : () => removeObj(context, l, o)),
            IconButton(
                tooltip: 'Auswahl aufheben',
                icon: const Icon(Icons.close, size: 20),
                onPressed: onClose),
          ]),
          const StageHead('Position'),
          if (driven)
            StageNote(
                'x / y ${o.x.toStringAsFixed(1)} / ${o.y.toStringAsFixed(1)} m – '
                'folgt der Bewegung.')
          else
            Row(children: [
              const SizedBox(width: 44, child: Text('x / y')),
              Expanded(
                child: StageField(
                    key: const Key('objX'),
                    value: o.x.toStringAsFixed(1),
                    number: true,
                    onCommit: (t) => _pos(t, null)),
              ),
              const SizedBox(width: 6),
              Expanded(
                child: StageField(
                    key: const Key('objY'),
                    value: o.y.toStringAsFixed(1),
                    number: true,
                    onCommit: (t) => _pos(null, t)),
              ),
              const SizedBox(width: 6),
              const Text('m', style: TextStyle(color: ScColors.textSecondary)),
            ]),
          if (o.src == 'src_bigben')
            BigBenCard(l, o.id, key: Key('bb:${o.id}')),
          if (o.src == 'src_loco') LocoCard(l, o.id, key: Key('loco:${o.id}')),
          if (!o.isMic) ..._motion(context, locked),
          const StageHead('Pegel & Klang'),
          for (final p in objParams)
            if (!objParamHidden(o, p.key))
              ParamSlider(
                key: Key('p:${p.key}'),
                // verbunden liefert der Graph den Pegel, der Regler ist dann der Trim dazu
                name: p.key == 'gain' &&
                        l.graph.linkInto(GraphDoc.tgt(o.id), 'gain') != null
                    ? 'Trim'
                    : p.name,
                tip: p.tip,
                value: o.param(p.key),
                min: p.min,
                max: p.max,
                step: p.step,
                log: p.log,
                fmt: p.fmt,
                onChanged: locked
                    ? null
                    : (x) => p.key == 'gain'
                        ? l.send('${o.path}/gain', [x, 0.1])
                        : l.send('/obj/${o.id}/${p.key}', [x]),
              ),
          if (!o.isMic)
            FxSection(l, 'obj:${o.id}',
                key: Key('fxsec:${o.id}'),
                title: 'Effekte (VST3)',
                empty:
                    'Plugins liegen zwischen Klangquelle und Verräumlichung (gilt für dieses Objekt allein). '
                    'Für Effekte auf mehrere Objekte: Graph → Knoten „Effekte (VST3)“ oder „Plugin“.'),
        ]);
  }

  /// Auswahl „Bewegung“ und die Einstellungen der gewählten Bewegung
  List<Widget> _motion(BuildContext context, bool locked) {
    final g = l.graph;
    final n = g.driver(o.id);
    final type = n == null ? '' : '${n['type']}';
    final others = [
      for (final q in l.objs)
        if (q.id != o.id) q.id
    ];
    final out = <Widget>[
      StageRow(
        'Bewegung',
        IgnorePointer(
          ignoring: locked,
          child: StageSelect(
            key: const Key('motion'),
            value: type,
            options: [
              ('', 'fest (von Hand)'),
              for (final e in motionNames.entries) (e.key, e.value),
              if (n != null && !motionNames.containsKey(type))
                (type, 'vom Graphen (${motionNodeNames[type] ?? type})'),
            ],
            onChanged: (k) {
              if (!motionNames.containsKey(k) && k.isNotEmpty) return;
              final extra = g.setMotion(
                  objId: o.id,
                  x: o.x,
                  y: o.y,
                  kind: k,
                  trig: o.trig,
                  smode: o.mode,
                  others: others);
              l.commitGraph(now: true);
              for (final (addr, args) in extra) {
                l.send(addr, args);
              }
            },
          ),
        ),
      ),
    ];
    if (n == null) return out;
    final p = n['p'] as Map<String, dynamic>;
    final id = '${n['id']}';
    void set(String key, Object v) {
      p[key] = v;
      l.commitGraph(now: true);
    }

    for (final f in motionFields[type] ?? const <MotionField>[]) {
      if (f.input && g.linkInto(id, f.key) != null) {
        out.add(StageRow(
            f.label,
            const Text('aus dem Graphen',
                style: TextStyle(color: ScColors.textSecondary))));
        continue;
      }
      final Widget w = switch (f.kind) {
        'sel' => StageSelect(
            key: Key('m:${f.key}'),
            value: '${p[f.key] ?? f.def}',
            options: [for (final e in f.options.entries) (e.key, e.value)],
            onChanged: (v) => set(f.key, f.def is num ? num.parse(v) : v)),
        'bool' => Align(
            alignment: Alignment.centerLeft,
            child: Switch(
                key: Key('m:${f.key}'),
                value: p[f.key] is bool ? p[f.key] as bool : f.def == true,
                onChanged: locked ? null : (v) => set(f.key, v))),
        'obj' => StageSelect(
            key: Key('m:${f.key}'),
            value: '${p[f.key] ?? ''}',
            options: [('', '– wählen –'), for (final q in others) (q, q)],
            onChanged: (v) => set(f.key, v)),
        _ => Row(children: [
            Expanded(
              child: StageField(
                  key: Key('m:${f.key}'),
                  value: _fmtNum(gnum(p[f.key], (f.def as num).toDouble())),
                  number: true,
                  onCommit: (t) {
                    final v = double.tryParse(t.trim().replaceAll(',', '.'));
                    if (v != null) set(f.key, v.clamp(f.min, f.max));
                  }),
            ),
            if (f.unit.isNotEmpty) ...[
              const SizedBox(width: 6),
              SizedBox(
                  width: 14,
                  child: Text(f.unit,
                      style: const TextStyle(color: ScColors.textSecondary))),
            ],
          ]),
      };
      out.add(StageRow(f.label, IgnorePointer(ignoring: locked, child: w)));
    }
    if (type == 'path') {
      out.add(Align(
        alignment: Alignment.centerLeft,
        child: TextButton.icon(
            key: const Key('addPoint'),
            icon: const Icon(Icons.add, size: 18),
            label: Text('Punkt anhängen (${pathPts(n).length} Punkte)'),
            onPressed: locked
                ? null
                : () {
                    appendPathPoint(n);
                    l.commitGraph(now: true);
                  }),
      ));
    }
    final tip = motionTip(type, trig: o.trig);
    if (tip.isNotEmpty) out.add(StageNote(tip));
    return out;
  }

  static String _fmtNum(double v) =>
      v == v.roundToDouble() ? v.toStringAsFixed(0) : '${_r2(v)}';

  void _pos(String? x, String? y) {
    double? num(String? t) =>
        t == null ? null : double.tryParse(t.trim().replaceAll(',', '.'));
    final nx = num(x) ?? o.x, ny = num(y) ?? o.y;
    l.send('${o.path}/pos', [nx, ny]);
  }
}

// ------------------------------------------------------------------ Inspektor: Lautsprecher
class SpkInspector extends StatelessWidget {
  final StageLink l;
  final int i;
  final VoidCallback onClose;
  const SpkInspector(this.l, this.i, {super.key, required this.onClose});

  @override
  Widget build(BuildContext context) {
    final sp = l.speakers[i];
    final locked = !l.connected;
    final mute = i < l.spkMute.length && l.spkMute[i];
    final test = i < l.spkTest.length && l.spkTest[i];
    Widget toggle(String key, String text, bool on, String cmd, String tip) =>
        Tooltip(
          message: tip,
          child: TextButton(
            key: Key(key),
            style: TextButton.styleFrom(
              backgroundColor: !on
                  ? ScColors.surface2
                  : cmd == 'mute'
                      ? ScColors.error
                      : ScColors.warn,
              foregroundColor: on ? Colors.black : ScColors.textPrimary,
            ),
            onPressed: locked
                ? null
                : () => l.send('/spk/${sp.name}/$cmd', [on ? 0 : 1]),
            child: Text(text),
          ),
        );
    return ListView(
        padding: const EdgeInsets.fromLTRB(12, 6, 6, 12),
        children: [
          Row(children: [
            Expanded(
              child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text('Lautsprecher ${sp.name}',
                        key: const Key('spkName'),
                        style: const TextStyle(
                            fontSize: 15, fontWeight: FontWeight.w600)),
                    Text('Ausgang ${i + 1} · ${_roleNames[sp.role] ?? sp.role}',
                        style: const TextStyle(
                            color: ScColors.textSecondary, fontSize: 12)),
                  ]),
            ),
            IconButton(
                tooltip: 'Auswahl aufheben',
                icon: const Icon(Icons.close, size: 20),
                onPressed: onClose),
          ]),
          const StageHead('Einmessen'),
          Row(children: [
            toggle('spkTest', 'Testrauschen', test, 'test',
                'Rosa Rauschen (gepulst) nur auf diesem Lautsprecher'),
            const SizedBox(width: 8),
            toggle('spkMute', 'Stumm', mute, 'mute',
                'Diesen Lautsprecher stummschalten'),
          ]),
          const SizedBox(height: 6),
          ParamSlider(
            key: const Key('spkTrim'),
            name: 'Trim',
            tip: 'Pegelabgleich dieses Lautsprechers',
            value: i < l.spkTrim.length ? l.spkTrim[i] : 0,
            min: -24,
            max: 12,
            step: 0.5,
            fmt: (v) => '${v.toStringAsFixed(1)} dB',
            onChanged:
                locked ? null : (x) => l.send('/spk/${sp.name}/trim', [x]),
          ),
          StageNote(
              'Position ${sp.x} / ${sp.y} m – verschieben vorerst im Browser-Pult unter „Einrichten“.'),
        ]);
  }
}

/// Regler mit Name und Wert; hält beim Ziehen den eigenen Wert und folgt sonst dem Server.
/// [log] verteilt den Bereich logarithmisch (Frequenzen).
class ParamSlider extends StatefulWidget {
  final String name, tip;
  final double value, min, max, step;
  final bool log;
  final String Function(double) fmt;
  final ValueChanged<double>? onChanged;
  const ParamSlider(
      {super.key,
      required this.name,
      required this.value,
      required this.min,
      required this.max,
      required this.fmt,
      required this.onChanged,
      this.tip = '',
      this.step = 0,
      this.log = false});
  @override
  State<ParamSlider> createState() => _ParamSliderState();
}

class _ParamSliderState extends State<ParamSlider> {
  double? _drag;

  double _toPos(double v) {
    final x = v.clamp(widget.min, widget.max);
    return widget.log
        ? math.log(x / widget.min) / math.log(widget.max / widget.min)
        : (x - widget.min) / (widget.max - widget.min);
  }

  double _fromPos(double t) {
    if (widget.log) {
      return widget.min * math.pow(widget.max / widget.min, t);
    }
    final v = widget.min + t * (widget.max - widget.min);
    return widget.step > 0 ? (v / widget.step).round() * widget.step : v;
  }

  @override
  Widget build(BuildContext context) {
    final v = _drag ?? widget.value;
    return Tooltip(
      message: widget.tip,
      waitDuration: const Duration(milliseconds: 600),
      child: SizedBox(
        height: 30,
        child: Row(children: [
          SizedBox(
              width: 84,
              child: Text(widget.name,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(fontSize: 13))),
          Expanded(
            child: SliderTheme(
              data: SliderTheme.of(context).copyWith(
                  trackHeight: 2,
                  thumbShape:
                      const RoundSliderThumbShape(enabledThumbRadius: 6),
                  overlayShape:
                      const RoundSliderOverlayShape(overlayRadius: 12),
                  inactiveTrackColor: ScColors.divider),
              child: Slider(
                value: _toPos(v),
                activeColor: ScColors.textDim,
                onChangeStart: widget.onChanged == null
                    ? null
                    : (t) => setState(() => _drag = _fromPos(t)),
                onChanged: widget.onChanged == null
                    ? null
                    : (t) {
                        final x = _fromPos(t);
                        setState(() => _drag = x);
                        widget.onChanged!(x);
                      },
                onChangeEnd: (_) => setState(() => _drag = null),
              ),
            ),
          ),
          SizedBox(
              width: 68,
              child: Text(widget.fmt(v),
                  textAlign: TextAlign.right,
                  style: const TextStyle(
                      color: ScColors.textSecondary,
                      fontSize: 12,
                      fontFeatures: [FontFeature.tabularFigures()]))),
        ]),
      ),
    );
  }
}
