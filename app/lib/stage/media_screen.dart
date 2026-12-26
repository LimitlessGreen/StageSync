// Dateien auf dem Server (Ton, Filme, Bilder): hinzufügen, ersetzen, löschen; wo sie verwendet werden.
import 'package:file_selector/file_selector.dart';
import 'package:material_ui/material_ui.dart';

import '../showcontrol/ui/design_system/sc_colors.dart';
import 'cue_text.dart';
import 'media.dart';
import 'pic_editor.dart';
import 'stage_link.dart';
import 'video.dart';

Future<void> showMedia(BuildContext context, StageLink l) => showDialog<void>(
    context: context,
    builder: (_) =>
        ListenableBuilder(listenable: l, builder: (_, __) => MediaDialog(l)));

class MediaDialog extends StatefulWidget {
  final StageLink l;
  const MediaDialog(this.l, {super.key});
  @override
  State<MediaDialog> createState() => _MediaDialogState();
}

class _MediaDialogState extends State<MediaDialog> {
  StageLink get l => widget.l;
  String _q = '';
  String? _error;
  bool _unused = false;

  int _uses(MediaFile m) => l.cues.where((c) => c['src'] == m.src).length;

  Future<void> _add() async {
    try {
      final f = await pickMedia();
      if (f == null) return;
      final (_, bad) = await l.uploadAll(f);
      if (mounted) setState(() => _error = bad);
    } catch (_) {
      if (mounted) {
        setState(() => _error = 'Dateiauswahl geht auf diesem Gerät nicht.');
      }
    }
  }

  Future<void> _replace(MediaFile m) async {
    try {
      final f = await openFile(acceptedTypeGroups: const [
        XTypeGroup(label: 'Ton, Filme, Bilder', extensions: mediaTypes)
      ]);
      if (f == null) return;
      await l.uploadMedia(f, replace: m.name);
      if (mounted) setState(() => _error = null);
    } catch (e) {
      if (mounted) {
        setState(() => _error =
            e is String ? e : 'Dateiauswahl geht auf diesem Gerät nicht.');
      }
    }
  }

