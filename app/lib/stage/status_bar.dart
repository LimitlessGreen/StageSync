// Kopfzeile am Bedienplatz: Show, Show-Modus, Zustand von Verbindung, Backup, MIDI und Rechenlast, Uhr, Meldungen.
import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../showcontrol/ui/design_system/sc_colors.dart';
import 'alerts.dart';
import 'stage_link.dart';
import 'stage_menu.dart';

class LinkDot extends StatelessWidget {
  final StageLink l;
  const LinkDot(this.l, {super.key});
  @override
  Widget build(BuildContext context) => Tooltip(
        message: l.connected
            ? 'Verbunden mit ${l.serverName.isEmpty ? l.host : l.serverName}'
            : 'Keine Verbindung',
        child: Container(
          width: 10,
          height: 10,
          decoration: BoxDecoration(
              shape: BoxShape.circle,
              color: l.connected ? ScColors.active : ScColors.error),
        ),
      );
}

/// Uhrzeit; tickt selbst, damit sie nicht davon abhängt, was sonst neu gezeichnet wird
class WallClock extends StatefulWidget {
  final bool seconds;
  const WallClock({super.key, this.seconds = true});
  @override
  State<WallClock> createState() => _WallClockState();
}

class _WallClockState extends State<WallClock> {
  late final Timer _t;
  int _sec = -1;

  @override
  void initState() {
    super.initState();
    _t = Timer.periodic(const Duration(milliseconds: 250), (_) {
      final n = DateTime.now().second;
      if (n != _sec) setState(() => _sec = n);
    });
  }

  @override
  void dispose() {
    _t.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final t = DateTime.now();
    String two(int x) => x.toString().padLeft(2, '0');
    final s = widget.seconds;
    return Text(
        '${two(t.hour)}:${two(t.minute)}${s ? ':${two(t.second)}' : ''}',
        style: TextStyle(
            fontSize: s ? 20 : 15,
            fontWeight: FontWeight.w600,
            color: s ? ScColors.textPrimary : ScColors.textSecondary,
            fontFeatures: const [FontFeature.tabularFigures()]));
  }
}

/// Show-Modus an/aus. Sperren geht sofort, Entsperren fragt nach – sonst nützt die Sperre nichts.
class LockButton extends StatelessWidget {
  final StageLink l;
  final bool compact;
  const LockButton(this.l, {super.key, this.compact = false});

  Future<void> _toggle(BuildContext context) async {
    if (!l.locked) return l.setLocked(true);
    final ok = await showDialog<bool>(
      context: context,
      builder: (c) => AlertDialog(
        title: const Text('Show-Modus verlassen?'),
        content: const Text(
            'Danach lassen sich Cues, Szenen und Einstellungen wieder ändern – auch aus Versehen.'),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(c, false),
              child: const Text('Abbrechen')),
          FilledButton(
              onPressed: () => Navigator.pop(c, true),
              child: const Text('Bearbeiten')),
        ],
      ),
    );
    if (ok == true) l.setLocked(false);
  }

  @override
  Widget build(BuildContext context) {
    final on = l.connected && !l.standby;
    final tip = l.locked
        ? 'Show-Modus: Bearbeiten gesperrt, Fahren und Regler frei. Tippen zum Entsperren.'
        : 'Bearbeiten ist frei. Vor der Vorstellung sperren.';
    final icon = Icon(l.locked ? Icons.lock : Icons.lock_open,
        size: compact ? 22 : 18,
        color: l.locked ? ScColors.active : ScColors.textSecondary);
    void tap() => _toggle(context);
    if (compact) {
      return IconButton(
          key: const Key('lock'),
          tooltip: tip,
          icon: icon,
          onPressed: on ? tap : null);
    }
    return Tooltip(
      message: tip,
      child: OutlinedButton.icon(
        key: const Key('lock'),
        style: OutlinedButton.styleFrom(
            backgroundColor: l.locked ? ScColors.activeBg : null,
            side: BorderSide(
                color: l.locked ? ScColors.active : ScColors.divider)),
        onPressed: on ? tap : null,
        icon: icon,
        label: Text(l.locked ? 'Show-Modus' : 'Bearbeiten'),
      ),
    );
  }
}

class StatusBar extends StatelessWidget {
  final StageLink l;
  final ValueChanged<String> onCue;
  const StatusBar(this.l, {super.key, required this.onCue});

  @override
  Widget build(BuildContext context) {
    final set = l.settings;
    final wantOut = '${set['midiOut'] ?? ''}',
        wantIn = '${set['midiIn'] ?? ''}';
    final midi = wantOut.isNotEmpty || wantIn.isNotEmpty;
    final midiOk = (wantOut.isEmpty || l.midiOut.isNotEmpty) &&
        (wantIn.isEmpty || l.midiIn.isNotEmpty);
    return Container(
      height: 52,
      padding: const EdgeInsets.only(left: 16, right: 6),
      decoration: const BoxDecoration(
          color: ScColors.surface,
          border: Border(bottom: BorderSide(color: ScColors.divider))),
      child: Row(children: [
        Expanded(
            child: Row(children: [
          LinkDot(l),
          const SizedBox(width: 8),
          Flexible(
            child: Tooltip(
              message: 'Show öffnen, anlegen, frühere Stände',
              child: TextButton(
                key: const Key('openShows'),
                style: TextButton.styleFrom(
                    foregroundColor: ScColors.textPrimary,
                    textStyle: const TextStyle(
                        fontSize: 17, fontWeight: FontWeight.w700)),
                onPressed: l.connected && !l.standby
                    ? () => showDialog<void>(
                        context: context, builder: (_) => ShowPicker(l))
                    : null,
                child: Text(l.doc?['name']?.toString() ?? 'Show',
                    overflow: TextOverflow.ellipsis),
              ),
            ),
          ),
          const SizedBox(width: 8),
          LockButton(l),
        ])),
        if (l.tc.isNotEmpty)
          _Chip('TC ${l.tc}', 'Empfangener Timecode', ScColors.textSecondary),
        if (midi)
          _Chip(
              'MIDI',
              midiOk
                  ? 'Ausgang: ${l.midiOut.isEmpty ? '–' : l.midiOut} · Eingang: ${l.midiIn.isEmpty ? '–' : l.midiIn.join(', ')}'
                  : 'Ein eingestelltes MIDI-Gerät fehlt',
              midiOk ? ScColors.active : ScColors.error),
        if (l.role == 'backup' || l.peers.isNotEmpty)
          _Chip(
              'Backup',
              l.role == 'backup'
                  ? 'Dies ist der Backup-Rechner'
                  : 'Backup-Rechner läuft mit: ${l.peers.join(', ')}',
              ScColors.active),
        _Chip(
            'CPU ${l.cpu.round()} %',
            'Rechenlast der Ton-Engine',
            l.cpu > 80
                ? ScColors.error
                : l.cpu > 60
                    ? ScColors.warn
                    : ScColors.textDim),
        const SizedBox(width: 12),
        const WallClock(),
        const SizedBox(width: 6),
        AlertBell(l, onCue: onCue),
        StageMenu(l),
      ]),
    );
  }
}

class _Chip extends StatelessWidget {
  final String text, tip;
  final Color col;
  const _Chip(this.text, this.tip, this.col);
  @override
  Widget build(BuildContext context) => Padding(
        padding: const EdgeInsets.symmetric(horizontal: 7),
        child: Tooltip(
          message: tip,
          child: Text(text,
              style: TextStyle(
                  color: col,
                  fontSize: 13,
                  fontWeight: FontWeight.w600,
                  fontFeatures: const [FontFeature.tabularFigures()])),
        ),
      );
}
