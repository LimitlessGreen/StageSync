// Felder im Graph-Editor nach Blender-Art: Zahlenfeld zum Ziehen (Tippen = eintippen), Auswahl, Schalter.
// Dieselben Bausteine stehen im Knoten und im Inspektor.
import 'dart:math' as math;

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../showcontrol/ui/design_system/sc_colors.dart';
import 'catalog.dart';

const _fieldBg = Color(0xFF2B2B2B);
const _fieldFill = Color(0xFF4772B3);
const fieldText =
    TextStyle(fontSize: 12, color: ScColors.textPrimary, height: 1.1);
const fieldDim =
    TextStyle(fontSize: 12, color: ScColors.textSecondary, height: 1.1);

/// Zahlenfeld: waagerecht ziehen ändert den Wert (Umschalt = fein), antippen öffnet die Eingabe.
/// Mit Bereich zeigt ein Balken die Stellung, ohne Bereich zählt das Ziehen in Schritten.
class DragField extends StatefulWidget {
  final SockDef spec;
  final double value;
  final ValueChanged<double>? onChanged;

  /// vor der ersten Änderung (Rückgängig-Stand) und nach der letzten (sofort senden)
  final VoidCallback? onStart, onEnd;
  const DragField(
      {super.key,
      required this.spec,
      required this.value,
      required this.onChanged,
      this.onStart,
      this.onEnd});
  @override
  State<DragField> createState() => _DragFieldState();
}

class _DragFieldState extends State<DragField> {
  double? _drag; // Wert während des Ziehens (der Server zieht verzögert nach)
  double _t0 = 0, _v0 = 0, _dx = 0;
  bool _edit = false;
  final _c = TextEditingController();
  final _f = FocusNode();

  SockDef get s => widget.spec;

  /// Ziehen im Verhältnis zum Bereich – nur wenn der Bereich nicht zu grob für die Feldbreite
  /// ist (sonst zählt das Ziehen in Schritten; der Balken zeigt trotzdem die Stellung)
  bool get _prop =>
      s.ranged &&
      (s.log || (s.max! - s.min!) / (s.step > 0 ? s.step : 0.1) <= 300);

  @override
  void initState() {
    super.initState();
    _f.addListener(() {
      if (!_f.hasFocus && _edit) _commit();
    });
  }

  @override
  void dispose() {
    _c.dispose();
    _f.dispose();
    super.dispose();
  }

  double _toPos(double v) {
    final x = v.clamp(s.min!, s.max!);
    return s.log
        ? math.log(x / s.min!) / math.log(s.max! / s.min!)
        : (x - s.min!) / (s.max! - s.min!);
  }

  double _fromPos(double t) {
    t = t.clamp(0.0, 1.0);
    if (s.log) return s.min! * math.pow(s.max! / s.min!, t);
    return _snap(s.min! + t * (s.max! - s.min!));
  }

  double _snap(double v) {
    final st = s.step > 0 ? s.step : 0.1;
    final fine = HardwareKeyboard.instance.isShiftPressed ? st / 10 : st;
    v = (v / fine).round() * fine;
    if (s.min != null && v < s.min!) v = s.min!;
    if (s.max != null && v > s.max!) v = s.max!;
    return double.parse(v.toStringAsFixed(6));
  }

  void _start(DragStartDetails d) {
    widget.onStart?.call();
    _v0 = widget.value;
    _t0 = _prop ? _toPos(widget.value) : 0;
    _dx = 0;
    setState(() => _drag = widget.value);
  }

  void _update(DragUpdateDetails d) {
    final w = context.size?.width ?? 150;
    final slow = HardwareKeyboard.instance.isShiftPressed ? 0.1 : 1.0;
    _dx += d.delta.dx * slow;
    final v = _prop
        ? _fromPos(_t0 + _dx / w)
        : _snap(
            _v0 + (_dx / 4).truncateToDouble() * (s.step > 0 ? s.step : 0.1));
    if (v == _drag) return;
    setState(() => _drag = v);
    widget.onChanged!(v);
  }

  void _end([Object? _]) {
    setState(() => _drag = null);
    widget.onEnd?.call();
  }

  void _open() {
    _c.text = trimNum(widget.value);
    _c.selection = TextSelection(baseOffset: 0, extentOffset: _c.text.length);
    setState(() => _edit = true);
    _f.requestFocus();
  }

  void _commit() {
    final v = double.tryParse(_c.text.trim().replaceAll(',', '.'));
    setState(() => _edit = false);
    if (v == null || v == widget.value) return;
    widget.onStart?.call();
    var x = v;
    if (s.min != null && x < s.min!) x = s.min!;
    if (s.max != null && x > s.max!) x = s.max!;
    widget.onChanged!(x);
    widget.onEnd?.call();
  }

