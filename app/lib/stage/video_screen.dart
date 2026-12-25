// Bildausgabe einrichten: Leinwände, Ausgänge auf Beamer und Bildschirme, Bildrechner. Gehört zum Ort, nicht zur Show.
import 'dart:async';
import 'dart:convert';

import 'package:material_ui/material_ui.dart';

import '../showcontrol/ui/design_system/sc_colors.dart';
import 'cue_text.dart';
import 'fields.dart';
import 'stage_link.dart';
import 'warp_editor.dart';

/// Änderungen am Aufbau: Kopie bearbeiten, sofort zeigen, an den Server schicken
void changeRig(StageLink l, void Function(Map<String, dynamic> r) edit) {
  final r = jsonDecode(jsonEncode(l.rig)) as Map<String, dynamic>;
  r['stages'] ??= [
    {'id': 'main', 'name': 'Leinwand', 'w': 1920, 'h': 1080}
  ];
  r['outputs'] ??= <Object>[];
  edit(r);
  l.rig = r;
  l.setRig(r);
}

void changeOutput(StageLink l, String id, Map<String, Object?> patch) =>
    changeRig(l, (r) {
      for (final o in r['outputs'] as List) {
        if (o['id'] == id) (o as Map).addAll(patch);
      }
    });

/// freie Kennung: a1, a2 …
String freeId(String prefix, Iterable list) {
  var n = 1;
  while (list.any((x) => x['id'] == '$prefix$n')) {
    n++;
  }
  return '$prefix$n';
}

class VideoScreen extends StatefulWidget {
  final StageLink l;
  const VideoScreen(this.l, {super.key});
  @override
  State<VideoScreen> createState() => _VideoScreenState();
}

class _VideoScreenState extends State<VideoScreen> {
  StageLink get l => widget.l;
  bool _test = false;

  void _setTest(bool on) {
    setState(() => _test = on);
    l.send('/video/test', [on ? 1 : 0, '']);
  }

  @override
  void dispose() {
    if (_test) l.send('/video/test', [0, '']);
    super.dispose();
  }

  // ------------------------------------------------------------ Bildrechner
  List<Map<String, dynamic>> _screens(String host) => [
        for (final p in l.players)
          if (host.isEmpty || p['name'] == host)
            ...((p['screens'] as List?) ?? const [])
                .cast<Map<String, dynamic>>()
      ];

  void _addOutput() {
    // erster Bildschirm, auf dem noch nichts läuft; der ganz linke ist meist der zum Bedienen
    final used = {for (final o in l.outputs) '${o['host']}|${o['screen']}'};
    var host = l.players.firstOrNull?['name'] ?? '', screen = '';
    for (final p in l.players) {
      final s = (p['screens'] as List?) ?? const [];
      final free = [
        for (final x in s)
          if (!used.contains('${p['name']}|${x['id']}')) '${x['id']}'
      ];
      if (free.isEmpty) continue;
      host = p['name'];
      screen = s.length > 1 ? free.last : free.first;
      break;
    }
    changeRig(l, (r) {
      final outs = r['outputs'] as List;
      final id = freeId('a', outs);
      outs.add({
        'id': id,
        'name': 'Beamer ${id.substring(1)}',
        'host': host,
        'screen': screen,
        'stage': l.stages.first.id,
        // nur ein Bildschirm: nicht gleich die Bedienung verdecken
        'mode': _screens('$host').length < 2 ? 'window' : 'full',
      });
    });
  }

  Widget _playersCard(bool can) => _Card('Bildrechner', [
        SwitchListTile(
            key: const Key('local'),
            contentPadding: EdgeInsets.zero,
            dense: true,
            title: const Text('Bild auf dem Showrechner ausgeben'),
            subtitle: const Text(
                'Der Server startet die Ausgabe selbst und hält sie am Laufen.'),
            value: l.rig['local'] == true,
            onChanged: can ? (v) => changeRig(l, (r) => r['local'] = v) : null),
        for (final p in l.players) _player(p),
        if (l.players.isEmpty)
          const StageNote('Es ist kein Bildrechner verbunden.'),
        const StageNote(
            'Weitere Rechner: dort „StageSync Bildausgabe“ starten (Linux: start-bild.sh). Sie finden den Server im Netz von selbst.'),
        StageRow(
            'Bild später (ms)',
            StageField(
                key: const Key('delay'),
                value: numText(num0(l.rig['delay']) * 1000),
                number: true,
                onCommit: (t) {
                  final x = double.tryParse(
                      t.trim().replaceAll(',', '.').replaceAll('−', '-'));
                  if (x != null) changeRig(l, (r) => r['delay'] = x / 1000);
                })),
        const StageNote(
            'Gegen Versatz zwischen Bild und Ton. Beamer hinken oft nach: dann einen Wert unter 0 eintragen.'),
        CheckboxListTile(
            key: const Key('hw'),
            contentPadding: EdgeInsets.zero,
            dense: true,
            controlAffinity: ListTileControlAffinity.leading,
            title: const Text('Filme auf der Grafikkarte entpacken'),
            subtitle: const Text(
                'Spart Rechenzeit bei 4K. Vorher mit den eigenen Filmen ausprobieren.'),
            value: l.rig['hw'] == true,
            onChanged:
                can ? (v) => changeRig(l, (r) => r['hw'] = v == true) : null),
      ]);

