// Bühnen-Ansicht: Gelände von oben wie im Browser-Pult (ui/js/map.js). Objekte ziehen, Objekt und
// Lautsprecher im Inspektor einstellen, Klang aus der Bibliothek als neues Objekt setzen.
// Bewegungen (Pfad, Kreis, Fläche), Effekte und das Einrichten des Geländes bleiben vorerst im Browser-Pult.
import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/gestures.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../showcontrol/ui/design_system/sc_colors.dart';
import 'fields.dart';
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
bool _hidden(StageObj o, String k) {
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

// ------------------------------------------------------------------ Ansicht
class StagePane extends StatefulWidget {
  final StageLink l;
  const StagePane(this.l, {super.key});
  @override
  State<StagePane> createState() => StagePaneState();
}

class StagePaneState extends State<StagePane> {
  final view = MapView();
  StageSel? _sel;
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
        !o.isMic) {
      removeObj(context, l, o);
      return KeyEventResult.handled;
    }
    return KeyEventResult.ignored;
  }

  StageObj? get _selObj => _sel == null || _sel!.spk ? null : l.obj(_sel!.id);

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
    _noPan = false;
    if (d.pointerCount != 1 || _locked) return;
    // Treffer dort prüfen, wo der Finger aufgesetzt hat: die Geste beginnt erst nach den
    // ersten Pixeln Bewegung, bei schnellem Ziehen schon neben dem Objekt
    final h = _hit(_down ?? d.localFocalPoint);
    if (h == null || h.spk) return;
    setState(() => _sel = h);
    // vom Graphen bewegte Objekte folgen ihrer Bewegung, nicht dem Finger –
    // und die Karte soll dabei auch nicht wegrutschen
    if (l.driven.contains(h.id)) {
      _noPan = true;
      return;
    }
    final o = l.obj(h.id)!;
    _release?.cancel();
    _dragObj = h.id;
    _hold = (o.x, o.y);
  }

  void _update(ScaleUpdateDetails d) {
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
    final o = _selObj;
    final spk = sel != null && sel.spk
        ? l.speakers.indexWhere((s) => s.name == sel.id)
        : -1;
    final Widget? inspector = o != null
        ? ObjInspector(l, o, key: ValueKey('obj:${o.id}'), onClose: _close)
        : spk >= 0
            ? SpkInspector(l, spk,
                key: ValueKey('spk:${sel!.id}'), onClose: _close)
            : null;

    final map = LayoutBuilder(builder: (context, box) {
      _size = box.biggest;
      return Listener(
        onPointerSignal: _wheel,
        onPointerDown: (e) => _down = e.localPosition,
        child: GestureDetector(
          key: const Key('stageMap'),
          behavior: HitTestBehavior.opaque,
          onTapUp: (d) => setState(() => _sel = _hit(d.localPosition)),
          onScaleStart: _start,
          onScaleUpdate: _update,
          onScaleEnd: _end,
          child: CustomPaint(
            size: Size.infinite,
            painter: _MapPainter(l, view, sel, _dragObj, _hold),
          ),
        ),
      );
    });

    final stage = Stack(children: [
      Positioned.fill(child: ClipRect(child: map)),
      Positioned(
        left: 8,
        top: 8,
        child: Row(children: [
          _AddButton(l, enabled: !_locked, onAdd: _addObj),
          const SizedBox(width: 6),
          _MapButton(
              key: const Key('fit'),
              tip: 'Ganzes Gelände zeigen',
              icon: Icons.fit_screen,
              onTap: () => setState(() => view.fit(l.zones))),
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
                const Padding(
                    padding: EdgeInsets.all(20),
                    child: Text(
                        'Objekt ziehen = Position. Objekt oder Lautsprecher antippen = einstellen. '
                        'Mausrad oder zwei Finger = Zoom.',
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
  if (ok == true) l.send('/obj/${o.id}/remove', [2]);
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
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(8)),
        clipBehavior: Clip.antiAlias,
        child: IconButton(
            tooltip: tip, icon: Icon(icon, size: 20), onPressed: onTap),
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
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(8)),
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
            padding: EdgeInsets.symmetric(horizontal: 10, vertical: 10),
            child: Row(mainAxisSize: MainAxisSize.min, children: [
              Icon(Icons.add, size: 18),
              SizedBox(width: 4),
              Text('Objekt'),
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
  _MapPainter(this.l, this.v, this.sel, this.dragObj, this.hold);

  static const _zoneStyle = {
    'area': (Color(0xFF141D17), Color(0xFF2D4A33)),
    'stage': (Color(0xFF2A2418), Color(0xFF6B5830)),
    'audience': (Color(0x00000000), Color(0xFF3B6A47)),
  };

  void _text(Canvas c, String s, Offset at, Color col,
      {double size = 11, bool right = false, bool outline = false}) {
    final tp = TextPainter(
      text: TextSpan(
          text: s,
          style: TextStyle(color: col, fontSize: size, shadows: [
            if (outline) const Shadow(color: Color(0xFF0C0E11), blurRadius: 3),
            if (outline) const Shadow(color: Color(0xFF0C0E11), blurRadius: 3),
          ])),
      textDirection: TextDirection.ltr,
    )..layout();
    tp.paint(c, right ? at - Offset(tp.width, 0) : at);
  }

  @override
  void paint(Canvas c, Size s) {
    if (s.width < 10) return;
    final k = v.scale(s);
    c.drawRect(Offset.zero & s, Paint()..color = const Color(0xFF0C0E11));

    // Raster
    final step = const <double>[1, 2, 5, 10, 25, 50, 100, 250, 500, 1000]
        .firstWhere((st) => st * k > 46, orElse: () => 1000);
    final (x0, y0) = v.toM(Offset.zero, s);
    final (x1, y1) = v.toM(Offset(s.width, s.height), s);
    final grid = Paint()..strokeWidth = 1;
    for (var x = (x0 / step).ceil() * step; x < x1; x += step) {
      final px = v.toPx(x, 0, s).dx;
      grid.color = x == 0 ? const Color(0xFF232830) : const Color(0xFF171A1F);
      c.drawLine(Offset(px, 0), Offset(px, s.height), grid);
    }
    for (var y = (y0 / step).ceil() * step; y < y1; y += step) {
      final py = v.toPx(0, y, s).dy;
      grid.color = y == 0 ? const Color(0xFF232830) : const Color(0xFF171A1F);
      c.drawLine(Offset(0, py), Offset(s.width, py), grid);
    }
    _text(c, 'Raster ${step.round()} m', Offset(s.width - 10, 6),
        const Color(0xFF4B525E),
        size: 10.5, right: true);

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
      _text(c, z.name.isEmpty ? z.kind : z.name, r.topLeft + const Offset(5, 3),
          st.$2);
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
      if (t > 0) {
        c.drawCircle(
            p,
            5 + t * 10,
            Paint()
              ..color =
                  (db > -3 ? const Color(0xFFE2574C) : const Color(0xFFE0A63A))
                      .withValues(alpha: t * 0.5));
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
                        : const Color(0xFF9AA3B0));
      if (on) {
        c.drawRRect(
            box,
            Paint()
              ..style = PaintingStyle.stroke
              ..strokeWidth = 2
              ..color = _selColor);
      }
      _text(c, sp.name + (mute ? ' (stumm)' : ''), p + const Offset(9, -18),
          on ? _selColor : const Color(0xFF6D7480),
          size: 10);
    }

    // Abhörplatz der Kopfhörer-Vorschau
    final m = l.monitor;
    if (m != null) {
      _text(c, '🎧', v.toPx(m.$1, m.$2, s) - const Offset(10, 12),
          const Color(0xFFFFFFFF),
          size: 18);
    }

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
        c.drawCircle(p, 3, Paint()..color = const Color(0xFF0C0E11));
      }
      final flip = p.dx > s.width - 150;
      final dist = math
          .sqrt(
              math.pow(ox - l.listener.$1, 2) + math.pow(oy - l.listener.$2, 2))
          .round();
      _text(
          c,
          off ? '${o.id} ($dist m)' : o.id,
          p + Offset(flip ? -13 : 13, -7),
          on
              ? const Color(0xFFFFFFFF)
              : const Color(0xFFC4CAD4).withValues(alpha: o.mute ? 0.5 : 1),
          right: flip,
          outline: true);
    }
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
        padding: const EdgeInsets.fromLTRB(14, 8, 8, 16),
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
                    Text(o.id,
                        key: const Key('objName'),
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(
                            fontSize: 17, fontWeight: FontWeight.w600)),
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
                backgroundColor: o.mute ? ScColors.warn : ScColors.surface2,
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
                  onPressed: locked ? null : () => removeObj(context, l, o)),
            IconButton(
                tooltip: 'Auswahl aufheben',
                icon: const Icon(Icons.close, size: 20),
                onPressed: onClose),
          ]),
          const StageHead('Position'),
          if (driven)
            const StageNote(
                'Wird vom Steuergraphen bewegt. Die Bewegung ändert man vorerst im Browser-Pult.')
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
          const StageHead('Pegel & Klang'),
          for (final p in objParams)
            if (!_hidden(o, p.key))
              ParamSlider(
                key: Key('p:${p.key}'),
                name: p.name,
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
        ]);
  }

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
              backgroundColor: on ? ScColors.warn : ScColors.surface2,
              foregroundColor: on ? Colors.black : ScColors.textPrimary,
            ),
            onPressed: locked
                ? null
                : () => l.send('/spk/${sp.name}/$cmd', [on ? 0 : 1]),
            child: Text(text),
          ),
        );
    return ListView(
        padding: const EdgeInsets.fromLTRB(14, 8, 8, 16),
        children: [
          Row(children: [
            Expanded(
              child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text('Lautsprecher ${sp.name}',
                        key: const Key('spkName'),
                        style: const TextStyle(
                            fontSize: 17, fontWeight: FontWeight.w600)),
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
      child: Row(children: [
        SizedBox(width: 62, child: Text(widget.name)),
        Expanded(
          child: Slider(
            value: _toPos(v),
            activeColor: ScColors.warn,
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
        SizedBox(
            width: 68,
            child: Text(widget.fmt(v),
                textAlign: TextAlign.right,
                style: const TextStyle(
                    color: ScColors.textSecondary,
                    fontSize: 12,
                    fontFeatures: [FontFeature.tabularFigures()]))),
      ]),
    );
  }
}
