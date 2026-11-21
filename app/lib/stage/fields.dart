// Bausteine für Formulare (Einstellungen, Cue-Inspektor): Überschrift, Hinweis, Zeile, Textfeld, Auswahl.
import 'package:material_ui/material_ui.dart';

import '../showcontrol/ui/design_system/sc_colors.dart';

class StageHead extends StatelessWidget {
  final String text;
  final Widget? action;
  const StageHead(this.text, {super.key, this.action});
  @override
  Widget build(BuildContext context) => Padding(
        padding: const EdgeInsets.only(top: 12, bottom: 4),
        child: Row(children: [
          Text(text.toUpperCase(),
              style: const TextStyle(
                  color: ScColors.textSecondary,
                  fontSize: 11,
                  letterSpacing: 1.2,
                  fontWeight: FontWeight.w600)),
          const Spacer(),
          if (action != null)
            Flexible(
                flex: 1000,
                child: Align(alignment: Alignment.centerRight, child: action!)),
        ]),
      );
}

class StageNote extends StatelessWidget {
  final String text;
  const StageNote(this.text, {super.key});
  @override
  Widget build(BuildContext context) => Padding(
        padding: const EdgeInsets.symmetric(vertical: 6),
        child: Text(text,
            style:
                const TextStyle(color: ScColors.textSecondary, fontSize: 12)),
      );
}

class StageRow extends StatelessWidget {
  final String label;
  final Widget child;
  const StageRow(this.label, this.child, {super.key});
  @override
  Widget build(BuildContext context) => Padding(
        padding: const EdgeInsets.symmetric(vertical: 3),
        child: Row(children: [
          SizedBox(width: 120, child: Text(label)),
          Expanded(child: child),
        ]),
      );
}

/// Textfeld, das dem Server folgt, solange es nicht bearbeitet wird, und beim Verlassen
/// oder mit Enter übernimmt.
class StageField extends StatefulWidget {
  final String value;
  final String? hint;
  final bool number;
  final int lines;
  final ValueChanged<String> onCommit;
  const StageField(
      {super.key,
      required this.value,
      required this.onCommit,
      this.hint,
      this.number = false,
      this.lines = 1});
  @override
  State<StageField> createState() => _StageFieldState();
}

class _StageFieldState extends State<StageField> {
  late final _c = TextEditingController(text: widget.value);
  final _f = FocusNode();

  @override
  void initState() {
    super.initState();
    _f.addListener(() {
      if (!_f.hasFocus) _commit();
    });
  }

  @override
  void didUpdateWidget(StageField old) {
    super.didUpdateWidget(old);
    if (old.value != widget.value) _sent = null;
    if (!_f.hasFocus && _c.text != widget.value) _c.text = widget.value;
  }

  // Enter und das Verlassen des Felds melden beide: denselben Text nur einmal schicken
  String? _sent;

  void _commit() {
    if (_c.text == widget.value || _c.text == _sent) return;
    _sent = _c.text;
    widget.onCommit(_c.text);
  }

  @override
  void dispose() {
    _c.dispose();
    _f.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => TextField(
        controller: _c,
        focusNode: _f,
        keyboardType: widget.number
            ? const TextInputType.numberWithOptions(decimal: true)
            : TextInputType.text,
        maxLines: widget.lines,
        onSubmitted: (_) => _commit(),
        decoration: InputDecoration(
          isDense: true,
          hintText: widget.hint,
          hintStyle: const TextStyle(color: ScColors.textDim),
          contentPadding:
              const EdgeInsets.symmetric(horizontal: 6, vertical: 7),
          // Unterstrich wie bei der Auswahl, damit das Feld als Eingabe erkennbar ist
          enabledBorder: const UnderlineInputBorder(
              borderSide: BorderSide(color: ScColors.divider)),
          focusedBorder: const UnderlineInputBorder(
              borderSide: BorderSide(color: ScColors.active)),
        ),
      );
}

/// Auswahl aus (Wert, Anzeige)-Paaren; ein Wert, der nicht (mehr) zur Auswahl steht, bleibt sichtbar.
class StageSelect extends StatelessWidget {
  final String value;
  final List<(String, String)> options;
  final ValueChanged<String> onChanged;
  const StageSelect(
      {super.key,
      required this.value,
      required this.options,
      required this.onChanged});
  @override
  Widget build(BuildContext context) {
    final known = options.any((o) => o.$1 == value);
    return DropdownButton<String>(
      isExpanded: true,
      isDense: true,
      value: value,
      items: [
        for (final o in options)
          DropdownMenuItem(
              value: o.$1, child: Text(o.$2, overflow: TextOverflow.ellipsis)),
        if (!known)
          DropdownMenuItem(
              value: value,
              child: Text('$value (nicht da)',
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(color: ScColors.warn))),
      ],
      onChanged: (v) {
        if (v != null && v != value) onChanged(v);
      },
    );
  }
}

/// Dürfen Tastenkürzel gerade wirken? Nicht, während jemand in ein Feld tippt, und nicht,
/// wenn über der Ansicht ein Dialog oder eine andere Seite liegt.
bool keysFree(BuildContext context) {
  if (ModalRoute.of(context)?.isCurrent == false) return false;
  final f = FocusManager.instance.primaryFocus?.context;
  if (f == null) return true;
  return f.widget is! EditableText &&
      f.findAncestorWidgetOfExactType<EditableText>() == null;
}
