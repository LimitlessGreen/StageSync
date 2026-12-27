// Version und Updates: Show-Rechner, Backup- und Bildrechner, diese App.
import 'package:flutter/foundation.dart';
import 'package:material_ui/material_ui.dart';
import 'package:url_launcher/url_launcher.dart';

import '../showcontrol/ui/design_system/sc_colors.dart';
import 'fields.dart';
import 'stage_link.dart';
import 'update.dart';
import 'update_stub.dart' if (dart.library.io) 'update_io.dart' as own;

class UpdateScreen extends StatefulWidget {
  final StageLink l;
  const UpdateScreen(this.l, {super.key});
  @override
  State<UpdateScreen> createState() => _UpdateScreenState();
}

class _UpdateScreenState extends State<UpdateScreen> {
  StageLink get l => widget.l;
  bool _busy = false;
  String _err = '';

  /// Updates starten den Server neu: nicht im Show-Modus und nicht, solange etwas läuft
  String? get _blocked => !l.connected
      ? 'Keine Verbindung zum Show-Rechner.'
      : l.locked
          ? 'Im Show-Modus sind Updates gesperrt.'
          : l.active.isNotEmpty
              ? 'Es laufen Cues. Updates gehen erst, wenn alles steht.'
              : null;

  Future<void> _ask(
      String title, String text, String yes, VoidCallback run) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (c) => AlertDialog(
        title: Text(title),
        content: Text(text),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(c, false),
              child: const Text('Abbrechen')),
          FilledButton(
              key: const Key('updateYes'),
              onPressed: () => Navigator.pop(c, true),
              child: Text(yes)),
        ],
      ),
    );
    if (ok == true) run();
  }

  static Widget _row(String name, String value, {Color? col, Widget? action}) =>
      Padding(
        padding: const EdgeInsets.symmetric(vertical: 4),
        child: Row(children: [
          Expanded(
              child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                Text(name),
                Text(value,
                    style: TextStyle(
                        fontSize: 13, color: col ?? ScColors.textSecondary)),
              ])),
          if (action != null) ...[const SizedBox(width: 8), action],
        ]),
      );

  // ------------------------------------------------------------ Show-Rechner
  Widget _server() {
    final u = l.update;
    final phase = '${u['phase'] ?? ''}', err = '${u['err'] ?? ''}';
    final fallback = '${u['fallback'] ?? ''}';
    final latest = l.latest, previous = u['previous'] as String?;
    final can = u['can'] == true, free = _blocked == null;
    final at = (u['at'] as num?)?.toInt() ?? 0;
    final when = DateTime.fromMillisecondsSinceEpoch(at);
    String two(int x) => x.toString().padLeft(2, '0');
    final (text, col) = switch (phase) {
      'check' => ('Sucht …', null),
      'load' => ('Lädt Version ${latest ?? ''} … ${u['mb'] ?? 0} MB', null),
      'ready' => (
          'Version $latest ist geladen und wartet auf den Neustart',
          ScColors.nextText
        ),
      _ when latest != null => (
          'Version $latest ist da',
          ScColors.nextText,
        ),
      _ when at > 0 => (
          'Aktuell, zuletzt gesucht am ${two(when.day)}.${two(when.month)}. um ${two(when.hour)}:${two(when.minute)} Uhr',
          null
        ),
      _ => ('Noch nicht nach Updates gesucht', null),
    };
    final idle = phase == '' || phase == 'ready';
    return SetupCard('Show-Rechner', [
      _row('Version ${l.serverVersion.isEmpty ? '–' : l.serverVersion}', text,
          col: col),
      if (fallback.isNotEmpty) StageNote(fallback, err: true),
      if (err.isNotEmpty) StageNote(err, err: true),
      if (!can && '${u['why'] ?? ''}'.isNotEmpty) StageNote('${u['why']}.'),
      if (can) ...[
        const SizedBox(height: 6),
        Wrap(spacing: 8, runSpacing: 8, children: [
          if (latest != null)
            FilledButton(
                key: const Key('updateInstall'),
                onPressed: free && idle
                    ? () => _ask(
                        'Auf Version $latest aktualisieren?',
                        'Nach dem Laden startet der Server neu. So lange, meist wenige Sekunden, gibt es weder Ton noch Bild.\n\n'
                            'Shows, Szenen und Layout bleiben, vorher wird eine Kopie angelegt. Startet die neue Version nicht, läuft von selbst wieder die alte.',
                        'Aktualisieren',
                        () => l.send('/update/install'))
                    : null,
                child: Text(phase == 'ready'
                    ? 'Jetzt neu starten'
                    : 'Auf $latest aktualisieren')),
          OutlinedButton(
              key: const Key('updateCheck'),
              onPressed: free && idle ? () => l.send('/update/check') : null,
              child: const Text('Jetzt suchen')),
          if (previous != null)
            TextButton(
                key: const Key('updateBack'),
                onPressed: free && idle
                    ? () => _ask(
                        'Zu Version $previous wechseln?',
                        'Der Server startet neu, so lange gibt es weder Ton noch Bild. Shows und Szenen bleiben, wie sie jetzt sind.',
                        'Wechseln',
                        () => l.send('/update/back'))
                    : null,
                child: Text(versionLess(previous, l.serverVersion)
                    ? 'Zurück zu $previous'
                    : 'Wieder zu $previous')),
        ]),
        SwitchListTile(
            key: const Key('updateAuto'),
            contentPadding: EdgeInsets.zero,
            dense: true,
            title: const Text('Von selbst nach Updates suchen'),
            subtitle: const Text(
                'Zweimal am Tag bei GitHub, nie im Show-Modus. Installiert wird nur auf Knopfdruck.'),
            value: u['auto'] != false,
            onChanged: l.connected
                ? (v) => l.send('/update/auto', [v ? 1 : 0])
                : null),
      ],
    ]);
  }

  // ------------------------------------------------------------ Backup- und Bildrechner
  Widget _machines() => SetupCard('Weitere Rechner', [
        for (final m in l.machines) _machine(m),
        const StageNote(
            'Alle Rechner sollten dieselbe Version haben. Sie holen das Paket beim Show-Rechner und brauchen kein Internet, wenn er sein Update selbst geladen hat.'),
      ]);

  Widget _machine(Machine m) {
    final other = versionsDiffer(m.version, l.serverVersion);
    final older = versionLess(m.version, l.serverVersion);
    final v = m.version.isEmpty ? 'Version unbekannt' : 'Version ${m.version}';
    final (text, col) = switch (m.state) {
      'busy' => ('$v – wird aktualisiert …', null),
      'failed' => (
          '$v – hat nicht gewechselt, bitte dort nachsehen',
          ScColors.error
        ),
      _ => (
          other ? '$v – der Show-Rechner hat ${l.serverVersion}' : v,
          other ? ScColors.warn : null
        ),
    };
    return _row('${m.name} (${m.role == 'backup' ? 'Backup' : 'Bild'})', text,
        col: col,
        action: older && m.can
            ? OutlinedButton(
                key: Key('machine:${m.name}'),
                onPressed: _blocked == null && m.state != 'busy'
                    ? () => l.send('/update/machine', [m.name])
                    : null,
                child: const Text('Aktualisieren'))
            : null);
  }

  // ------------------------------------------------------------ diese App
  bool get _same => own.isThisMachine(l.serverName);

  Future<void> _install() async {
    setState(() {
      _busy = true;
      _err = '';
    });
    final e = await own.installApp(l.host);
    if (!mounted) return;
    setState(() {
      _busy = false;
      _err = e ?? '';
    });
  }

  Future<void> _open(String url) async {
    var ok = false;
    try {
      ok =
          await launchUrl(Uri.parse(url), mode: LaunchMode.externalApplication);
    } catch (_) {}
    if (!ok && mounted) {
      setState(() => _err = 'Der Browser öffnet sich nicht. Adresse: $url');
    }
  }

  Widget _app() {
    final v = l.serverVersion;
    final older = versionLess(appVersion, v);
    final newer = versionLess(v, appVersion);
    final next = own.canInstall ? own.installedVersion() : '';
    final restart = own.canInstall && versionsDiffer(appVersion, next);
    final android = !kIsWeb && defaultTargetPlatform == TargetPlatform.android;
    return SetupCard('Diese App', [
      _row(
          appVersion.isEmpty
              ? 'Zwischenstand ohne Version'
              : 'Version $appVersion',
          restart
              ? 'Version $next ist installiert'
              : older
                  ? 'Älter als der Show-Rechner ($v)'
                  : newer
                      ? 'Neuer als der Show-Rechner ($v)'
                      : appVersion.isEmpty || v.isEmpty
                          ? ''
                          : 'Passt zum Show-Rechner',
          col: restart || older || newer ? ScColors.warn : null),
      if (_err.isNotEmpty) StageNote(_err, err: true),
      if (_busy)
        const Padding(
            padding: EdgeInsets.symmetric(vertical: 8),
            child: LinearProgressIndicator()),
      if (restart)
        FilledButton(
            key: const Key('appRestart'),
            onPressed: () => _ask(
                'App neu starten?',
                'Die Show läuft auf dem Show-Rechner weiter.',
                'Neu starten',
                own.restartApp),
            child: const Text('App neu starten'))
      else if (older && own.canInstall && !_same)
        FilledButton(
            key: const Key('appInstall'),
            onPressed: _busy ? null : _install,
            child: Text('Auf $v aktualisieren'))
      else if (older && !own.canInstall)
        FilledButton(
            key: const Key('appLoad'),
            onPressed: () => _open(android
                ? '$releasesUrl/download/v$v/StageSync-$v-android.apk'
                : '$releasesUrl/tag/v$v'),
            child: Text('Version $v laden')),
    ]);
  }

  @override
  Widget build(BuildContext context) => Scaffold(
        appBar: AppBar(title: const Text('Version und Updates')),
        body: ListenableBuilder(
          listenable: l,
          builder: (_, __) => SetupPage(
              note: _blocked,
              main: [_server()],
              side: [if (l.machines.isNotEmpty) _machines(), _app()]),
        ),
      );
}
