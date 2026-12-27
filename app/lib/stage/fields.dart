// Bausteine für Formulare (Einstellungen, Cue-Inspektor): Überschrift, Hinweis, Zeile, Textfeld, Auswahl.
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../showcontrol/ui/design_system/sc_colors.dart';
import '../showcontrol/ui/design_system/sc_typography.dart';

class StageHead extends StatelessWidget {
  final String text;
  final Widget? action;
  const StageHead(this.text, {super.key, this.action});

  /// nur der Text, für Spalten ohne feste Breite
  static Widget plain(String text) => Padding(
      padding: const EdgeInsets.only(top: 12, bottom: 6),
      child: Text(text, style: _style));
  static const _style = TextStyle(
      color: ScColors.textPrimary, fontSize: 13, fontWeight: FontWeight.w600);
  @override
  Widget build(BuildContext context) => Padding(
        padding: const EdgeInsets.only(top: 12, bottom: 4),
        child: Row(children: [
          if (action == null)
            Expanded(child: Text(text, style: _style))
          else ...[
            Text(text, style: _style),
            const Spacer(),
            Flexible(
                flex: 1000,
                child: Align(alignment: Alignment.centerRight, child: action!)),
          ],
        ]),
      );
}

class StageNote extends StatelessWidget {
  final String text;
  final bool err;
  const StageNote(this.text, {super.key, this.err = false});
  @override
  Widget build(BuildContext context) => Padding(
        padding: const EdgeInsets.symmetric(vertical: 6),
        child: Text(text,
            style: TextStyle(
                color: err ? ScColors.error : ScColors.textSecondary,
                fontSize: 12)),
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
          SizedBox(
              width: 120,
              child: Text(label,
                  style: const TextStyle(color: ScColors.textSecondary))),
          Expanded(child: child),
        ]),
      );
}

/// Karte einer Einrichtungsseite: Überschrift, rechts daneben eine Bedienung, darunter der Inhalt
class SetupCard extends StatelessWidget {
  final String? title;
  final Widget? action;
  final List<Widget> children;
  const SetupCard(this.title, this.children, {super.key, this.action});
  @override
  Widget build(BuildContext context) => Padding(
        padding: const EdgeInsets.only(bottom: 10),
        child: Material(
          color: ScColors.surface,
          borderRadius: BorderRadius.circular(14),
          clipBehavior: Clip.antiAlias,
          child: Padding(
            padding: const EdgeInsets.fromLTRB(16, 8, 16, 14),
            child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  if (title != null)
                    SizedBox(
                      height: 40,
                      child: Row(children: [
                        Expanded(
                            child: Text(title!,
                                overflow: TextOverflow.ellipsis,
                                style: const TextStyle(
                                    fontSize: 16,
                                    fontWeight: FontWeight.w600))),
                        if (action != null)
                          Flexible(
                              child: Align(
                                  alignment: Alignment.centerRight,
                                  child: action!)),
                      ]),
                    ),
                  ...children,
                ]),
          ),
        ),
      );
}

/// Einrichtungsseite: im breiten Fenster zwei Spalten, sonst untereinander. [note] steht fest darüber.
class SetupPage extends StatelessWidget {
  final List<Widget> main, side;
  final String? note;

  /// Breite der linken Spalte im Verhältnis zur rechten
  final int flex;
  final bool absorb;
  const SetupPage(
      {super.key,
      required this.main,
      required this.side,
      this.note,
      this.flex = 5,
      this.absorb = false});

