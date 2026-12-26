// Prüfung der Cue-Liste vor der Vorstellung und Protokoll des Servers – beides über die Glocke in der Kopfzeile.
import 'package:material_ui/material_ui.dart';

import '../showcontrol/ui/design_system/sc_colors.dart';
import '../showcontrol/ui/design_system/sc_typography.dart';
import 'cue_text.dart';
import 'stage_link.dart';

(IconData, Color) levelMark(String level) => switch (level) {
      'err' => (Icons.error, ScColors.error),
      'warn' => (Icons.warning_amber_rounded, ScColors.warn),
      'cue' => (Icons.play_arrow, ScColors.active),
      _ => (Icons.info_outline, ScColors.textDim)
    };

/// Glocke: rot mit Zahl der Fehler, die einen Cue scheitern lassen; gelb bei ungelesenen Meldungen
class AlertBell extends StatelessWidget {
  final StageLink l;

  /// Cue zum Bearbeiten zeigen
  final ValueChanged<String> onCue;

  /// nur zeigen, wenn es etwas zu melden gibt (Handy)
  final bool quiet;
  const AlertBell(this.l, {super.key, required this.onCue, this.quiet = false});

  static void open(
      BuildContext context, StageLink l, ValueChanged<String> onCue) {
    final errs = l.problems.any((p) => p.isErr);
    showDialog<void>(
        context: context,
        builder: (_) =>
            AlertsDialog(l, onCue: onCue, log: !errs && l.unread > 0));
  }

  @override
  Widget build(BuildContext context) {
    final errs = l.problems.where((p) => p.isErr).length;
    final n = errs > 0 ? errs : l.unread;
    if (quiet && n == 0) return const SizedBox.shrink();
    final col = errs > 0
        ? ScColors.error
        : l.unread > 0
            ? ScColors.warn
            : ScColors.textSecondary;
    return IconButton(
      key: const Key('alerts'),
      tooltip: errs > 0
          ? '$errs ${errs == 1 ? 'Cue wird' : 'Befunde: Cues werden'} so nicht funktionieren'
          : 'Prüfung und Protokoll',
      onPressed: () => open(context, l, onCue),
      icon: Badge(
        isLabelVisible: n > 0,
        backgroundColor: col,
        textColor: Colors.black,
        label: Text('$n'),
        child: Icon(
            n > 0 ? Icons.notifications_active : Icons.notifications_none,
            size: 22,
            color: col),
      ),
    );
  }
}

class AlertsDialog extends StatefulWidget {
  final StageLink l;
  final ValueChanged<String> onCue;

  /// gleich das Protokoll zeigen
  final bool log;
  const AlertsDialog(this.l,
      {super.key, required this.onCue, this.log = false});
  @override
  State<AlertsDialog> createState() => _AlertsDialogState();
}

class _AlertsDialogState extends State<AlertsDialog> {
  late bool _log = widget.log;
  bool _cues = true;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) => widget.l.markRead());
  }

  @override
  Widget build(BuildContext context) {
    final l = widget.l;
    return Dialog(
      insetPadding: const EdgeInsets.all(16),
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 760, maxHeight: 640),
        child: ListenableBuilder(
          listenable: l,
          builder: (context, _) =>
              Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 12, 8, 8),
              child: Row(children: [
                Expanded(
                  child: Wrap(spacing: 8, runSpacing: 4, children: [
                    ChoiceChip(
                        label: const Text('Prüfung'),
                        selected: !_log,
                        onSelected: (_) => setState(() => _log = false)),
                    ChoiceChip(
                        label: const Text('Protokoll'),
                        selected: _log,
                        onSelected: (_) {
                          l.markRead();
                          setState(() => _log = true);
                        }),
                    if (_log)
                      FilterChip(
                          label: const Text('mit Cues'),
                          selected: _cues,
                          onSelected: (v) => setState(() => _cues = v)),
                  ]),
                ),
                IconButton(
                    tooltip: 'Schließen',
                    icon: const Icon(Icons.close, size: 22),
                    onPressed: () => Navigator.pop(context)),
              ]),
            ),
            const Divider(),
            Expanded(child: _log ? _logList(l) : _checkList(l)),
          ]),
        ),
      ),
    );
  }

  Widget _checkList(StageLink l) {
    final list = [
      for (final lv in const ['err', 'warn', 'info'])
        ...l.problems.where((p) => p.level == lv)
    ];
    if (list.isEmpty) {
      return const Center(
        child: Column(mainAxisSize: MainAxisSize.min, children: [
          Icon(Icons.check_circle_outline, size: 40, color: ScColors.active),
          SizedBox(height: 8),
          Text('Alle Cues sind vollständig.'),
          SizedBox(height: 4),
          Text('Ob Lichtpult und Verstärker antworten, zeigt nur eine Probe.',
              style: TextStyle(color: ScColors.textDim, fontSize: 12)),
        ]),
      );
    }
    return ListView(children: [
      for (final p in list)
        ListTile(
          dense: true,
          leading: Icon(levelMark(p.level).$1, color: levelMark(p.level).$2),
          title: Text(p.text),
          subtitle: l.cue(p.id) == null
              ? null
              : Text('Cue ${cueTitle(l.cue(p.id)!)}'),
          trailing: p.id.isEmpty ? null : const Icon(Icons.chevron_right),
          onTap: p.id.isEmpty
              ? null
              : () {
                  Navigator.pop(context);
                  widget.onCue(p.id);
                },
        ),
    ]);
  }

  Widget _logList(StageLink l) {
    final list = [
      for (final e in l.entries.reversed)
        if (_cues || e.level != 'cue') e
    ];
    String two(int x) => x.toString().padLeft(2, '0');
    if (list.isEmpty) return const Center(child: Text('Noch keine Meldungen.'));
    return SelectionArea(
      child: ListView.builder(
        padding: const EdgeInsets.symmetric(vertical: 6),
        itemCount: list.length,
        itemBuilder: (_, i) {
          final e = list[i];
          final (icon, col) = levelMark(e.level);
          return Padding(
            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 3),
            child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text('${two(e.at.hour)}:${two(e.at.minute)}:${two(e.at.second)}',
                  style: ScText.numberSmall.copyWith(height: 1.5)),
              const SizedBox(width: 10),
              Icon(icon, size: 16, color: col),
              const SizedBox(width: 8),
              Expanded(
                  child: Text(e.text,
                      style: TextStyle(
                          color: e.level == 'err' || e.level == 'warn'
                              ? col
                              : ScColors.textPrimary))),
            ]),
          );
        },
      ),
    );
  }
}