  @override
  Widget build(BuildContext context) {
    final v = _drag ?? widget.value;
    final on = widget.onChanged != null;
    if (_edit) {
      return Container(
        height: 20,
        decoration: BoxDecoration(
            color: const Color(0xFF181818),
            borderRadius: BorderRadius.circular(4),
            border: Border.all(color: _fieldFill)),
        padding: const EdgeInsets.symmetric(horizontal: 6),
        alignment: Alignment.centerLeft,
        child: Focus(
          onKeyEvent: (_, e) {
            if (e is KeyDownEvent &&
                e.logicalKey == LogicalKeyboardKey.escape) {
              setState(() => _edit = false);
              return KeyEventResult.handled;
            }
            return KeyEventResult.ignored;
          },
          child: TextField(
            controller: _c,
            focusNode: _f,
            style: fieldText,
            keyboardType: const TextInputType.numberWithOptions(
                decimal: true, signed: true),
            decoration: const InputDecoration.collapsed(hintText: ''),
            onSubmitted: (_) => _commit(),
          ),
        ),
      );
    }
    return Tooltip(
      message: s.tip,
      waitDuration: const Duration(milliseconds: 700),
      child: MouseRegion(
        cursor: on ? SystemMouseCursors.resizeLeftRight : MouseCursor.defer,
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: on ? _open : null,
          onHorizontalDragStart: on ? _start : null,
          onHorizontalDragUpdate: on ? _update : null,
          onHorizontalDragEnd: on ? _end : null,
          onHorizontalDragCancel: on ? _end : null,
          child: ClipRRect(
            borderRadius: BorderRadius.circular(4),
            child: Container(
              height: 20,
              color: _fieldBg,
              child: Stack(children: [
                if (s.ranged)
                  FractionallySizedBox(
                      widthFactor: _toPos(v),
                      heightFactor: 1,
                      child: Container(color: on ? _fieldFill : ScColors.past)),
                Positioned.fill(
                    child: Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 6),
                  child: Row(children: [
                    Expanded(
                        child: Text(s.name,
                            style: fieldText,
                            overflow: TextOverflow.ellipsis,
                            maxLines: 1)),
                    Text(s.show(v),
                        style: fieldText.copyWith(fontFeatures: const [
                          FontFeature.tabularFigures()
                        ])),
                  ]),
                )),
              ]),
            ),
          ),
        ),
      ),
    );
  }
}

/// Auswahl als schmale Zeile; öffnet ein Menü an Ort und Stelle.
class MiniSelect extends StatelessWidget {
  final String label, value;
  final List<(String, String)> options;
  final ValueChanged<String>? onChanged;
  const MiniSelect(
      {super.key,
      required this.label,
      required this.value,
      required this.options,
      required this.onChanged});

  @override
  Widget build(BuildContext context) {
    final cur = options.where((o) => o.$1 == value).firstOrNull;
    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: onChanged == null
          ? null
          : () async {
              final box = context.findRenderObject() as RenderBox;
              final at = box.localToGlobal(Offset(0, box.size.height));
              final v = await showMenu<String>(
                  context: context,
                  position:
                      RelativeRect.fromLTRB(at.dx, at.dy, at.dx + 1, at.dy + 1),
                  items: [
                    for (final o in options)
                      PopupMenuItem(
                          key: Key('opt:${o.$1}'),
                          value: o.$1,
                          height: 34,
                          child:
                              Text(o.$2, style: const TextStyle(fontSize: 13)))
                  ]);
              if (v != null && v != value) onChanged!(v);
            },
      child: Container(
        height: 20,
        decoration: BoxDecoration(
            color: _fieldBg, borderRadius: BorderRadius.circular(4)),
        padding: const EdgeInsets.only(left: 6, right: 2),
        child: Row(children: [
          Expanded(
              child: Text(
                  cur?.$2 ?? (value.isEmpty ? '$label …' : '$value (nicht da)'),
                  style: fieldText,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis)),
          const Icon(Icons.expand_more,
              size: 14, color: ScColors.textSecondary),
        ]),
      ),
    );
  }
}

/// Schalter mit Beschriftung
class MiniCheck extends StatelessWidget {
  final String label;
  final bool value;
  final ValueChanged<bool>? onChanged;
  const MiniCheck(
      {super.key,
      required this.label,
      required this.value,
      required this.onChanged});
  @override
  Widget build(BuildContext context) => GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: onChanged == null ? null : () => onChanged!(!value),
        child: SizedBox(
          height: 20,
          child: Row(children: [
            Container(
              width: 14,
              height: 14,
              decoration: BoxDecoration(
                  color: value ? _fieldFill : _fieldBg,
                  borderRadius: BorderRadius.circular(3)),
              child: value
                  ? const Icon(Icons.check, size: 12, color: Colors.white)
                  : null,
            ),
            const SizedBox(width: 6),
            Expanded(
                child: Text(label,
                    style: fieldText,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis)),
          ]),
        ),
      );
}