  Widget _col(List<Widget> v) => SingleChildScrollView(
      padding: const EdgeInsets.all(10),
      child: AbsorbPointer(
          absorbing: absorb,
          child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch, children: v)));

  @override
  Widget build(BuildContext context) =>
      Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        if (note != null)
          Container(
              margin: const EdgeInsets.fromLTRB(10, 10, 10, 0),
              padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 9),
              decoration: const ShapeDecoration(
                  color: ScColors.warnBg, shape: StadiumBorder()),
              child: Text(note!, style: const TextStyle(color: ScColors.warn))),
        Expanded(
          child: LayoutBuilder(
              builder: (_, box) => box.maxWidth >= 1000
                  ? Align(
                      alignment: Alignment.topCenter,
                      child: ConstrainedBox(
                        constraints: const BoxConstraints(maxWidth: 1500),
                        child: Row(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Expanded(flex: flex, child: _col(main)),
                              Expanded(flex: 4, child: _col(side)),
                            ]),
                      ))
                  : _col([...main, ...side])),
        ),
      ]);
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
        ),
      );
}

/// Auswahlliste im Aussehen der Textfelder
class StageDrop extends StatelessWidget {
  final String value;
  final List<DropdownMenuItem<String>> items;
  final ValueChanged<String?>? onChanged;
  const StageDrop(
      {super.key, required this.value, required this.items, this.onChanged});
  @override
  Widget build(BuildContext context) => Container(
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 7),
        decoration: BoxDecoration(
            color: ScColors.surface2,
            border: Border.all(color: ScColors.divider),
            borderRadius: BorderRadius.circular(10)),
        child: DropdownButtonHideUnderline(
          child: DropdownButton<String>(
              isExpanded: true,
              isDense: true,
              style: const TextStyle(
                  fontFamily: ScText.font,
                  fontSize: 15,
                  color: ScColors.textPrimary),
              value: value,
              items: items,
              onChanged: onChanged),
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
    return StageDrop(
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
  if (KeyField.waiting) return false;
  if (ModalRoute.of(context)?.isCurrent == false) return false;
  final f = FocusManager.instance.primaryFocus?.context;
  if (f == null) return true;
  return f.widget is! EditableText &&
      f.findAncestorWidgetOfExactType<EditableText>() == null;
}

/// Name einer Taste, wie er im Cue steht (A, 7, F5, Num 3); null = nicht als Auslöser geeignet
String? keyName(KeyEvent e) {
  final k = e.logicalKey;
  if (const [
    'Escape', 'Enter', 'Tab', 'Backspace', 'Delete', 'Insert', 'Home', //
    'End', 'Page Up', 'Page Down', 'Caps Lock', 'Context Menu', ' '
  ].contains(k.keyLabel)) {
    return null;
  }
  final n = k.keyLabel.replaceFirst('Numpad ', 'Num ');
  if (n.startsWith('Arrow') || n == 'Num Enter' || n == 'Num Lock') return null;
  if (k.synonyms.isNotEmpty || n.contains('Left') || n.contains('Right')) {
    return null; // Umschalt, Strg, Alt …
  }
  return n.trim().isEmpty || n.length > 12 ? null : n.toUpperCase();
}

/// Feld, das die nächste gedrückte Taste übernimmt
class KeyField extends StatefulWidget {
  final String value;
  final ValueChanged<String> onCommit;
  const KeyField({super.key, required this.value, required this.onCommit});

  /// ein Feld wartet gerade auf eine Taste: Kürzel sind solange aus
  static bool waiting = false;
  @override
  State<KeyField> createState() => _KeyFieldState();
}

class _KeyFieldState extends State<KeyField> {
  bool _on = false;

  void _wait(bool on) {
    KeyField.waiting = on;
    on
        ? FocusManager.instance.addEarlyKeyEventHandler(_key)
        : FocusManager.instance.removeEarlyKeyEventHandler(_key);
    if (mounted) setState(() => _on = on);
  }

  KeyEventResult _key(KeyEvent e) {
    if (e is! KeyDownEvent) return KeyEventResult.handled;
    final n = keyName(e);
    if (n == null && e.logicalKey != LogicalKeyboardKey.escape) {
      return KeyEventResult.handled;
    }
    _wait(false);
    if (n != null && n != widget.value) widget.onCommit(n);
    return KeyEventResult.handled;
  }

  @override
  void dispose() {
    if (_on) {
      KeyField.waiting = false;
      FocusManager.instance.removeEarlyKeyEventHandler(_key);
    }
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => Row(children: [
        Expanded(
          child: OutlinedButton(
              onPressed: () => _wait(!_on),
              child: Text(_on
                  ? 'Taste drücken …'
                  : widget.value.isEmpty
                      ? 'keine'
                      : widget.value)),
        ),
        if (widget.value.isNotEmpty)
          IconButton(
              tooltip: 'Taste entfernen',
              icon: const Icon(Icons.close, size: 18),
              onPressed: () => widget.onCommit('')),
      ]);
}

/// Pegel eintippen; leer = aus, null = abgebrochen
Future<double?> askDb(BuildContext context, double value) async {
  final r = await showDialog<String>(
      context: context,
      builder: (d) {
        final c = TextEditingController(
            text: value <= DbBar.low
                ? ''
                : '$value'.replaceFirst('.0', '').replaceFirst('.', ','));
        return AlertDialog(
          title: const Text('Pegel (dB)'),
          content: TextField(
              key: const Key('dbValue'),
              controller: c,
              autofocus: true,
              keyboardType: const TextInputType.numberWithOptions(
                  decimal: true, signed: true),
              decoration: const InputDecoration(hintText: 'leer = aus'),
              onSubmitted: (v) => Navigator.pop(d, v)),
          actions: [
            TextButton(
                onPressed: () => Navigator.pop(d),
                child: const Text('Abbrechen')),
            FilledButton(
                onPressed: () => Navigator.pop(d, c.text),
                child: const Text('Übernehmen')),
          ],
        );
      });
  if (r == null) return null;
  final x = r.trim().isEmpty
      ? DbBar.low
      : double.tryParse(r.trim().replaceAll(',', '.').replaceAll('−', '-'));
  return x?.clamp(DbBar.low, DbBar.top).toDouble();
}

/// Pegel in dB als Balken: seitlich ziehen, Doppelklick = 0 dB, Tipp = Zahl eingeben. Ganz links = aus.
class DbBar extends StatefulWidget {
  final double value;

  /// Rückstellwert beim Doppelklick
  final double reset;

  /// während des Ziehens (höchstens 15-mal je Sekunde), zum Mithören
  final ValueChanged<double>? onLive;
  final ValueChanged<double> onCommit;
  final String? mixed;
  const DbBar(
      {super.key,
      required this.value,
      required this.onCommit,
      this.onLive,
      this.reset = 0,
      this.mixed});
  static const low = -60.0, top = 12.0;
  @override
  State<DbBar> createState() => _DbBarState();
}

class _DbBarState extends State<DbBar> {
  double? _v;
  DateTime _sent = DateTime(0);

  /// oben feiner als unten: die Hälfte des Wegs gehört −20 … +12 dB
  static double _pos(double db) => db <= DbBar.low
      ? 0
      : db < -20
          ? (db + 60) / 40 * 0.4
          : 0.4 + (db + 20) / 32 * 0.6;
  static double _db(double p) => p <= 0.004
      ? DbBar.low
      : p < 0.4
          ? -60 + p / 0.4 * 40
          : -20 + (p - 0.4) / 0.6 * 32;

  @override
  void didUpdateWidget(DbBar old) {
    super.didUpdateWidget(old);
    if (old.value != widget.value) _v = null;
  }

  double _pos0 = 0;

  void _type() async {
    final x = await askDb(context, widget.value);
    if (x != null) widget.onCommit(x);
  }

  @override
  Widget build(BuildContext context) {
    final v = _v ?? widget.value;
    final off = v <= DbBar.low;
    return LayoutBuilder(
      builder: (_, box) => GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: _type,
        onDoubleTap: () => widget.onCommit(widget.reset),
        onHorizontalDragStart: (_) => _pos0 = _pos(widget.value),
        onHorizontalDragUpdate: (d) {
          _pos0 += (d.primaryDelta ?? 0) / box.maxWidth;
          final n =
              (_db(_pos0.clamp(0.0, 1.0).toDouble()) * 10).roundToDouble() / 10;
          setState(() => _v = n);
          final now = DateTime.now();
          if (widget.onLive != null &&
              now.difference(_sent).inMilliseconds > 66) {
            _sent = now;
            widget.onLive!(n);
          }
        },
        onHorizontalDragEnd: (_) {
          final n = _v;
          if (n != null && n != widget.value) widget.onCommit(n);
        },
        child: Container(
          height: 32,
          clipBehavior: Clip.antiAlias,
          decoration: BoxDecoration(
              color: ScColors.bg, borderRadius: BorderRadius.circular(16)),
          child: Stack(children: [
            FractionallySizedBox(
                widthFactor: _pos(v).clamp(0.0, 1.0).toDouble(),
                heightFactor: 1,
                child: const ColoredBox(color: ScColors.segment)),
            Align(
                // Strich bei 0 dB
                alignment: Alignment(_pos(0) * 2 - 1, 0),
                child: Container(width: 1, color: ScColors.divider)),
            Center(
                child: Text(
                    widget.mixed != null && _v == null
                        ? widget.mixed!
                        : off
                            ? 'aus'
                            : '${v > 0 ? '+' : ''}${v.toStringAsFixed(1)} dB'
                                .replaceFirst('.', ',')
                                .replaceFirst('-', '−'),
                    style: TextStyle(
                        fontFeatures: const [FontFeature.tabularFigures()],
                        color: off ? ScColors.textDim : ScColors.textPrimary))),
          ]),
        ),
      ),
    );
  }
}

/// Farbe als #rrggbb mit Feldern zum Antippen; leer = [none], wenn erlaubt
class ColorField extends StatelessWidget {
  final String value;
  final String? none;
  final ValueChanged<String> onCommit;
  const ColorField(
      {super.key, required this.value, required this.onCommit, this.none});

  static const presets = [
    '#ffffff', '#000000', '#ff3b30', '#ff9500', //
    '#ffe08a', '#34c759', '#0a84ff', '#8e44ad'
  ];

  static Color? _parse(String v) {
    final n = v.length >= 7 ? int.tryParse(v.substring(1, 7), radix: 16) : null;
    return n == null ? null : Color(0xFF000000 | n);
  }

  @override
  Widget build(BuildContext context) => Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          mainAxisSize: MainAxisSize.min,
          children: [
            StageField(
                value: value,
                hint: none ?? '#rrggbb',
                onCommit: (t) {
                  var v = t.trim().toLowerCase();
                  if (v.isEmpty && none != null) return onCommit('');
                  if (!v.startsWith('#')) v = '#$v';
                  if (RegExp(r'^#[0-9a-f]{6}([0-9a-f]{2})?$').hasMatch(v)) {
                    onCommit(v);
                  }
                }),
            const SizedBox(height: 5),
            Wrap(spacing: 5, runSpacing: 5, children: [
              for (final p in [if (none != null) '', ...presets])
                InkWell(
                    onTap: () => onCommit(p),
                    child: Container(
                        width: 22,
                        height: 22,
                        alignment: Alignment.center,
                        decoration: BoxDecoration(
                            color: _parse(p),
                            borderRadius: BorderRadius.circular(5),
                            border: Border.all(
                                width: p == value ? 2 : 1,
                                color: p == value
                                    ? ScColors.textPrimary
                                    : ScColors.divider)),
                        child: p.isEmpty
                            ? const Text('∅',
                                style: TextStyle(
                                    fontSize: 12,
                                    color: ScColors.textSecondary))
                            : null)),
            ]),
          ]);
}
