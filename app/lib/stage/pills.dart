// Gemeinsame Bausteine der Oberfläche: Umschaltleiste, Karte, runder Knopf, senkrechter Fader.
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../showcontrol/ui/design_system/sc_colors.dart';
import '../showcontrol/ui/design_system/sc_typography.dart';

/// Ein Feld einer [Segments]-Leiste
class Seg<T> {
  final T value;
  final String label, tip;
  final Key? key;
  const Seg(this.value, this.label, {this.key, this.tip = ''});
}

/// Umschaltleiste: eine Pille mit mehreren Feldern, das gewählte ist heller.
/// [expand]: Felder teilen sich die Breite; sonst sind sie so breit wie ihr Text und rollen bei Bedarf.
class Segments<T> extends StatelessWidget {
  final List<Seg<T>> items;
  final T value;
  final ValueChanged<T> onChanged;
  final double height;
  final bool expand;
  final Color color;
  const Segments(
      {super.key,
      required this.items,
      required this.value,
      required this.onChanged,
      this.height = 34,
      this.expand = false,
      this.color = ScColors.surface});

  Widget _seg(Seg<T> s) {
    final on = s.value == value;
    final w = Semantics(
      selected: on,
      button: true,
      child: Material(
        color: on ? ScColors.segment : Colors.transparent,
        shape: const StadiumBorder(),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          key: s.key,
          canRequestFocus: false,
          onTap: () => onChanged(s.value),
          child: Container(
            height: height - 4,
            alignment: Alignment.center,
            padding: EdgeInsets.symmetric(horizontal: expand ? 4 : 14),
            child: Text(s.label,
                maxLines: 1,
                softWrap: false,
                overflow: TextOverflow.fade,
                style: TextStyle(
                    fontSize: height > 40 ? 15 : 13.5,
                    fontWeight: on ? FontWeight.w500 : FontWeight.w400,
                    color: on ? ScColors.textPrimary : ScColors.textSecondary)),
          ),
        ),
      ),
    );
    return s.tip.isEmpty ? w : Tooltip(message: s.tip, child: w);
  }

  @override
  Widget build(BuildContext context) {
    final row = Row(mainAxisSize: MainAxisSize.min, children: [
      for (final s in items) expand ? Expanded(child: _seg(s)) : _seg(s)
    ]);
    return Container(
      height: height,
      padding: const EdgeInsets.all(2),
      decoration: ShapeDecoration(color: color, shape: const StadiumBorder()),
      clipBehavior: Clip.antiAlias,
      child: expand
          ? row
          : SingleChildScrollView(scrollDirection: Axis.horizontal, child: row),
    );
  }
}

/// Karte mit Überschrift in einer Tafel
class PillCard extends StatelessWidget {
  final List<Widget> children;
  const PillCard({super.key, required this.children});
  @override
  Widget build(BuildContext context) => Padding(
        padding: const EdgeInsets.only(bottom: 8),
        child: Material(
          color: ScColors.card,
          borderRadius: BorderRadius.circular(12),
          clipBehavior: Clip.antiAlias,
          child: Padding(
            padding: const EdgeInsets.fromLTRB(12, 4, 12, 10),
            child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: children),
          ),
        ),
      );
}

/// Weg des Faders 0…1 ↔ dB. Unten grob, oben fein: die oberen 60 % gehören −20 dB bis zum Anschlag.
double faderPos(double db, double max) => db <= -60
    ? 0
    : db < -20
        ? (db + 60) / 40 * 0.4
        : (0.4 + (db + 20) / (max + 20) * 0.6).clamp(0.0, 1.0);
double faderDb(double p, double max) => p <= 0
    ? -60
    : p < 0.4
        ? -60 + p / 0.4 * 40
        : -20 + (p.clamp(0.4, 1.0) - 0.4) / 0.6 * (max + 20);

/// dB mit Komma und richtigem Minus: −3,0 · 0,0 · +2,5
String dbText(double v) => '${v > 0 ? '+' : ''}${v.toStringAsFixed(1)}'
    .replaceFirst('.', ',')
    .replaceFirst('-', '−');

/// Senkrechter Fader. Er springt nie zum Finger: Ziehen bewegt ihn von dort aus, wo er steht – ein
/// versehentliches Antippen ändert nichts. Mit Fokus: Pfeile je 0,5 dB.
class VFader extends StatefulWidget {
  final double value, max;
  final bool dim;
  final String label;
  final VoidCallback? onStart;
  final ValueChanged<double>? onChanged;

  /// beim Loslassen, mit dem letzten Wert
  final ValueChanged<double>? onEnd;

  /// Wert während des Ziehens, für die Zahl daneben; null = losgelassen
  final ValueChanged<double?>? onDrag;
  const VFader(
      {super.key,
      required this.value,
      required this.max,
      this.label = 'Pegel',
      this.dim = false,
      this.onStart,
      this.onChanged,
      this.onEnd,
      this.onDrag});
  @override
  State<VFader> createState() => _VFaderState();
}

class _VFaderState extends State<VFader> {
  static const _knob = 48.0;
  double? _p, _v;

  double get _now => (_v ?? widget.value).clamp(-60.0, widget.max).toDouble();

  void _to(double db) {
    final v = ((db * 2).round() / 2).clamp(-60.0, widget.max).toDouble();
    if (v == _v) return;
    setState(() => _v = v);
    widget.onDrag?.call(v);
    widget.onChanged?.call(v);
  }

