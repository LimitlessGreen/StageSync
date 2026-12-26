// Kopfzeile am Bedienplatz: Show, Listen, Bearbeiten | Show, Zustand von Verbindung, Backup, MIDI und Rechenlast, Uhr, Meldungen.
import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../showcontrol/ui/design_system/sc_colors.dart';
import 'alerts.dart';
import 'cue_lists.dart';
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

/// Show-Modus umschalten. Sperren geht sofort, Entsperren fragt nach – sonst nützt die Sperre nichts.
Future<void> toggleLock(BuildContext context, StageLink l,
    {ValueChanged<bool>? onChanged}) async {
  if (!l.locked) {
    l.setLocked(true);
    onChanged?.call(true);
    return;
  }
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
  if (ok != true) return;
  l.setLocked(false);
  onChanged?.call(false);
}

/// Schalter „Bearbeiten | Show“: ein Druck irgendwo darauf wechselt
class ModeSwitch extends StatelessWidget {
  final StageLink l;
  final ValueChanged<bool>? onChanged;
  const ModeSwitch(this.l, {super.key, this.onChanged});

  Widget _half(String text, bool on) => Container(
        height: 30,
        alignment: Alignment.center,
        padding: const EdgeInsets.symmetric(horizontal: 14),
        decoration: ShapeDecoration(
            color: on ? ScColors.segment : Colors.transparent,
            shape: const StadiumBorder()),
        child: Text(text,
            style: TextStyle(
                fontSize: 13.5,
                fontWeight: on ? FontWeight.w500 : FontWeight.w400,
                color: on ? ScColors.textPrimary : ScColors.textSecondary)),
      );

  @override
  Widget build(BuildContext context) {
    final on = l.connected && !l.standby;
    return Tooltip(
      message: l.locked
          ? 'Show-Modus: Bearbeiten gesperrt, Fahren und Regler frei'
          : 'Bearbeiten ist frei. Vor der Vorstellung auf „Show“ stellen.',
      child: Material(
        color: ScColors.surface,
        shape: const StadiumBorder(),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          key: const Key('lock'),
          canRequestFocus: false,
          onTap: on ? () => toggleLock(context, l, onChanged: onChanged) : null,
          child: Padding(
            padding: const EdgeInsets.all(2),
            child: Row(mainAxisSize: MainAxisSize.min, children: [
              _half('Bearbeiten', !l.locked),
              _half('Show', l.locked),
            ]),
          ),
        ),
      ),
    );
  }
}

/// Kopfzeile: Show, Listen als Reiter, Zustand der Technik, Bearbeiten | Show, Uhr
class StatusBar extends StatelessWidget {
  final StageLink l;
  final ValueChanged<String> onCue;
  final ValueChanged<bool>? onMode;

  /// Listen anlegen und umbenennen (in der Cue-Ansicht)
  final bool editLists;
  const StatusBar(this.l,
      {super.key, required this.onCue, this.onMode, this.editLists = false});

  @override
  Widget build(BuildContext context) {
    final set = l.settings;
    final wantOut = '${set['midiOut'] ?? ''}',
        wantIn = '${set['midiIn'] ?? ''}';
    final midi = wantOut.isNotEmpty || wantIn.isNotEmpty;
    final midiOk = (wantOut.isEmpty || l.midiOut.isNotEmpty) &&
        (wantIn.isEmpty || l.midiIn.isNotEmpty);
    return Container(
      height: 46,
      padding: const EdgeInsets.only(left: 14, right: 6),
      color: ScColors.bar,
      child: Row(children: [
        LinkDot(l),
        const SizedBox(width: 2),
        ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 200),
          child: Tooltip(
            message: 'Show öffnen, anlegen, frühere Stände',
            child: TextButton(
              key: const Key('openShows'),
              style: TextButton.styleFrom(
                  foregroundColor: ScColors.textPrimary,
                  padding: const EdgeInsets.symmetric(horizontal: 10)),
              onPressed: l.connected && !l.standby
                  ? () => showDialog<void>(
                      context: context, builder: (_) => ShowPicker(l))
                  : null,
              child: Text(l.doc?['name']?.toString() ?? 'Show',
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(
                      fontSize: 15, fontWeight: FontWeight.w600)),
            ),
          ),
        ),
        const SizedBox(width: 6),
        Expanded(
            child: Align(
                alignment: Alignment.bottomLeft,
                child: ListBar(l, edit: editLists))),
        const SizedBox(width: 8),
        if (l.tc.isNotEmpty)
          _Chip('TC ${l.tc}', 'Empfangener Timecode', ScColors.textSecondary),
        if (midi)
          _Chip(
              'MIDI',
              midiOk
                  ? 'Ausgang: ${l.midiOut.isEmpty ? '–' : l.midiOut} · Eingang: ${l.midiIn.isEmpty ? '–' : l.midiIn.join(', ')}'
                  : 'Ein eingestelltes MIDI-Gerät fehlt',
              midiOk ? ScColors.textDim : ScColors.error),
        if (l.role == 'backup' || l.peers.isNotEmpty)
          _Chip(
              'Backup',
              l.role == 'backup'
                  ? 'Dies ist der Backup-Rechner'
                  : 'Backup-Rechner läuft mit: ${l.peers.join(', ')}',
              ScColors.textDim),
        _Chip(
            '${MediaQuery.sizeOf(context).width > 1250 ? 'Rechner ' : ''}${l.cpu.round()} %',
            'Rechenlast der Ton-Engine',
            l.cpu > 80
                ? ScColors.error
                : l.cpu > 60
                    ? ScColors.warn
                    : ScColors.textDim),
        const SizedBox(width: 8),
        ModeSwitch(l, onChanged: onMode),
        const SizedBox(width: 14),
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
                  fontFeatures: const [FontFeature.tabularFigures()])),
        ),
      );
}
