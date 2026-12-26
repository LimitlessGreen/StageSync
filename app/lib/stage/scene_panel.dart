// Szenen-Inspektor (nichts gewählt): Szene laden/speichern, Raumhall (Presets, Regler, als Raum speichern) und
// Hall-Plugins. Entspricht `buildScene` und dem Szenen-Menü im Browser-Pult.
import 'package:material_ui/material_ui.dart';

import '../showcontrol/ui/design_system/sc_colors.dart';
import 'fields.dart';
import 'motion.dart';
import 'stage_link.dart';
import 'stage_map.dart' show ParamSlider;

/// Regler des eingebauten Halls (wie `ROOM_PARAMS` im Browser-Pult)
class RoomParam {
  final String key, name, tip;
  final double min, max, step;
  final bool log;
  final String Function(double) fmt;
  const RoomParam(this.key, this.name, this.min, this.max, this.fmt,
      {this.step = 0, this.log = false, this.tip = ''});
}

String _hz(double v) =>
    v >= 1000 ? '${(v / 1000).toStringAsFixed(1)} kHz' : '${v.round()} Hz';

final roomParams = [
  RoomParam('t60', 'Nachhall', 0.1, 8, (v) => '${v.toStringAsFixed(2)} s',
      step: 0.05, tip: 'Nachhallzeit'),
  RoomParam('size', 'Größe', 0.2, 4, (v) => '×${v.toStringAsFixed(2)}',
      step: 0.05, tip: 'Raumgröße (Abstand der Reflexionen)'),
  RoomParam('damp', 'Dämpfung', 500, 16000, _hz,
      log: true,
      tip:
          'Höhen im Nachhall: niedrig = dumpf (Holz, Stoff), hoch = hart (Glas, Stein)'),
  RoomParam('pre', 'Vorlauf', 0, 0.2, (v) => '${(v * 1000).round()} ms',
      step: 0.002, tip: 'Zeit bis zum ersten Hall'),
  RoomParam('amp', 'Pegel', 0, 2, (v) => '${(v * 100).round()} %',
      step: 0.01,
      tip:
          'Lautstärke des eingebauten Halls (0 = aus, z. B. wenn ein Hall-Plugin übernimmt)'),
];

/// Name für Dateien, wie `clean` im Browser-Pult (klein, Umlaute umschreiben, sonst `_`)
String cleanName(String s) => s
    .trim()
    .toLowerCase()
    .replaceAll('ä', 'ae')
    .replaceAll('ö', 'oe')
    .replaceAll('ü', 'ue')
    .replaceAll('ß', 'ss')
    .replaceAll(RegExp(r'[^a-z0-9_]+'), '_')
    .replaceAll(RegExp(r'^_+|_+$'), '');

class SceneInspector extends StatefulWidget {
  final StageLink l;
  final VoidCallback? onClose;
  const SceneInspector(this.l, {super.key, this.onClose});
  @override
  State<SceneInspector> createState() => _SceneInspectorState();
}

class _SceneInspectorState extends State<SceneInspector> {
  double fade = 3;
  final _scene = TextEditingController(), _room = TextEditingController();

  StageLink get l => widget.l;

  @override
  void dispose() {
    _scene.dispose();
    _room.dispose();
    super.dispose();
  }

  void _toast(String s) => ScaffoldMessenger.maybeOf(context)?.showSnackBar(
      SnackBar(content: Text(s), duration: const Duration(seconds: 2)));

  Future<void> _saveScene() async {
    final n = cleanName(_scene.text);
    if (n.isEmpty) return;
    if (l.scenes.contains(n)) {
      final ok = await showDialog<bool>(
        context: context,
        builder: (c) => AlertDialog(
          title: Text('Szene „$n“ überschreiben?'),
          actions: [
            TextButton(
                onPressed: () => Navigator.pop(c, false),
                child: const Text('Abbrechen')),
            FilledButton(
                onPressed: () => Navigator.pop(c, true),
                child: const Text('Überschreiben')),
          ],
        ),
      );
      if (ok != true) return;
    }
    l.send('/scene/save', [n]);
    _toast('Szene „$n“ gespeichert');
  }

  void _saveRoom() {
    final n = cleanName(_room.text);
    if (n.isEmpty) return;
    l.send('/room/save', [n]);
    _room.clear();
    _toast('Raum „$n“ gespeichert');
  }