  Widget _player(Map<String, dynamic> p) {
    final st = (p['status'] as Map?) ?? const {};
    final screens = (p['screens'] as List?) ?? const [];
    final err = st['err'];
    final load = num0(st['loading']).toInt();
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 6),
      child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Padding(
            padding: const EdgeInsets.only(top: 5, right: 8),
            child: Icon(Icons.circle,
                size: 9, color: err == null ? ScColors.active : ScColors.warn)),
        Expanded(
          child:
              Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text('${p['name']}'),
            Text(
                [
                  '${p['gpu'] ?? ''}',
                  for (final s in screens)
                    '${s['id']} ${num0(s['w']).toInt()} × ${num0(s['h']).toInt()}',
                  if (load > 0)
                    'holt noch $load ${load == 1 ? 'Datei' : 'Dateien'}',
                  if (num0(st['fps']) > 0)
                    '${num0(st['fps']).toInt()} Bilder/s',
                ].where((t) => t.isNotEmpty).join(' · '),
                style: const TextStyle(
                    color: ScColors.textSecondary, fontSize: 12)),
            if (err != null)
              Text('$err', style: const TextStyle(color: ScColors.warn)),
          ]),
        ),
      ]),
    );
  }

  // -------------------------------------------------------------- Leinwände
  static const _sizes = [
    (1920, 1080), (1280, 720), (3840, 2160), (1920, 1200), (1024, 768) //
  ];

  Widget _stagesCard(bool can) => _Card('Leinwände', [
        const StageNote(
            'Auf einer Leinwand liegen die Bilder der Cues. Mehrere Beamer können sich eine teilen.'),
        for (final s in l.stages)
          Padding(
            padding: const EdgeInsets.symmetric(vertical: 4),
            child: Row(children: [
              Expanded(
                  flex: 3,
                  child: StageField(
                      key: Key('stage:${s.id}'),
                      value: s.name,
                      onCommit: (v) => _stage(s.id, {'name': v}))),
              const SizedBox(width: 6),
              Expanded(
                  flex: 2,
                  child: StageField(
                      key: Key('stage:${s.id}:size'),
                      value: '${s.w.toInt()} × ${s.h.toInt()}',
                      onCommit: (v) {
                        final n = RegExp(r'\d+')
                            .allMatches(v)
                            .map((m) => int.parse(m[0]!))
                            .toList();
                        if (n.length == 2 && n[0] >= 16 && n[1] >= 16) {
                          _stage(s.id, {'w': n[0], 'h': n[1]});
                        }
                      })),
              PopupMenuButton<(int, int)>(
                  tooltip: 'Größe wählen',
                  enabled: can,
                  icon: const Icon(Icons.aspect_ratio, size: 18),
                  onSelected: (z) => _stage(s.id, {'w': z.$1, 'h': z.$2}),
                  itemBuilder: (_) => [
                        for (final z in _sizes)
                          PopupMenuItem(
                              value: z, child: Text('${z.$1} × ${z.$2}'))
                      ]),
              IconButton(
                  tooltip: 'Leinwand löschen',
                  icon: const Icon(Icons.delete_outline, size: 18),
                  onPressed: can && l.stages.length > 1
                      ? () => changeRig(
                          l,
                          (r) => (r['stages'] as List)
                              .removeWhere((x) => x['id'] == s.id))
                      : null),
            ]),
          ),
        Align(
            alignment: Alignment.centerLeft,
            child: TextButton.icon(
                key: const Key('stageAdd'),
                onPressed: can
                    ? () => changeRig(l, (r) {
                          final v = r['stages'] as List;
                          final id = freeId('l', v);
                          v.add({
                            'id': id,
                            'name': 'Leinwand ${v.length + 1}',
                            'w': 1920,
                            'h': 1080
                          });
                        })
                    : null,
                icon: const Icon(Icons.add, size: 18),
                label: const Text('Leinwand'))),
      ]);

  void _stage(String id, Map<String, Object?> patch) => changeRig(l, (r) {
        for (final s in r['stages'] as List) {
          if (s['id'] == id) (s as Map).addAll(patch);
        }
      });

  // -------------------------------------------------------------- Ausgänge
  /// (Text, Farbe) zum Zustand eines Ausgangs
  (String, Color) _state(Map<String, dynamic> o) {
    if (o['on'] == false) return ('aus', ScColors.textDim);
    final p = l.players
        .where((p) => '${o['host']}'.isEmpty || p['name'] == o['host'])
        .firstOrNull;
    if (p == null) {
      return ('Bildrechner ist nicht verbunden', ScColors.error);
    }
    final e = ((p['status'] as Map?)?['outputs'] as Map?)?[o['id']];
    return e == 'ok'
        ? ('läuft', ScColors.active)
        : e == null
            ? ('startet …', ScColors.warn)
            : ('$e', ScColors.error);
  }

  Widget _output(Map<String, dynamic> o, bool can) {
    final id = '${o['id']}';
    final (text, col) = _state(o);
    final host = '${o['host'] ?? ''}';
    final screens = _screens(host);
    void set(Map<String, Object?> v) => changeOutput(l, id, v);
    return _Card(
      '${o['name'] ?? ''}'.isEmpty ? 'Ausgang' : '${o['name']}',
      key: Key('out:$id'),
      action: Row(mainAxisSize: MainAxisSize.min, children: [
        Flexible(
            child: Text(text,
                overflow: TextOverflow.ellipsis, style: TextStyle(color: col))),
        Switch(
            key: Key('out:$id:on'),
            value: o['on'] != false,
            onChanged: can ? (v) => set({'on': v}) : null),
      ]),
      [
        LayoutBuilder(builder: (_, box) {
          final form = Column(children: [
            StageRow(
                'Name',
                StageField(
                    value: '${o['name'] ?? ''}',
                    onCommit: (v) => set({'name': v}))),
            StageRow(
                'Leinwand',
                StageSelect(
                    value: '${o['stage']}',
                    options: [for (final s in l.stages) (s.id, s.name)],
                    onChanged: (v) => set({'stage': v}))),
            StageRow(
                'Rechner',
                StageSelect(
                    key: Key('out:$id:host'),
                    value: host,
                    options: [
                      if (host.isEmpty) ('', 'jeder'),
                      for (final p in l.players)
                        ('${p['name']}', '${p['name']}')
                    ],
                    onChanged: (v) => set({'host': v, 'screen': ''}))),
            StageRow(
                'Bildschirm',
                StageSelect(
                    key: Key('out:$id:screen'),
                    value: '${o['screen'] ?? ''}',
                    options: [
                      ('', 'der erste'),
                      for (final s in screens)
                        (
                          '${s['id']}',
                          '${s['id']} (${num0(s['w']).toInt()} × ${num0(s['h']).toInt()})'
                        )
                    ],
                    onChanged: (v) => set({'screen': v}))),
            StageRow(
                'Anzeige',
                StageSelect(
                    key: Key('out:$id:mode'),
                    value: '${o['mode'] ?? 'full'}',
                    options: const [
                      ('full', 'ganzer Bildschirm'),
                      ('window', 'Fenster')
                    ],
                    onChanged: (v) => set({'mode': v}))),
          ]);
          final view =
              Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            AspectRatio(
                aspectRatio: 16 / 9,
                child: o['on'] == false
                    ? const ColoredBox(color: Colors.black)
                    : OutputPreview(l, id)),
            const SizedBox(height: 6),
            Wrap(spacing: 8, children: [
              FilledButton.icon(
                  key: Key('out:$id:warp'),
                  onPressed: can
                      ? () => Navigator.of(context).push(
                          MaterialPageRoute<void>(
                              builder: (_) => WarpScreen(l, id, keep: _test)))
                      : null,
                  icon: const Icon(Icons.transform, size: 18),
                  label: const Text('Ausrichten …')),
              TextButton(
                  onPressed: can
                      ? () => changeRig(
                          l,
                          (r) => (r['outputs'] as List)
                              .removeWhere((x) => x['id'] == id))
                      : null,
                  child: const Text('Löschen')),
            ]),
          ]);
          return box.maxWidth > 560
              ? Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  Expanded(child: form),
                  const SizedBox(width: 16),
                  Expanded(child: view)
                ])
              : Column(children: [view, form]);
        }),
      ],
    );
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
        listenable: l,
        builder: (context, _) {
          final can = l.canEdit;
          final setup = [_playersCard(can), _stagesCard(can)];
          final outs = [
            for (final o in l.outputs) _output(o, can),
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 8),
              child: OutlinedButton.icon(
                  key: const Key('outAdd'),
                  onPressed: can ? _addOutput : null,
                  icon: const Icon(Icons.add_to_queue, size: 18),
                  label: const Text('Ausgang hinzufügen')),
            ),
            if (l.outputs.isEmpty)
              const StageNote(
                  'Ein Ausgang ist ein Beamer oder Bildschirm. Ohne Ausgang ist von den Bild-Cues nichts zu sehen.'),
          ];
          return Scaffold(
            appBar: AppBar(title: const Text('Bildausgabe'), actions: [
              const Text('Testbild'),
              Switch(
                  key: const Key('test'),
                  value: _test,
                  onChanged: l.connected && !l.standby ? _setTest : null),
              const SizedBox(width: 12),
            ]),
            body: LayoutBuilder(builder: (_, box) {
              final note = can
                  ? null
                  : Padding(
                      padding: const EdgeInsets.all(12),
                      child: Text(
                          l.locked
                              ? 'Show-Modus: Ändern ist gesperrt.'
                              : l.standby
                                  ? 'Backup im Mitlauf: Ändern am Hauptrechner.'
                                  : 'Keine Verbindung zum Server.',
                          style: const TextStyle(color: ScColors.warn)));
              Widget col(List<Widget> v) => SingleChildScrollView(
                  padding: const EdgeInsets.all(12),
                  child: AbsorbPointer(
                      absorbing: !can,
                      child: Column(
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: v)));
              return Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    if (note != null) note,
                    Expanded(
                      child: box.maxWidth >= 1000
                          ? Row(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                  Expanded(flex: 5, child: col(outs)),
                                  Expanded(flex: 3, child: col(setup)),
                                ])
                          : col([...outs, ...setup]),
                    ),
                  ]);
            }),
          );
        },
      );
}

