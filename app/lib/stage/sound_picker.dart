// Klang wählen: suchen, nach Art filtern, eigene Datei hinzufügen.
import 'package:file_selector/file_selector.dart';
import 'package:material_ui/material_ui.dart';

import '../showcontrol/ui/design_system/sc_colors.dart';
import 'stage_link.dart';

/// Art eines Klangs in der Bibliothek: Name und was sie beim Abspielen bedeutet
const soundModes = {
  'oneshot': ('Einzelton', 'einmal von vorn bis hinten'),
  'loop': ('Schleife', 'läuft endlos, bis man sie anhält'),
  'textur': ('Textur', 'endloses Gewebe aus kurzen Stücken'),
  'scatter': ('Gestreut', 'einzelne Rufe in zufälligen Abständen'),
  'synth': ('Synthese', 'vom Server erzeugt'),
};

/// Öffnet die Auswahl; Rückgabe: Kennung des Klangs oder null
Future<String?> pickSound(BuildContext context, StageLink l, String current) =>
    showDialog<String>(
        context: context, builder: (_) => SoundPicker(l, current));

class SoundPicker extends StatefulWidget {
  final StageLink l;
  final String current;
  const SoundPicker(this.l, this.current, {super.key});
  @override
  State<SoundPicker> createState() => _SoundPickerState();
}

class _SoundPickerState extends State<SoundPicker> {
  String _q = '', _mode = '';
  bool _busy = false;
  String? _error;

  Future<void> _upload() async {
    final XFile? f;
    try {
      f = await openFile(acceptedTypeGroups: const [
        XTypeGroup(
            label: 'Tondateien',
            extensions: ['wav', 'flac', 'ogg', 'mp3', 'aif', 'aiff', 'm4a'],
            mimeTypes: ['audio/*'],
            uniformTypeIdentifiers: ['public.audio'])
      ]);
    } catch (e) {
      setState(() => _error = 'Dateiauswahl geht auf diesem Gerät nicht.');
      return;
    }
    if (f == null || !mounted) return;
    final r = await showDialog<(String, String)>(
        context: context, builder: (_) => _NewSound(f!.name));
    if (r == null || !mounted) return;
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      final src =
          await widget.l.uploadSound(f.name, await f.readAsBytes(), r.$1, r.$2);
      if (mounted) Navigator.pop(context, src);
    } catch (e) {
      if (mounted) {
        setState(() {
          _busy = false;
          _error = '$e';
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final l = widget.l;
    final q = _q.toLowerCase();
    final list = [
      for (final s in l.sources)
        if ((_mode.isEmpty || s.$3 == _mode) &&
            (q.isEmpty ||
                s.$2.toLowerCase().contains(q) ||
                s.$1.toLowerCase().contains(q)))
          s
    ];
    return Dialog(
      insetPadding: const EdgeInsets.all(16),
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 560, maxHeight: 680),
        child:
            Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 16, 16, 8),
            child: Row(children: [
              Expanded(
                child: TextField(
                    key: const Key('soundQuery'),
                    autofocus: true,
                    decoration: const InputDecoration(
                        hintText: 'Klang suchen',
                        prefixIcon: Icon(Icons.search, size: 20)),
                    onChanged: (v) => setState(() => _q = v),
                    onSubmitted: (_) {
                      if (list.length == 1) Navigator.pop(context, list[0].$1);
                    }),
              ),
              const SizedBox(width: 8),
              OutlinedButton.icon(
                  key: const Key('soundAdd'),
                  onPressed: _busy ? null : _upload,
                  icon: _busy
                      ? const SizedBox(
                          width: 16,
                          height: 16,
                          child: CircularProgressIndicator(strokeWidth: 2))
                      : const Icon(Icons.upload_file, size: 18),
                  label: Text(_busy ? 'Lädt …' : 'Datei …')),
            ]),
          ),
          if (_error != null)
            Padding(
                padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
                child: Text(_error!,
                    style: const TextStyle(color: ScColors.error))),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 16),
            child: Wrap(spacing: 6, runSpacing: 6, children: [
              for (final (k, n) in [
                ('', 'Alle'),
                for (final m in soundModes.entries)
                  if (l.sources.any((s) => s.$3 == m.key)) (m.key, m.value.$1)
              ])
                ChoiceChip(
                    label: Text(n),
                    visualDensity: VisualDensity.compact,
                    selected: _mode == k,
                    onSelected: (_) => setState(() => _mode = k)),
            ]),
          ),
          const SizedBox(height: 8),
          const Divider(),
          Expanded(
            child: list.isEmpty
                ? const Center(
                    child: Text('Kein Klang gefunden.',
                        style: TextStyle(color: ScColors.textSecondary)))
                : ListView.builder(
                    itemCount: list.length,
                    itemBuilder: (_, i) {
                      final s = list[i];
                      return ListTile(
                        key: Key('pick:${s.$1}'),
                        dense: true,
                        selected: s.$1 == widget.current,
                        selectedTileColor: ScColors.selected,
                        selectedColor: ScColors.textPrimary,
                        title: Text(s.$2),
                        trailing: Text(soundModes[s.$3]?.$1 ?? s.$3,
                            style: const TextStyle(
                                color: ScColors.textDim, fontSize: 12)),
                        onTap: () => Navigator.pop(context, s.$1),
                      );
                    }),
          ),
          Align(
            alignment: Alignment.centerRight,
            child: Padding(
              padding: const EdgeInsets.all(8),
              child: TextButton(
                  onPressed: () => Navigator.pop(context),
                  child: const Text('Abbrechen')),
            ),
          ),
        ]),
      ),
    );
  }
}

/// Name und Art der neuen Tondatei
class _NewSound extends StatefulWidget {
  final String file;
  const _NewSound(this.file);
  @override
  State<_NewSound> createState() => _NewSoundState();
}

class _NewSoundState extends State<_NewSound> {
  late final _name = TextEditingController(
      text: widget.file.replaceFirst(RegExp(r'\.[^.]+$'), ''));
  String _mode = 'oneshot';

  @override
  void dispose() {
    _name.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
        title: const Text('Klang hinzufügen'),
        content: SizedBox(
          width: 360,
          child: Column(mainAxisSize: MainAxisSize.min, children: [
            TextField(
                controller: _name,
                autofocus: true,
                decoration: const InputDecoration(labelText: 'Name')),
            const SizedBox(height: 8),
            RadioGroup<String>(
              groupValue: _mode,
              onChanged: (v) => setState(() => _mode = v!),
              child: Column(children: [
                for (final m in soundModes.entries)
                  if (m.key != 'synth')
                    RadioListTile(
                        dense: true,
                        contentPadding: EdgeInsets.zero,
                        value: m.key,
                        title: Text(m.value.$1),
                        subtitle: Text(m.value.$2)),
              ]),
            ),
          ]),
        ),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(context),
              child: const Text('Abbrechen')),
          FilledButton(
              onPressed: () {
                final n = _name.text.trim();
                if (n.isNotEmpty) Navigator.pop(context, (n, _mode));
              },
              child: const Text('Hinzufügen')),
        ],
      );
}