  @override
  Widget build(BuildContext context) {
    final locked = !l.connected;
    final noSave = locked ||
        l.locked; // im Show-Modus lädt man Szenen, ändert sie aber nicht
    final cur = l.scene.isEmpty || l.scene == 'none' ? '' : l.scene;
    if (_scene.text.isEmpty && cur.isNotEmpty) _scene.text = cur;
    return ListView(
      padding: const EdgeInsets.fromLTRB(14, 8, 8, 16),
      children: [
        Row(children: [
          Expanded(
            child: Text.rich(
                TextSpan(children: [
                  const TextSpan(
                      text: 'Szene',
                      style:
                          TextStyle(fontSize: 17, fontWeight: FontWeight.w600)),
                  TextSpan(
                      text: '  ${cur.isEmpty ? 'ohne Namen' : cur}',
                      style: const TextStyle(
                          color: ScColors.textSecondary, fontSize: 13)),
                ]),
                key: const Key('sceneTitle'),
                overflow: TextOverflow.ellipsis),
          ),
          if (widget.onClose != null)
            IconButton(
                tooltip: 'Schließen',
                icon: const Icon(Icons.close),
                onPressed: widget.onClose),
        ]),

        // ---------------------------------------------------- Szene laden / speichern
        const StageHead('Szene laden'),
        if (l.scenes.isEmpty) const StageNote('Noch keine Szenen.'),
        Wrap(spacing: 6, runSpacing: 6, children: [
          for (final s in l.scenes)
            ChoiceChip(
              key: Key('scene:$s'),
              label: Text(s),
              selected: s == cur,
              onSelected:
                  locked ? null : (_) => l.send('/scene/load', [s, fade]),
            ),
        ]),
        StageRow(
            'Überblenden',
            Row(children: [
              Expanded(
                child: Slider(
                  key: const Key('sceneFade'),
                  value: fade,
                  min: 0,
                  max: 10,
                  divisions: 20,
                  activeColor: ScColors.textDim,
                  onChanged: (v) => setState(() => fade = v),
                ),
              ),
              SizedBox(
                  width: 44,
                  child: Text('${fade.toStringAsFixed(1)} s',
                      textAlign: TextAlign.right,
                      style: const TextStyle(
                          color: ScColors.textSecondary, fontSize: 12))),
            ])),
        const StageHead('Aktuellen Stand speichern'),
        Row(children: [
          Expanded(
            child: TextField(
              key: const Key('sceneName'),
              controller: _scene,
              enabled: !noSave,
              decoration:
                  const InputDecoration(hintText: 'Name', isDense: true),
              onSubmitted: (_) => _saveScene(),
            ),
          ),
          const SizedBox(width: 8),
          FilledButton(
              key: const Key('sceneSave'),
              onPressed: noSave ? null : _saveScene,
              child: const Text('Speichern')),
        ]),

        // ---------------------------------------------------- Raumhall
        const StageHead('Raum / Hall'),
        Wrap(spacing: 6, runSpacing: 6, children: [
          for (final r in l.rooms)
            ChoiceChip(
              key: Key('room:$r'),
              label: Text(r),
              selected: r == l.roomName,
              onSelected: locked ? null : (_) => l.send('/room/preset', [r]),
            ),
        ]),
        const SizedBox(height: 6),
        for (final p in roomParams)
          Builder(builder: (_) {
            final linked = l.graph.linkInto('room', p.key) != null;
            return ParamSlider(
              key: Key('rp:${p.key}'),
              name: p.name,
              tip: linked ? '${p.tip} – kommt aus dem Graphen' : p.tip,
              value: l.roomP[p.key] ?? p.min,
              min: p.min,
              max: p.max,
              step: p.step,
              log: p.log,
              fmt: (v) => linked ? 'Graph' : p.fmt(v),
              onChanged: locked || linked
                  ? null
                  : (v) => l.send('/room/set', [p.key, v]),
            );
          }),
        Row(children: [
          Expanded(
            child: TextField(
              key: const Key('roomName'),
              controller: _room,
              enabled: !noSave,
              decoration: const InputDecoration(
                  hintText: 'Als Raum speichern – Name', isDense: true),
              onSubmitted: (_) => _saveRoom(),
            ),
          ),
          const SizedBox(width: 8),
          OutlinedButton(
              key: const Key('roomSave'),
              onPressed: noSave ? null : _saveRoom,
              child: const Text('Speichern')),
        ]),

        // ---------------------------------------------------- Hall-Plugins
        FxSection(l, 'room',
            title: 'Hall-Plugins (VST3)',
            empty:
                'Hall-Plugins laufen parallel zum eingebauten Hall und bekommen den Hall-Anteil aller Objekte.'),
        const StageHead('Kurz erklärt'),
        const StageNote(
            'Objekt ziehen = Position. Objekt oder Lautsprecher antippen = einstellen. '
            '🎧 ziehen = Abhörplatz der Kopfhörer-Vorschau. Mausrad oder zwei Finger = Zoom.'),
      ],
    );
  }
}