class _Card extends StatelessWidget {
  final String title;
  final Widget? action;
  final List<Widget> children;
  const _Card(this.title, this.children, {super.key, this.action});
  @override
  Widget build(BuildContext context) => Card(
        margin: const EdgeInsets.only(bottom: 12),
        elevation: 0,
        color: ScColors.surface,
        shape: RoundedRectangleBorder(
            side: const BorderSide(color: ScColors.divider),
            borderRadius: BorderRadius.circular(8)),
        child: Padding(
          padding: const EdgeInsets.fromLTRB(14, 8, 14, 12),
          child:
              Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            SizedBox(
              height: 40,
              child: Row(children: [
                Expanded(
                    child: Text(title,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(
                            fontSize: 16, fontWeight: FontWeight.w600))),
                if (action != null) Flexible(child: action!),
              ]),
            ),
            ...children,
          ]),
        ),
      );
}

/// Kontrollbild eines Ausgangs, zweimal je Sekunde neu, solange man es sieht
class OutputPreview extends StatefulWidget {
  final StageLink l;
  final String id;
  const OutputPreview(this.l, this.id, {super.key});
  @override
  State<OutputPreview> createState() => _OutputPreviewState();
}

class _OutputPreviewState extends State<OutputPreview> {
  Timer? _t;
  int _n = 0;
  ImageProvider? _img;
  bool _busy = false;

  @override
  void initState() {
    super.initState();
    _t = Timer.periodic(const Duration(milliseconds: 500), (_) => _next());
  }

  Future<void> _next() async {
    if (_busy || !mounted || ModalRoute.of(context)?.isCurrent == false) return;
    _busy = true;
    final img = NetworkImage('${widget.l.previewUri(widget.id, ++_n)}');
    var ok = true;
    await precacheImage(img, context, onError: (_, __) => ok = false);
    _busy = false;
    // nicht im Bildspeicher sammeln: jedes ist nur einmal zu sehen
    final old = _img;
    if (!mounted) return;
    if (ok) {
      setState(() => _img = img);
      old?.evict();
    } else {
      img.evict();
    }
  }

  @override
  void dispose() {
    _t?.cancel();
    _img?.evict();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => ColoredBox(
      color: Colors.black,
      child: _img == null
          ? const Center(
              child: Text('noch kein Bild',
                  style: TextStyle(color: ScColors.textDim)))
          : Image(image: _img!, fit: BoxFit.fill, gaplessPlayback: true));
}