  Future<void> _delete(MediaFile m) async {
    final n = _uses(m);
    final ok = await showDialog<bool>(
      context: context,
      builder: (d) => AlertDialog(
        title: Text('„${m.name}“ löschen?'),
        content: Text(n > 0
            ? '${n == 1 ? 'Ein Cue dieser Show verwendet' : '$n Cues dieser Show verwenden'} die Datei; dort fehlt sie dann.'
            : 'Kein Cue dieser Show verwendet sie. Andere Shows auf diesem Rechner könnten sie brauchen.'),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(d, false),
              child: const Text('Abbrechen')),
          FilledButton(
              onPressed: () => Navigator.pop(d, true),
              child: const Text('Löschen')),
        ],
      ),
    );
    if (ok != true) return;
    final e = await l.deleteMedia(m.name);
    if (mounted) setState(() => _error = e);
  }

  @override
  Widget build(BuildContext context) {
    final can = l.canEdit;
    final list = [
      for (final m in l.media.values)
        if (m.name.toLowerCase().contains(_q.toLowerCase()) &&
            (!_unused || _uses(m) == 0))
          m
    ];
    return Dialog(
      insetPadding: const EdgeInsets.all(16),
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 720, maxHeight: 720),
        child:
            Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 16, 16, 8),
            child: LayoutBuilder(builder: (_, box) {
              final search = TextField(
                  decoration: const InputDecoration(
                      hintText: 'Datei suchen',
                      prefixIcon: Icon(Icons.search, size: 20)),
                  onChanged: (v) => setState(() => _q = v));
              final unused = FilterChip(
                  label: const Text('unbenutzt'),
                  selected: _unused,
                  onSelected: (v) => setState(() => _unused = v));
              final add = FilledButton.icon(
                  key: const Key('mediaAdd'),
                  onPressed: can ? _add : null,
                  icon: const Icon(Icons.upload_file, size: 18),
                  label: const Text('Dateien …'));
              return box.maxWidth >= 480
                  ? Row(children: [
                      Expanded(child: search),
                      const SizedBox(width: 8),
                      unused,
                      const SizedBox(width: 8),
                      add
                    ])
                  : Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                          search,
                          const SizedBox(height: 8),
                          Row(children: [unused, const Spacer(), add]),
                        ]);
            }),
          ),
          UploadBar(l),
          if (_error != null)
            Padding(
                padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
                child: Text(_error!,
                    style: const TextStyle(color: ScColors.error))),
          const Divider(),
          Expanded(
            child: list.isEmpty
                ? Center(
                    child: Text(
                        l.media.isEmpty
                            ? 'Noch keine Dateien.'
                            : 'Keine Datei gefunden.',
                        style: const TextStyle(color: ScColors.textSecondary)))
                : ListView.builder(
                    itemCount: list.length,
                    itemBuilder: (_, i) {
                      final m = list[i];
                      final n = _uses(m);
                      return ListTile(
                        key: Key('media:${m.name}'),
                        dense: true,
                        leading: SizedBox(
                            width: 56,
                            height: 32,
                            child: m.pic == null
                                ? const Icon(Icons.music_note,
                                    size: 18, color: ScColors.textDim)
                                : MediaThumb(l, m, fit: BoxFit.contain)),
                        title: Text(m.name, overflow: TextOverflow.ellipsis),
                        subtitle: Text(
                            m.failed
                                ? 'nicht lesbar: ${m.err}'
                                : m.busy && m.pic == null && m.sec <= 0
                                    ? 'wird vorbereitet …'
                                    : [
                                        if (m.pic != null) picSizeText(m.pic!),
                                        if (!m.still) fmtLen(m.sec),
                                        if (m.sound)
                                          switch (m.ch) {
                                            1 => 'mono',
                                            2 => 'stereo',
                                            _ =>
                                              '${m.ch} Kanäle, auf Stereo gemischt'
                                          },
                                        if (m.lufs != null)
                                          '${numText(m.lufs)} LUFS'
                                              .replaceFirst('-', '−'),
                                        n == 0
                                            ? 'unbenutzt'
                                            : n == 1
                                                ? '1 Cue'
                                                : '$n Cues',
                                      ].join(' · '),
                            style: TextStyle(
                                color: m.failed
                                    ? ScColors.error
                                    : ScColors.textSecondary)),
                        trailing: PopupMenuButton<String>(
                          enabled: can,
                          onSelected: (v) =>
                              v == 'del' ? _delete(m) : _replace(m),
                          itemBuilder: (_) => const [
                            PopupMenuItem(
                                value: 'rep',
                                child: Text('Durch andere Datei ersetzen …')),
                            PopupMenuItem(value: 'del', child: Text('Löschen')),
                          ],
                        ),
                      );
                    }),
          ),
          Align(
            alignment: Alignment.centerRight,
            child: Padding(
              padding: const EdgeInsets.all(8),
              child: TextButton(
                  onPressed: () => Navigator.pop(context),
                  child: const Text('Schließen')),
            ),
          ),
        ]),
      ),
    );
  }
}

/// Fortschritt laufender Übertragungen
class UploadBar extends StatelessWidget {
  final StageLink l;
  const UploadBar(this.l, {super.key});
  @override
  Widget build(BuildContext context) {
    if (l.uploads.isEmpty) return const SizedBox.shrink();
    final e = l.uploads.entries.first;
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 6, 16, 6),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Text('„${e.key}“ wird übertragen',
            style:
                const TextStyle(color: ScColors.textSecondary, fontSize: 12)),
        const SizedBox(height: 4),
        LinearProgressIndicator(value: e.value > 0 ? e.value : null),
      ]),
    );
  }
}
