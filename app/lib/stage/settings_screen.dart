// Show-Einstellungen wie im Browser-Pult (ui/js/cues.js, drawCfg): Ziele (grandMA3, OSC), MIDI,
// Fernsteuerung per OSC, „Alles aus“. Jede Änderung geht sofort als `/show/op settings` an den Server.
import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../showcontrol/ui/design_system/sc_colors.dart';
import 'fields.dart';
import 'stage_link.dart';

class SettingsScreen extends StatefulWidget {
  final StageLink l;
  const SettingsScreen(this.l, {super.key});
  @override
  State<SettingsScreen> createState() => _SettingsScreenState();
}

class _SettingsScreenState extends State<SettingsScreen> {
  Map<String, List<String>>? _ports;
  StreamSubscription? _logSub;
  // letzte Meldung des Servers zur Probe eines Ziels
  String _probe = '';
  bool _probeErr = false;

  StageLink get l => widget.l;

  @override
  void initState() {
    super.initState();
    _loadPorts();
    _logSub = l.log.listen((e) {
      if (!mounted) return;
      setState(() {
        _probe = e.$2;
        _probeErr = e.$1 == 'err';
      });
    });
  }

  @override
  void dispose() {
    _logSub?.cancel();
    super.dispose();
  }

  Future<void> _loadPorts() async {
    final p = await l.midiPorts();
    if (mounted) setState(() => _ports = p);
  }

  List<Map<String, dynamic>> get _patches => l.patches;

  void _setPatch(int i, String key, Object value) {
    final ps = [for (final p in _patches) Map<String, dynamic>.of(p)];
    ps[i][key] = value;
    l.setSettings({'patches': ps});
  }

  void _addPatch() {
    final ps = _patches;
    var n = 1;
    while (ps.any((p) => p['id'] == 'p$n')) {
      n++;
    }
    l.setSettings({
      'patches': [
        ...ps,
        {
          'id': 'p$n',
          'name': ps.isEmpty ? 'grandMA3' : 'Ziel $n',
          'host': '192.168.1.10',
          'port': 8000,
          'prefix': ''
        }
      ]
    });
  }

