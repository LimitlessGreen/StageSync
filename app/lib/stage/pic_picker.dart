// Film oder Standbild für einen Bild-Cue wählen, mit kleinen Bildern; neue Datei gleich hochladen.
import 'package:material_ui/material_ui.dart';

import '../showcontrol/ui/design_system/sc_colors.dart';
import 'cue_text.dart';
import 'media.dart';
import 'media_screen.dart';
import 'pic_editor.dart';
import 'stage_link.dart';
import 'video.dart';

/// Rückgabe: `file:…` oder null
Future<String?> pickPicture(BuildContext context, StageLink l,
        [String current = '']) =>
    showDialog<String>(
        context: context,
        builder: (_) => ListenableBuilder(
            listenable: l, builder: (_, __) => _PicPicker(l, current)));

class _PicPicker extends StatefulWidget {
  final StageLink l;
  final String current;
  const _PicPicker(this.l, this.current);
  @override
  State<_PicPicker> createState() => _PicPickerState();
}

class _PicPickerState extends State<_PicPicker> {
  String _q = '';
  String? _error;
  bool _busy = false;

  Future<void> _add() async {
    try {
      final f = await pickMedia();
      if (f == null || !mounted) return;
      setState(() => _busy = true);
      final (ok, bad) = await widget.l.uploadAll(f);
      if (!mounted) return;
      if (ok.length == 1 && hasPicture(ok.first)) {
        return Navigator.pop(context, ok.first);
      }
      setState(() => _error = bad);
    } catch (_) {
      _error = 'Dateiauswahl geht auf diesem Gerät nicht.';
    }
    if (mounted) setState(() => _busy = false);
  }

  @override
  Widget build(BuildContext context) {
    final l = widget.l;
    final list = [
      for (final m in l.media.values)
        if (hasPicture(m.name) &&
            m.name.toLowerCase().contains(_q.toLowerCase()))
          m
    ];
    return Dialog(
      insetPadding: const EdgeInsets.all(16),
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 680, maxHeight: 680),
        child:
            Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 16, 16, 8),
            child: Row(children: [
              Expanded(
                child: TextField(
                    key: const Key('picQuery'),
                    decoration: const InputDecoration(
                        hintText: 'Film oder Bild suchen',
                        prefixIcon: Icon(Icons.search, size: 20)),
                    onChanged: (v) => setState(() => _q = v)),
              ),
              const SizedBox(width: 8),
              OutlinedButton.icon(
                  key: const Key('picAdd'),
                  onPressed: _busy ? null : _add,
                  icon: const Icon(Icons.upload_file, size: 18),
                  label: Text(_busy ? 'Lädt …' : 'Datei …')),
            ]),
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
                ? const Center(
                    child: Text('Noch kein Film und kein Bild.',
                        style: TextStyle(color: ScColors.textSecondary)))
                : GridView.builder(
                    padding: const EdgeInsets.all(12),
                    gridDelegate:
                        const SliverGridDelegateWithMaxCrossAxisExtent(
                            maxCrossAxisExtent: 170,
                            mainAxisExtent: 132,
                            crossAxisSpacing: 8,
                            mainAxisSpacing: 8),
                    itemCount: list.length,
                    itemBuilder: (_, i) {
                      final m = list[i];
                      return InkWell(
                        key: Key('pic:${m.name}'),
                        onTap: () => Navigator.pop(context, m.src),
                        child: Container(
                          color: m.src == widget.current
                              ? ScColors.selected
                              : null,
                          padding: const EdgeInsets.all(4),
                          child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Expanded(
                                    child: Container(
                                        width: double.infinity,
                                        color: Colors.black,
                                        child: MediaThumb(l, m,
                                            fit: BoxFit.contain))),
                                const SizedBox(height: 4),
                                Text(m.name,
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis),
                                Text(
                                    m.failed
                                        ? 'nicht lesbar'
                                        : m.pic == null
                                            ? 'wird vorbereitet …'
                                            : '${picSizeText(m.pic!)}${isMovie(m) ? ' · ${fmtLen(m.sec)}' : ''}',
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: TextStyle(
                                        fontSize: 11,
                                        color: m.failed
                                            ? ScColors.error
                                            : ScColors.textDim)),
                              ]),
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
                  child: const Text('Abbrechen')),
            ),
          ),
        ]),
      ),
    );
  }
}