// ------------------------------------------------------------------ Effektkette (VST3)
/// Plugins eines Halters (`room`, `obj:<id>`): hinzufügen, ein/aus, Fenster, entfernen, Anteil und Regler.
class FxSection extends StatefulWidget {
  final StageLink l;
  final String target, title, empty;
  const FxSection(this.l, this.target,
      {super.key, required this.title, this.empty = ''});
  @override
  State<FxSection> createState() => _FxSectionState();
}

bool _on(Object? v) => v == true || (v is num && v > 0);

class _FxSectionState extends State<FxSection> {
  final _open = <String>{};
  StageLink get l => widget.l;

  String get _path => widget.target == 'room'
      ? '/room/fx'
      : widget.target.startsWith('ag:')
          ? '/ag/${widget.target.substring(3)}/fx'
          : '/obj/${widget.target.substring(4)}/fx';

  Future<void> _add() async {
    final key = await showDialog<String>(
        context: context, builder: (_) => PluginPicker(l.plugins));
    if (key == null) return;
    l.send(_path, ['add', key]);
  }

  @override
  Widget build(BuildContext context) {
    final locked = !l.connected;
    final list = [
      for (final f in (l.fx[widget.target] as List?) ?? const [])
        if (f is Map) f.cast<String, dynamic>()
    ];
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      StageHead(widget.title,
          action: TextButton.icon(
              key: Key('fxAdd:${widget.target}'),
              onPressed: locked || l.plugins.isEmpty ? null : _add,
              icon: const Icon(Icons.add, size: 16),
              label: const Text('Effekt'))),
      if (l.plugins.isEmpty)
        const StageNote(
            'Keine VST3-Plugins gefunden (Suchorte ~/.vst3, /usr/lib/vst3) oder VSTPlugin fehlt in der Engine.')
      else if (list.isEmpty && widget.empty.isNotEmpty)
        StageNote(widget.empty),
      for (var i = 0; i < list.length; i++) _fx(list[i], i, locked),
    ]);
  }

  /// Wohin die Kurve eines Plugin-Reglers geht: an das Objekt bzw. den Knoten selbst (nicht beim Raum)
  String? get _curveTarget => widget.target == 'room'
      ? null
      : widget.target.startsWith('ag:')
          ? widget.target.substring(3)
          : widget.target;

  /// ◆: Kurve in der Timeline anlegen bzw. wieder lösen (wie `toggleCurve` im Browser-Pult)
  void _toggleCurve(String sock, double v) {
    final tgt = _curveTarget!;
    l.snapGraph();
    if (l.graph.linkInto(tgt, sock) != null) {
      l.graph.unlink(tgt, sock);
    } else {
      final n = l.graph.addNode('curve', {
        'keys': [
          [0, double.parse(v.toStringAsFixed(3)), 'smooth']
        ],
        'lo': 0,
        'hi': 1
      });
      l.graph.link('${n['id']}', 'val', tgt, sock);
    }
    l.commitGraph(now: true);
  }

  Widget _fx(Map<String, dynamic> f, int idx, bool locked) {
    final fid = '${f['fid']}';
    final open = _open.contains(fid);
    final byp = _on(f['bypass']);
    final params = [
      for (final p in (f['params'] as List?) ?? const [])
        if (p is List && p.length >= 2) ('${p[0]}', gnum(p[1]))
    ];
    final more = gnum(f['nparams']).toInt() - params.length;
    final state = _on(f['failed'])
        ? ' – lädt nicht'
        : _on(f['ready'])
            ? ''
            : ' …';
    return Container(
      key: Key('fx:$fid'),
      margin: const EdgeInsets.only(bottom: 4),
      decoration: BoxDecoration(
          color: ScColors.surface2, borderRadius: BorderRadius.circular(6)),
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        Row(children: [
          IconButton(
              tooltip: 'Regler zeigen',
              visualDensity: VisualDensity.compact,
              icon: Icon(open ? Icons.expand_more : Icons.chevron_right),
              onPressed: () =>
                  setState(() => open ? _open.remove(fid) : _open.add(fid))),
          Expanded(
            child: Text('${f['name'] ?? f['key']}$state',
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                    color:
                        byp ? ScColors.textSecondary : ScColors.textPrimary)),
          ),
          TextButton(
            key: Key('fxByp:$fid'),
            style: TextButton.styleFrom(
                minimumSize: const Size(40, 32),
                backgroundColor: byp ? ScColors.surface : ScColors.warn,
                foregroundColor: byp ? ScColors.textSecondary : Colors.black),
            onPressed: locked
                ? null
                : () => l.send(_path, ['bypass', fid, byp ? 0 : 1]),
            child: const Text('Ein'),
          ),
          if (_on(f['editor']))
            IconButton(
                tooltip: 'Plugin-Fenster am Engine-Rechner öffnen',
                visualDensity: VisualDensity.compact,
                icon: const Icon(Icons.open_in_new, size: 18),
                onPressed:
                    locked ? null : () => l.send(_path, ['editor', fid, 1])),
          if (idx > 0 && widget.target != 'room')
            IconButton(
                key: Key('fxUp:$fid'),
                tooltip: 'In der Kette nach vorn',
                visualDensity: VisualDensity.compact,
                icon: const Icon(Icons.arrow_upward, size: 18),
                onPressed: locked ? null : () => l.send(_path, ['up', fid])),
          IconButton(
              key: Key('fxDel:$fid'),
              tooltip: 'Entfernen',
              visualDensity: VisualDensity.compact,
              icon: const Icon(Icons.close, size: 18),
              onPressed: locked ? null : () => l.send(_path, ['remove', fid])),
        ]),
        if (open)
          Padding(
            padding: const EdgeInsets.fromLTRB(8, 0, 4, 6),
            child: Column(children: [
              ParamSlider(
                key: Key('fxMix:$fid'),
                name: 'Anteil',
                value: gnum(f['mix'], 1),
                min: 0,
                max: 1,
                fmt: (v) => '${(v * 100).round()} %',
                onChanged:
                    locked ? null : (v) => l.send(_path, ['mix', fid, v]),
              ),
              for (var i = 0; i < params.length; i++)
                Builder(builder: (_) {
                  final sock = 'fx.$fid.$i';
                  final tgt = _curveTarget;
                  final curve =
                      tgt != null && l.graph.linkInto(tgt, sock) != null;
                  final slider = ParamSlider(
                    key: Key('fxP:$fid:$i'),
                    name: params[i].$1,
                    tip: curve
                        ? '${params[i].$1} – kommt aus dem Graphen'
                        : params[i].$1,
                    value: params[i].$2,
                    min: 0,
                    max: 1,
                    fmt: (v) => '${(v * 100).round()} %',
                    onChanged: locked || curve
                        ? null
                        : (v) => l.send(_path, ['param', fid, i, v]),
                  );
                  if (tgt == null) return slider;
                  return Row(children: [
                    Expanded(child: slider),
                    IconButton(
                      key: Key('fxCurve:$fid:$i'),
                      tooltip: curve
                          ? 'Kurve lösen'
                          : 'In der Timeline automatisieren',
                      visualDensity: VisualDensity.compact,
                      iconSize: 16,
                      color: curve ? ScColors.warn : ScColors.textSecondary,
                      icon:
                          Icon(curve ? Icons.diamond : Icons.diamond_outlined),
                      onPressed: locked
                          ? null
                          : () => _toggleCurve(sock, params[i].$2),
                    ),
                  ]);
                }),
              if (more > 0)
                StageNote('$more weitere Regler im Plugin-Fenster.'),
            ]),
          ),
      ]),
    );
  }
}