  Future<void> _delPatch(int i) async {
    final p = _patches[i];
    final used = l.cues.where((c) => c['patch'] == p['id']).length;
    if (used > 0) {
      final ok = await showDialog<bool>(
        context: context,
        builder: (c) => AlertDialog(
          title: Text('„${p['name']}“ entfernen?'),
          content: Text(used == 1
              ? 'Ein Cue nutzt dieses Ziel und läuft danach ins Leere.'
              : '$used Cues nutzen dieses Ziel und laufen danach ins Leere.'),
          actions: [
            TextButton(
                onPressed: () => Navigator.pop(c, false),
                child: const Text('Abbrechen')),
            FilledButton(
                onPressed: () => Navigator.pop(c, true),
                child: const Text('Entfernen')),
          ],
        ),
      );
      if (ok != true) return;
    }
    l.setSettings({
      'patches': [
        for (var k = 0; k < _patches.length; k++)
          if (k != i) _patches[k]
      ]
    });
  }

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: l,
      builder: (context, _) {
        final s = l.settings;
        final locked = !l.canEdit;
        final map = (s['midiMap'] as Map?) ?? const {};
        return Scaffold(
          appBar: AppBar(
            backgroundColor: ScColors.surface,
            title: const Text('Show-Einstellungen'),
          ),
          body: AbsorbPointer(
            absorbing: locked,
            child: Opacity(
              opacity: locked ? 0.5 : 1,
              child: ListView(
                padding: const EdgeInsets.fromLTRB(16, 8, 16, 24),
                children: [
                  if (locked)
                    Padding(
                      padding: const EdgeInsets.only(top: 8),
                      child: Text(
                          !l.connected
                              ? 'Keine Verbindung zum Server.'
                              : l.standby
                                  ? 'Backup im Mitlauf: Einstellungen kommen vom Hauptrechner.'
                                  : 'Show-Modus: zum Ändern oben auf das Schloss tippen.',
                          style: const TextStyle(color: ScColors.warn)),
                    ),
                  const StageHead('Fahren'),
                  StageRow(
                      'Doppel-GO (s)',
                      StageField(
                          key: const Key('goLock'),
                          value: '${s['goLock'] ?? 0.3}',
                          number: true,
                          onCommit: (v) => l.setSettings({
                                'goLock':
                                    double.tryParse(v.replaceAll(',', '.')) ??
                                        0.3
                              }))),
                  StageRow(
                      'Alles aus (s)',
                      StageField(
                          key: const Key('panicTime'),
                          value: '${s['panicTime'] ?? 3}',
                          number: true,
                          onCommit: (v) => l.setSettings({
                                'panicTime':
                                    double.tryParse(v.replaceAll(',', '.')) ?? 3
                              }))),
                  const StageNote(
                      'Doppel-GO: ein zweites GO in dieser Zeit zählt nicht (prellender Taster, doppelt gedrückt); 0 = aus. '
                      'Alles aus: so lange blenden „Stopp“ und „Alles aus“ aus.'),
                  StageHead('Ziele',
                      action: TextButton.icon(
                          key: const Key('addPatch'),
                          onPressed: _addPatch,
                          icon: const Icon(Icons.add, size: 18),
                          label: const Text('Ziel'))),
                  if (_patches.isEmpty)
                    const StageNote(
                        'Noch kein Ziel. Ein Ziel ist ein Gerät im Netz: das Lichtpult (grandMA3), '
                        'das Tonpult oder ein anderes Programm.'),
                  for (var i = 0; i < _patches.length; i++)
                    _PatchCard(
                      key: ValueKey('patch:${_patches[i]['id']}'),
                      p: _patches[i],
                      onSet: (k, v) => _setPatch(i, k, v),
                      onDelete: () => _delPatch(i),
                      onTest: (cmd) => l.testPatch('${_patches[i]['id']}', cmd),
                    ),
                  if (_probe.isNotEmpty && _patches.isNotEmpty)
                    Padding(
                      padding: const EdgeInsets.only(top: 4),
                      child: Text(_probe,
                          key: const Key('probe'),
                          style: TextStyle(
                              fontSize: 12,
                              color: _probeErr
                                  ? ScColors.error
                                  : ScColors.textSecondary)),
                    ),
                  const StageNote(
                      'grandMA3: Menü → In & Out → OSC: Zeile anlegen, „Receive“ und „Receive Command“ an, '
                      'Port wie hier (z. B. 8000). Präfix leer = /cmd, „gma3“ = /gma3/cmd. '
                      'OSC kommt ohne Rückmeldung an: ob die Probe wirkt, zeigt nur das Pult.'),
                  StageHead('MIDI',
                      action: IconButton(
                          tooltip: 'Anschlüsse neu suchen',
                          onPressed: _loadPorts,
                          icon: const Icon(Icons.refresh, size: 18))),
                  _PortRow('Ausgang', 'midiOut', _ports?['out'],
                      '${s['midiOut'] ?? ''}', l),
                  _PortRow('Eingang', 'midiIn', _ports?['in'],
                      '${s['midiIn'] ?? ''}', l),
                  for (final (k, name) in const [
                    ('go', 'GO'),
                    ('stop', 'Stopp'),
                    ('panic', 'Alles aus'),
                    ('next', 'Zeiger vor'),
                    ('prev', 'Zeiger zurück')
                  ])
                    StageRow(
                        name,
                        StageField(
                            key: Key('map:$k'),
                            value: '${map[k] ?? ''}',
                            hint: 'z. B. note 1 60',
                            onCommit: (v) => l.setSettings({
                                  'midiMap': {...map, k: v}
                                }))),
                  SwitchListTile(
                    contentPadding: EdgeInsets.zero,
                    dense: true,
                    title: const Text('MIDI Show Control annehmen'),
                    subtitle: const Text('GO, STOP, ALL_OFF'),
                    value: s['mscIn'] == true,
                    onChanged: (v) => l.setSettings({'mscIn': v}),
                  ),
                  SwitchListTile(
                    contentPadding: EdgeInsets.zero,
                    dense: true,
                    title: const Text('MIDI-Timecode lesen'),
                    subtitle: const Text('für Cues mit Timecode-Marke'),
                    value: s['mtcIn'] == true,
                    onChanged: (v) => l.setSettings({'mtcIn': v}),
                  ),
                  const StageHead('Fernsteuerung per OSC'),
                  StageRow(
                      'Port (0 = aus)',
                      StageField(
                          key: const Key('oscIn'),
                          value: '${s['oscIn'] ?? 0}',
                          number: true,
                          onCommit: (v) =>
                              l.setSettings({'oscIn': int.tryParse(v) ?? 0}))),
                  const StageNote(
                      '/go  /stop  /pause  /panic  /next  /prev  /cue/NR/start  /cue/NR/stop  /playhead/NR'),
                ],
              ),
            ),
          ),
        );
      },
    );
  }
}

