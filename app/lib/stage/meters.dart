// Ausgangspegel der Lautsprecher (`/meters`: Spitzen, linear) als Balken mit Übersteuerungs-Anzeige.
import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';

import '../showcontrol/ui/design_system/sc_colors.dart';
import '../showcontrol/ui/design_system/sc_typography.dart';
import 'stage_link.dart';

/// Pegel (linear) → 0…1 auf der Skala −60…0 dBFS
double meterPos(double v) =>
    v <= 0.001 ? 0 : (1 + 20 * math.log(v) / math.ln10 / 60).clamp(0.0, 1.0);

class SpeakerMeters extends StatefulWidget {
  final StageLink l;
  const SpeakerMeters(this.l, {super.key});
  @override
  State<SpeakerMeters> createState() => _SpeakerMetersState();
}

class _SpeakerMetersState extends State<SpeakerMeters> {
  List<double> _hold = [];
  List<DateTime> _clip = [];

  @override
  Widget build(BuildContext context) => RepaintBoundary(
      child: ValueListenableBuilder(
          valueListenable: widget.l.meterTick,
          builder: (_, __, ___) => _bars()));

  Widget _bars() {
    final l = widget.l;
    final n = l.speakers.length;
    if (_hold.length != n) {
      _hold = List.filled(n, 0);
      _clip = List.filled(n, DateTime(0));
    }
    final now = DateTime.now();
    final live = l.connected;
    final v = [
      for (var i = 0; i < n; i++)
        live && i < l.meters.length ? l.meters[i] : 0.0
    ];
    for (var i = 0; i < n; i++) {
      // Spitze steht kurz und fällt dann ab
      _hold[i] = math.max(meterPos(v[i]), _hold[i] - 0.012);
      if (v[i] >= 0.98) _clip[i] = now;
    }
    return CustomPaint(
      size: Size.infinite,
      painter: _MeterPainter([
        for (var i = 0; i < n; i++)
          (
            l.speakers[i].name,
            meterPos(v[i]),
            _hold[i],
            now.difference(_clip[i]) < const Duration(seconds: 3),
            i < l.spkMute.length && l.spkMute[i]
          )
      ]),
    );
  }
}

class _MeterPainter extends CustomPainter {
  final List<(String, double, double, bool, bool)> ch;
  _MeterPainter(this.ch);

  @override
  void paint(Canvas c, Size s) {
    if (ch.isEmpty) return;
    void text(String t, Offset at, Color col, {bool center = false}) {
      final p = TextPainter(
          text: TextSpan(
              text: t,
              style:
                  TextStyle(fontFamily: ScText.font, color: col, fontSize: 10)),
          textDirection: TextDirection.ltr)
        ..layout();
      p.paint(c, center ? at - Offset(p.width / 2, 0) : at);
    }

    const left = 26.0, foot = 16.0, top = 8.0;
    final h = s.height - foot - top;
    if (h < 10) return;
    for (final db in const [0, -12, -24, -40]) {
      final y = top + h * -db / 60;
      c.drawLine(Offset(left, y), Offset(s.width, y),
          Paint()..color = ScColors.divider);
      text('$db', Offset(0, y - 6), ScColors.textDim);
    }
    final w = (s.width - left) / ch.length;
    final bar = math.min(w - 4, 18.0);
    for (var i = 0; i < ch.length; i++) {
      final (name, v, hold, clip, mute) = ch[i];
      final x = left + w * i + (w - bar) / 2;
      final r = Rect.fromLTWH(x, top, bar, h);
      c.drawRect(r, Paint()..color = ScColors.bg);
      void part(double from, double to, Color col) {
        final a = math.min(v, to);
        if (a <= from) return;
        c.drawRect(
            Rect.fromLTRB(x, top + h * (1 - a), x + bar, top + h * (1 - from)),
            Paint()..color = mute ? ScColors.past : col);
      }

      part(0, 0.8, ScColors.meterLow); // bis −12 dB
      part(0.8, 0.95, ScColors.meterMid); // bis −3 dB
      part(0.95, 1, ScColors.meterHigh);
      if (hold > 0) {
        c.drawRect(Rect.fromLTWH(x, top + h * (1 - hold), bar, 1.5),
            Paint()..color = ScColors.textPrimary);
      }
      if (clip) {
        c.drawRect(
            Rect.fromLTWH(x, 0, bar, 6), Paint()..color = ScColors.error);
      }
      if (w >= 18 || i.isEven) {
        text(name, Offset(x + bar / 2, s.height - 13),
            mute ? ScColors.textDisabled : ScColors.textSecondary,
            center: true);
      }
    }
  }

  @override
  bool shouldRepaint(_MeterPainter old) => true;
}