/// Plugin aus der Liste wählen (Suche über Name, Hersteller, Kategorie)
class PluginPicker extends StatefulWidget {
  final List<Map<String, dynamic>> plugins;
  const PluginPicker(this.plugins, {super.key});
  @override
  State<PluginPicker> createState() => _PluginPickerState();
}

class _PluginPickerState extends State<PluginPicker> {
  String q = '';
  @override
  Widget build(BuildContext context) {
    final hits = [
      for (final x in widget.plugins)
        if ('${x['name']} ${x['vendor']} ${x['category']}'
            .toLowerCase()
            .contains(q.toLowerCase()))
          x
    ]..sort((a, b) =>
        '${a['name']}'.toLowerCase().compareTo('${b['name']}'.toLowerCase()));
    return AlertDialog(
      title: TextField(
        key: const Key('pluginSearch'),
        autofocus: true,
        decoration: const InputDecoration(hintText: 'Plugin suchen …'),
        onChanged: (v) => setState(() => q = v),
      ),
      content: SizedBox(
        width: 360,
        height: 420,
        child: ListView(children: [
          for (final x in hits.take(120))
            ListTile(
              dense: true,
              title: Text('${x['name']}'),
              subtitle: Text('${x['vendor'] ?? ''}  ${x['category'] ?? ''}'),
              onTap: () => Navigator.pop(context, '${x['key']}'),
            ),
        ]),
      ),
    );
  }
}