class _PortRow extends StatelessWidget {
  final String label, settingKey, current;
  final List<String>? names;
  final StageLink l;
  const _PortRow(this.label, this.settingKey, this.names, this.current, this.l);
  @override
  Widget build(BuildContext context) {
    final list = names ?? const <String>[];
    return StageRow(
      label,
      StageDrop(
        key: Key(settingKey),
        value: current,
        items: [
          const DropdownMenuItem(value: '', child: Text('– aus –')),
          for (final n in list)
            DropdownMenuItem(
                value: n, child: Text(n, overflow: TextOverflow.ellipsis)),
          if (current.isNotEmpty && !list.contains(current))
            DropdownMenuItem(
                value: current,
                child: Text('$current (nicht da)',
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(color: ScColors.warn))),
        ],
        onChanged: (v) => l.setSettings({settingKey: v ?? ''}),
      ),
    );
  }
}

class _PatchCard extends StatefulWidget {
  final Map<String, dynamic> p;
  final void Function(String key, Object value) onSet;
  final VoidCallback onDelete;
  final ValueChanged<String> onTest;
  const _PatchCard(
      {super.key,
      required this.p,
      required this.onSet,
      required this.onDelete,
      required this.onTest});
  @override
  State<_PatchCard> createState() => _PatchCardState();
}

class _PatchCardState extends State<_PatchCard> {
  final _cmd = TextEditingController();

  @override
  void dispose() {
    _cmd.dispose();
    super.dispose();
  }

  void _send() {
    if (_cmd.text.trim().isEmpty) return;
    widget.onTest(_cmd.text.trim());
  }

  @override
  Widget build(BuildContext context) {
    final p = widget.p;
    final id = '${p['id']}';
    return Container(
      margin: const EdgeInsets.only(bottom: 8),
      padding: const EdgeInsets.fromLTRB(12, 6, 6, 10),
      decoration: BoxDecoration(
        color: ScColors.surface,
        border: Border.all(color: ScColors.divider),
        borderRadius: BorderRadius.circular(10),
      ),
      child: Column(children: [
        Row(children: [
          Expanded(
              child: StageField(
                  key: Key('name:$id'),
                  value: '${p['name'] ?? ''}',
                  hint: 'Name',
                  onCommit: (v) => widget.onSet('name', v))),
          IconButton(
              key: Key('del:$id'),
              tooltip: 'Ziel entfernen',
              icon: const Icon(Icons.close, size: 18),
              onPressed: widget.onDelete),
        ]),
        Padding(
          padding: const EdgeInsets.only(right: 6),
          child: Column(children: [
            Row(children: [
              Expanded(
                  flex: 3,
                  child: StageField(
                      key: Key('host:$id'),
                      value: '${p['host'] ?? ''}',
                      hint: 'IP-Adresse',
                      onCommit: (v) => widget.onSet('host', v.trim()))),
              const SizedBox(width: 8),
              Expanded(
                  flex: 2,
                  child: StageField(
                      key: Key('port:$id'),
                      value: '${p['port'] ?? 8000}',
                      hint: 'Port',
                      number: true,
                      onCommit: (v) =>
                          widget.onSet('port', int.tryParse(v) ?? 8000))),
              const SizedBox(width: 8),
              Expanded(
                  flex: 2,
                  child: StageField(
                      key: Key('prefix:$id'),
                      value: '${p['prefix'] ?? ''}',
                      hint: 'Präfix (MA3)',
                      onCommit: (v) => widget.onSet('prefix', v))),
            ]),
            const SizedBox(height: 6),
            Row(children: [
              Expanded(
                child: TextField(
                  key: Key('cmd:$id'),
                  controller: _cmd,
                  onSubmitted: (_) => _send(),
                  decoration: const InputDecoration(
                      isDense: true,
                      hintText: 'Probe: MA3-Befehl, z. B. Go+ Sequence 1'),
                ),
              ),
              const SizedBox(width: 8),
              OutlinedButton(
                  key: Key('test:$id'),
                  onPressed: _send,
                  child: const Text('Senden')),
            ]),
          ]),
        ),
      ]),
    );
  }
}