  void _end() {
    final v = _v;
    setState(() => _p = _v = null);
    widget.onDrag?.call(null);
    if (v != null) widget.onEnd?.call(v);
  }

  /// ein Schritt mit Pfeiltaste oder Bedienhilfe
  void _step(double by) {
    final from = widget.value;
    widget.onStart?.call();
    _to(from + by);
    _end();
  }

  KeyEventResult _key(FocusNode _, KeyEvent e) {
    if (e is KeyUpEvent || widget.onChanged == null) {
      return KeyEventResult.ignored;
    }
    final by = e.logicalKey == LogicalKeyboardKey.arrowUp
        ? 0.5
        : e.logicalKey == LogicalKeyboardKey.arrowDown
            ? -0.5
            : 0.0;
    if (by == 0) return KeyEventResult.ignored;
    _step(by);
    return KeyEventResult.handled;
  }

  @override
  Widget build(BuildContext context) {
    final on = widget.onChanged != null;
    return Semantics(
      slider: true,
      label: widget.label,
      value: '${dbText(_now)} dB',
      increasedValue: '${dbText(_now + 0.5)} dB',
      decreasedValue: '${dbText(_now - 0.5)} dB',
      onIncrease: on ? () => _step(0.5) : null,
      onDecrease: on ? () => _step(-0.5) : null,
      child: Focus(
        onKeyEvent: _key,
        child: Builder(builder: (context) {
          final focus = Focus.of(context);
          return LayoutBuilder(builder: (_, box) {
            final way = (box.maxHeight - _knob - 8).clamp(1.0, 10000.0);
            return MouseRegion(
              cursor: on ? SystemMouseCursors.resizeUpDown : MouseCursor.defer,
              child: GestureDetector(
                behavior: HitTestBehavior.opaque,
                onVerticalDragStart: !on
                    ? null
                    : (_) {
                        focus.requestFocus();
                        _p = faderPos(widget.value, widget.max);
                        widget.onStart?.call();
                      },
                onVerticalDragUpdate: !on
                    ? null
                    : (d) {
                        _p = ((_p ?? 0) - d.delta.dy / way).clamp(0.0, 1.0);
                        _to(faderDb(_p!, widget.max));
                      },
                onVerticalDragEnd: on ? (_) => _end() : null,
                onVerticalDragCancel: on && _p != null ? _end : null,
                child: CustomPaint(
                  size: Size.infinite,
                  painter: _FaderPainter(
                      faderPos(_now, widget.max),
                      faderPos(0, widget.max),
                      widget.dim || !on,
                      focus.hasPrimaryFocus,
                      _knob),
                ),
              ),
            );
          });
        }),
      ),
    );
  }
}

class _FaderPainter extends CustomPainter {
  final double p, zero, knob;
  final bool dim, focus;
  _FaderPainter(this.p, this.zero, this.dim, this.focus, this.knob);

  @override
  void paint(Canvas c, Size s) {
    final w = s.width.clamp(0.0, 46.0);
    final x = (s.width - w) / 2;
    final r = Radius.circular(w / 2);
    final slot = RRect.fromLTRBR(x, 0, x + w, s.height, r);
    c.drawRRect(slot, Paint()..color = ScColors.surface2);
    final way = s.height - knob - 8;
    double y(double p) => 4 + (1 - p) * way;
    // Strich bei 0 dB
    final z = y(zero) + knob / 2;
    c.drawLine(
        Offset(x + 4, z),
        Offset(x + w - 4, z),
        Paint()
          ..color = ScColors.segment
          ..strokeWidth = 2);
    final k = RRect.fromLTRBR(
        x + 4, y(p), x + w - 4, y(p) + knob, Radius.circular((w - 8) / 2));
    c.drawRRect(
        k, Paint()..color = dim ? ScColors.textDisabled : ScColors.textPrimary);
    c.drawLine(
        Offset(x + 10, y(p) + knob / 2),
        Offset(x + w - 10, y(p) + knob / 2),
        Paint()
          ..color = ScColors.bar
          ..strokeWidth = 2);
    if (focus) {
      c.drawRRect(
          slot.deflate(0.75),
          Paint()
            ..color = ScColors.textDim
            ..style = PaintingStyle.stroke
            ..strokeWidth = 1.5);
    }
  }

  @override
  bool shouldRepaint(_FaderPainter o) =>
      o.p != p || o.zero != zero || o.dim != dim || o.focus != focus;
}

/// dB-Teilung neben einem [VFader]
class FaderScale extends CustomPainter {
  final double max;
  const FaderScale(this.max);
  @override
  void paint(Canvas c, Size s) {
    var last = -100.0;
    for (final db in const [20, 10, 6, 0, -5, -10, -20, -40, -60]) {
      if (db > max) continue;
      final y =
          4 + 24 + (1 - faderPos(db.toDouble(), max)) * (s.height - 48 - 8);
      if (y - last < 13) continue;
      last = y;
      final p = TextPainter(
          text: TextSpan(
              text: '${db > 0 ? '+' : ''}$db'.replaceFirst('-', '−'),
              style: TextStyle(
                  fontFamily: ScText.font,
                  fontSize: 10,
                  color: db == 0 ? ScColors.textPrimary : ScColors.textDim)),
          textDirection: TextDirection.ltr)
        ..layout();
      p.paint(c, Offset(s.width - p.width, y - p.height / 2));
      p.dispose();
    }
  }

  @override
  bool shouldRepaint(FaderScale old) => old.max != max;
}
