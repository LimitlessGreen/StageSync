// Cue-Liste bearbeiten und Cue-Inspektor, wie die Ansicht „Cues“ im Browser-Pult (ui/js/cues.js).
// Breit: Liste links, Inspektor rechts. Schmal (Handy): der Inspektor öffnet als eigene Seite.
import 'dart:async';

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../showcontrol/ui/design_system/sc_colors.dart';
import '../showcontrol/ui/design_system/sc_typography.dart';
import 'cue_text.dart';
import 'fields.dart';
import 'stage_link.dart';

const _typeTips = {
  'audio': 'Klang aus der Bibliothek als Objekt im Raum',
  'scene': 'Soundscape-Szene laden',
  'fade': 'Pegel eines Cues, Objekts oder des Masters fahren',
  'stop': 'Cue anhalten (ohne Ziel: alle)',
  'ma3': 'Befehl an die grandMA3',
  'osc': 'OSC-Nachricht an ein fremdes Gerät',
  'midi': 'Note, Controller oder Programmwechsel',
  'msc': 'MIDI Show Control',
  'wait': 'Pause in einer Kette',
  'group': 'Mehrere Cues zusammenfassen',
  'memo': 'Hinweis ohne Wirkung',
  'engine': 'Beliebiger Befehl an die Soundscape-Engine',
  'seq': 'Aufgezeichneten Ablauf starten',
  'start': 'Einen anderen Cue starten',
  'goto': 'Zeiger auf einen anderen Cue setzen',
};

class CuePane extends StatefulWidget {
  final StageLink l;
  const CuePane(this.l, {super.key});
  @override
  State<CuePane> createState() => _CuePaneState();
}

class _CuePaneState extends State<CuePane> {
  String _sel = '';
  bool _wide = false;
  bool _pageOpen = false;
  StreamSubscription? _addedSub;

  StageLink get l => widget.l;
  bool get _locked => !l.connected || l.standby;

  @override
  void initState() {
    super.initState();
    // selbst angelegte Cues gleich auswählen
    _addedSub = l.added.listen((id) {
      if (mounted) _select(id);
    });
    FocusManager.instance.addEarlyKeyEventHandler(_onKey);
  }

  @override
  void dispose() {
    FocusManager.instance.removeEarlyKeyEventHandler(_onKey);
    _addedSub?.cancel();
    super.dispose();
  }

  /// Tasten der Cue-Liste wie im Browser-Pult: Entf löschen · Enter Zeiger auf den gewählten Cue ·
  /// Strg+Z rückgängig · Strg+D duplizieren. GO, Stopp und Zeiger macht der Rahmen (stage_shell).
  KeyEventResult _onKey(KeyEvent e) {
    if (e is! KeyDownEvent || _locked || !keysFree(context)) {
      return KeyEventResult.ignored;
    }
    final k = e.logicalKey;
    final c = l.cue(_sel);
    final hw = HardwareKeyboard.instance;
    if (hw.isControlPressed || hw.isMetaPressed) {
      if (k == LogicalKeyboardKey.keyZ) {
        if (l.undo > 0) l.send('/show/undo');
        return KeyEventResult.handled;
      }
      if (k == LogicalKeyboardKey.keyD && c != null) {
        duplicateCue(l, c);
        return KeyEventResult.handled;
      }
      return KeyEventResult.ignored;
    }
    if (c == null) return KeyEventResult.ignored;
    if (k == LogicalKeyboardKey.delete || k == LogicalKeyboardKey.backspace) {
      // nur die Auswahl weiterrücken, keine Inspektor-Seite öffnen
      removeCue(context, l, c, (id) => setState(() => _sel = id));
      return KeyEventResult.handled;
    }
    if (k == LogicalKeyboardKey.enter || k == LogicalKeyboardKey.numpadEnter) {
      l.send('/show/playhead', [_sel]);
      return KeyEventResult.handled;
    }
    return KeyEventResult.ignored;
  }

  void _select(String id) {
    setState(() => _sel = id);
    if (_wide || _pageOpen || id.isEmpty) return;
    _pageOpen = true;
    Navigator.of(context)
        .push(MaterialPageRoute<void>(
            builder: (_) => ListenableBuilder(
                listenable: l,
                builder: (context, _) {
                  final c = l.cue(_sel);
                  return Scaffold(
                    appBar: AppBar(
                        backgroundColor: ScColors.surface,
                        title: Text(c == null
                            ? 'Cue'
                            : '${c['number']}  ${cueName(c)}')),
                    body: c == null
                        ? const Center(child: Text('Der Cue wurde gelöscht.'))
                        : CueInspector(l, c,
                            key: ValueKey('insp:$_sel'), onSelect: _select),
                  );
                })))
        .then((_) => _pageOpen = false);
  }

  void _add(String type) {
    final cue = <String, Object?>{'type': type};
    final s = l.cue(_sel);
    if (s != null && const ['fade', 'stop', 'start', 'goto'].contains(type)) {
      cue['target'] = s['id']; // zielt auf den gewählten Cue
    }
    if (type == 'fade' && s != null) cue['name'] = 'Fade ${cueName(s)}';
    if ((type == 'ma3' || type == 'osc') && l.patches.isNotEmpty) {
      cue['patch'] = l.patches.first['id'];
    }
    final cues = l.cues;
    l.addCue(cue,
        after: s != null
            ? _sel
            : cues.isEmpty
                ? ''
                : cues.last['id'] as String);
  }

  void _reorder(int from, int to) {
    final cues = l.cues;
    if (to == from || to == from + 1) return;
    final target = to < cues.length ? cues[to] : null;
    l.op({
      'op': 'move',
      'ids': [cues[from]['id']],
      'before': target?['id'] ?? '',
      'group': target?['group'] ?? '',
    });
  }

  @override
  Widget build(BuildContext context) {
    final cues = l.cues;
    final sel = l.cue(_sel);
    return LayoutBuilder(builder: (context, box) {
      _wide = box.maxWidth >= 820;
      final list = Column(children: [
        Expanded(
          child: cues.isEmpty
              ? const Padding(
                  padding: EdgeInsets.all(24),
                  child: Text(
                      'Noch keine Cues.\n\nUnten mit „＋ Cue“ eine Art wählen – z. B. Szene für eine '
                      'Soundscape, Audio für einen Einzelklang, MA3 für einen Befehl ans Lichtpult.',
                      style: TextStyle(color: ScColors.textSecondary)))
              : ReorderableListView.builder(
                  buildDefaultDragHandles: false,
                  itemCount: cues.length,
                  onReorder: _locked ? (_, __) {} : _reorder,
                  itemBuilder: (_, i) => _CueRow(
                    key: ValueKey('cue:${cues[i]['id']}'),
                    l: l,
                    c: cues[i],
                    index: i,
                    selected: cues[i]['id'] == _sel,
                    locked: _locked,
                    onTap: () => _select(cues[i]['id'] as String),
                  ),
                ),
        ),
        Container(
          decoration: const BoxDecoration(
              color: ScColors.surface,
              border: Border(top: BorderSide(color: ScColors.divider))),
          padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
          child: Row(children: [
            PopupMenuButton<String>(
              key: const Key('addCue'),
              enabled: !_locked,
              tooltip: 'Neuen Cue hinter dem gewählten anlegen',
              onSelected: _add,
              itemBuilder: (_) => [
                for (final t in _typeTips.keys)
                  PopupMenuItem(
                    key: Key('new:$t'),
                    value: t,
                    child: Row(children: [
                      SizedBox(
                          width: 26,
                          child: Text(cueTypes[t]!.ico,
                              style: TextStyle(color: cueTypes[t]!.col))),
                      Text(cueTypes[t]!.name),
                      const SizedBox(width: 10),
                      Flexible(
                          child: Text(_typeTips[t]!,
                              overflow: TextOverflow.ellipsis,
                              style: const TextStyle(
                                  color: ScColors.textSecondary,
                                  fontSize: 12))),
                    ]),
                  ),
              ],
              child: const Padding(
                padding: EdgeInsets.symmetric(horizontal: 8, vertical: 8),
                child: Row(mainAxisSize: MainAxisSize.min, children: [
                  Icon(Icons.add, size: 18),
                  SizedBox(width: 4),
                  Text('Cue'),
                ]),
              ),
            ),
            const Spacer(),
            IconButton(
                key: const Key('renumber'),
                tooltip: 'Cues neu nummerieren',
                icon: const Icon(Icons.format_list_numbered, size: 20),
                onPressed: _locked || cues.isEmpty
                    ? null
                    : () => l.op({'op': 'renumber'})),
            IconButton(
                key: const Key('undo'),
                tooltip: 'Letzte Änderung zurücknehmen',
                icon: const Icon(Icons.undo, size: 20),
                onPressed:
                    _locked || l.undo == 0 ? null : () => l.send('/show/undo')),
          ]),
        ),
      ]);
      if (!_wide) return list;
      return Row(children: [
        Expanded(child: list),
        Container(
          width: 380,
          decoration: const BoxDecoration(
              border: Border(left: BorderSide(color: ScColors.divider))),
          child: Material(
            color: ScColors.surface,
            child: sel == null
                ? const Padding(
                    padding: EdgeInsets.all(20),
                    child: Text('Einen Cue wählen, um ihn zu bearbeiten.',
                        style: TextStyle(color: ScColors.textSecondary)))
                : CueInspector(l, sel,
                    key: ValueKey('insp:$_sel'), onSelect: _select),
          ),
        ),
      ]);
    });
  }
}

class _CueRow extends StatelessWidget {
  final StageLink l;
  final Map<String, dynamic> c;
  final int index;
  final bool selected, locked;
  final VoidCallback onTap;
  const _CueRow(
      {super.key,
      required this.l,
      required this.c,
      required this.index,
      required this.selected,
      required this.locked,
      required this.onTap});

  int get _depth {
    var d = 0;
    Map<String, dynamic>? g = c;
    while (g != null && '${g['group'] ?? ''}'.isNotEmpty && d < 4) {
      g = l.cue('${g['group']}');
      d++;
    }
    return d;
  }

  @override
  Widget build(BuildContext context) {
    final id = c['id'] as String;
    final a = l.activeOf(id);
    final play = id == l.playhead;
    final ty = typeOf(c);
    final notes = '${c['notes'] ?? ''}';
    final trig = [c['trig'], c['tc']]
        .where((x) => x != null && '$x'.isNotEmpty)
        .join(' · ');
    final pre = (c['pre'] as num?)?.toDouble() ?? 0;
    final bg = selected
        ? ScColors.selected
        : a != null
            ? (a.state == 'pre'
                ? const Color(0xFF2A2415)
                : const Color(0xFF16301B))
            : Colors.transparent;
    return Opacity(
      opacity: c['armed'] == false ? 0.45 : 1,
      child: Material(
        color: bg,
        child: InkWell(
          onTap: onTap,
          child: Container(
            constraints: const BoxConstraints(minHeight: 44),
            decoration: BoxDecoration(
              border: Border(
                left: BorderSide(
                    color: parseColor(c['color']) ?? Colors.transparent,
                    width: 4),
                bottom: const BorderSide(color: Color(0xFF1A1D22)),
              ),
            ),
            child: Row(children: [
              // Zeiger: Tipp setzt ihn auf diesen Cue
              InkResponse(
                key: Key('ph:$id'),
                radius: 20,
                onTap: locked ? null : () => l.send('/show/playhead', [id]),
                child: SizedBox(
                  width: 34,
                  height: 44,
                  child: Icon(Icons.play_arrow,
                      size: 20,
                      color: play ? ScColors.active : ScColors.textDisabled),
                ),
              ),
              SizedBox(
                width: 40,
                child: Text('${c['number']}',
                    textAlign: TextAlign.right,
                    style: TextStyle(
                        color: play ? ScColors.active : ScColors.textSecondary,
                        fontFeatures: const [FontFeature.tabularFigures()])),
              ),
              SizedBox(width: 10.0 + _depth * 14),
              SizedBox(
                  width: 22,
                  child: Text(ty.ico, style: TextStyle(color: ty.col))),
              Expanded(
                flex: 5,
                child: Column(
                    mainAxisAlignment: MainAxisAlignment.center,
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(cueName(c),
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                              fontWeight: c['type'] == 'group'
                                  ? FontWeight.bold
                                  : FontWeight.w500)),
                      if (notes.isNotEmpty)
                        Text(notes,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: const TextStyle(
                                color: ScColors.textSecondary, fontSize: 12)),
                    ]),
              ),
              Expanded(
                flex: 4,
                child: Padding(
                  padding: const EdgeInsets.only(left: 8),
                  child: Text(cueInfo(l, c),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                          color: ScColors.textSecondary, fontSize: 12)),
                ),
              ),
              SizedBox(
                width: 54,
                child: Text(
                    a != null
                        ? timeText(l, a)
                        : pre > 0
                            ? '+${pre.toStringAsFixed(1)}'
                            : '',
                    textAlign: TextAlign.right,
                    style: ScText.numberSmall.copyWith(
                        color: a == null
                            ? ScColors.textDim
                            : a.state == 'pre'
                                ? ScColors.warn
                                : ScColors.active)),
              ),
              SizedBox(
                width: 30,
                child: Tooltip(
                  message: trig.isEmpty ? '' : 'Auslöser: $trig',
                  child: Text(
                      '${contMark[c['cont']] ?? ''}${trig.isEmpty ? '' : '⌁'}',
                      textAlign: TextAlign.center,
                      style: const TextStyle(color: ScColors.textSecondary)),
                ),
              ),
              if (!locked)
                ReorderableDragStartListener(
                  index: index,
                  child: const Padding(
                    padding: EdgeInsets.symmetric(horizontal: 8),
                    child: Icon(Icons.drag_handle,
                        size: 18, color: ScColors.textDim),
                  ),
                )
              else
                const SizedBox(width: 34),
            ]),
          ),
        ),
      ),
    );
  }
}

/// Cue löschen (Nachfrage bei Gruppen); wählt danach den Nachbarn.
Future<void> removeCue(BuildContext context, StageLink l,
    Map<String, dynamic> c, ValueChanged<String> onSelect) async {
  final id = c['id'] as String;
  final cues = l.cues;
  final kids = cues.where((x) => x['group'] == id).length;
  if (kids > 0) {
    final ok = await showDialog<bool>(
      context: context,
      builder: (d) => AlertDialog(
        title: Text('Gruppe „${cueName(c)}“ löschen?'),
        content: Text('Die $kids Cues darin bleiben erhalten.'),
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
  }
  final i = cues.indexWhere((x) => x['id'] == id);
  final nx = i + 1 < cues.length
      ? cues[i + 1]
      : i > 0
          ? cues[i - 1]
          : null;
  l.op({
    'op': 'del',
    'ids': [id]
  });
  onSelect(nx == null ? '' : nx['id'] as String);
}

/// Cue hinter sich selbst verdoppeln; der neue wird über `/show/added` gewählt.
void duplicateCue(StageLink l, Map<String, dynamic> c) {
  final name = '${c['name'] ?? ''}';
  final copy = Map<String, Object?>.of(c)
    ..remove('id')
    ..['number'] = ''
    ..['name'] = name.isEmpty ? '' : '$name Kopie';
  l.addCue(copy, after: c['id'] as String);
}

// ------------------------------------------------------------------ Inspektor
class CueInspector extends StatelessWidget {
  final StageLink l;
  final Map<String, dynamic> c;

  /// wählt nach Löschen/Duplizieren einen anderen Cue ('' = keinen)
  final ValueChanged<String> onSelect;
  const CueInspector(this.l, this.c, {super.key, required this.onSelect});

  String get id => c['id'] as String;
  String _s(String k) => '${c[k] ?? ''}';

  Widget _txt(String k, String label, {String? hint, int lines = 1}) =>
      StageRow(
          label,
          StageField(
              key: Key('f:$k'),
              value: _s(k),
              hint: hint,
              lines: lines,
              onCommit: (v) => l.setCue(id, {k: v})));

  Widget _num(String k, String label, {String unit = ''}) => StageRow(
      unit.isEmpty ? label : '$label ($unit)',
      StageField(
          key: Key('f:$k'),
          value: _s(k),
          number: true,
          onCommit: (v) => l.setCue(
              id, {k: double.tryParse(v.trim().replaceAll(',', '.')) ?? 0})));

  Widget _sel(String k, String label, List<(String, String)> options) =>
      StageRow(
          label,
          StageSelect(
              key: Key('f:$k'),
              value: _s(k),
              options: options,
              onChanged: (v) => l.setCue(id, {k: v})));

  Widget _chk(String k, String label) => CheckboxListTile(
        key: Key('f:$k'),
        contentPadding: EdgeInsets.zero,
        dense: true,
        controlAffinity: ListTileControlAffinity.leading,
        title: Text(label),
        value: c[k] == true,
        onChanged: (v) => l.setCue(id, {k: v == true}),
      );

  List<(String, String)> _cueOpts(
          {String none = '–', bool Function(Map<String, dynamic>)? where}) =>
      [
        ('', none),
        for (final x in l.cues)
          if (x['id'] != id && (where == null || where(x)))
            ('${x['id']}', '${x['number']}  ${cueName(x)}')
      ];

  List<(String, String)> get _patchOpts => [
        ('', '– Ziel wählen –'),
        for (final p in l.patches)
          ('${p['id']}', '${p['name']} (${p['host']}:${p['port']})')
      ];

  List<Widget> _typeForm() {
    switch (c['type']) {
      case 'audio':
        return [
          _sel('src', 'Klang',
              [('', '– wählen –'), for (final s in l.sources) (s.$1, s.$2)]),
          _num('gain', 'Pegel', unit: 'dB'),
          _num('fadeIn', 'Einblenden', unit: 's'),
          _num('x', 'Ort quer', unit: 'm'),
          _num('y', 'Ort Tiefe', unit: 'm'),
          _num('width', 'Breite', unit: 'm'),
          StageNote(
              'Ort: quer 0 = Mitte, Tiefe 0 = Bühnenkante, Publikum positiv. Breite 0 = Punktquelle. '
              'Läuft der Cue, steht er als Objekt cue_$id auf der Bühne.'),
        ];
      case 'scene':
        return [
          _sel('scene', 'Szene',
              [('', '– wählen –'), for (final s in l.scenes) (s, s)]),
          _num('fade', 'Überblenden', unit: 's'),
        ];
      case 'fade':
        return [
          _sel('target', 'Ziel-Cue',
              _cueOpts(where: (x) => x['type'] == 'audio')),
          _sel('obj', 'oder Objekt', [
            ('', '–'),
            ('master', 'Master (Gesamtpegel)'),
            for (final o in l.objs)
              if (!o.id.startsWith('cue_')) (o.id, o.id),
            if (_s('obj').isNotEmpty &&
                _s('obj') != 'master' &&
                !l.objs.any((o) => o.id == _s('obj')))
              (_s('obj'), '${_s('obj')} (gerade nicht in der Szene)')
          ]),
          _num('gain', 'auf', unit: 'dB'),
          _num('time', 'in', unit: 's'),
          _chk('stop', 'danach anhalten / entfernen'),
          const StageNote('Ein Objekt der Szene hat Vorrang vor dem Ziel-Cue.'),
        ];
      case 'stop':
        return [
          _sel('target', 'Ziel-Cue', _cueOpts(none: 'alle laufenden Cues')),
          _num('time', 'Ausblenden', unit: 's'),
        ];
      case 'engine':
        return [
          _txt('addr', 'Adresse', hint: '/obj/moewen1/gain'),
          _txt('args', 'Werte', hint: '-12 5'),
          const StageNote(
              'Befehle der Engine, z. B. /obj/ID/move x y sek · /obj/ID/gain dB sek · /obj/ID/trigger · '
              '/room/preset salon. Werte mit Leerzeichen getrennt.'),
        ];
      case 'seq':
        return [
          _sel('seq', 'Ablauf',
              [('', '– wählen –'), for (final s in l.seqs) (s, s)]),
        ];
      case 'ma3':
        return [
          _sel('patch', 'Pult', _patchOpts),
          _txt('cmd', 'Befehl', hint: 'Go+ Sequence 1'),
          const StageNote(
              'Wird wie in der Kommandozeile der grandMA3 ausgeführt, z. B. Go+ Sequence 3 · '
              'Goto Cue 12 Sequence 3 · Off Sequence 3 · Macro 5. Ziele: Menü → Einstellungen.'),
        ];
      case 'osc':
        return [
          _sel('patch', 'Ziel', _patchOpts),
          _txt('addr', 'Adresse', hint: '/pfad'),
          _txt('args', 'Werte', hint: '1 2.5 text'),
        ];
      case 'midi':
        return [
          _sel('kind', 'Art', const [
            ('note_on', 'Note an'),
            ('note_off', 'Note aus'),
            ('cc', 'Controller'),
            ('pc', 'Programmwechsel')
          ]),
          _num('ch', 'Kanal'),
          _num('d1', 'Nummer'),
          _num('d2', 'Wert'),
        ];
      case 'msc':
        return [
          _sel('cmd', 'Befehl', [
            for (final x in const [
              'go',
              'stop',
              'resume',
              'timed_go',
              'load',
              'fire',
              'all_off',
              'restore',
              'reset',
              'go_off'
            ])
              (x, x.toUpperCase())
          ]),
          _txt('cue', 'Cue-Nr.', hint: '12.5'),
          _txt('list', 'Liste'),
          _num('dev', 'Geräte-ID'),
          const StageNote('Geräte-ID 0–111 = ein Gerät, 127 = alle.'),
        ];
      case 'wait':
        return [_num('time', 'Dauer', unit: 's')];
      case 'group':
        return [
          _sel('mode', 'Beim GO', const [
            ('all', 'alle Cues darin zugleich'),
            ('first', 'ersten Cue, Rest der Reihe nach')
          ]),
          const StageNote(
              'Cues kommen in die Gruppe über „Gruppe“ unter Ablauf.'),
        ];
      case 'start':
      case 'goto':
        return [_sel('target', 'Ziel-Cue', _cueOpts())];
    }
    return const [
      StageNote(
          'Dieser Cue hat keine Wirkung – er steht als Hinweis in der Liste.')
    ];
  }

  Future<void> _remove(BuildContext context) =>
      removeCue(context, l, c, onSelect);

  void _duplicate() => duplicateCue(l, c);

  @override
  Widget build(BuildContext context) {
    final ty = typeOf(c);
    final locked = !l.connected || l.standby;
    final running = l.activeOf(id) != null;
    return AbsorbPointer(
      absorbing: locked,
      child: Opacity(
        opacity: locked ? 0.5 : 1,
        // kein träges ListView: Felder außerhalb des Bildes sollen ihren Text behalten
        child: SingleChildScrollView(
          padding: const EdgeInsets.fromLTRB(16, 10, 16, 24),
          child:
              Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            Row(children: [
              Text('${ty.ico}  ',
                  style: TextStyle(color: ty.col, fontSize: 18)),
              Expanded(
                  child: Text('${ty.name}-Cue',
                      style: const TextStyle(
                          fontSize: 16, fontWeight: FontWeight.w600))),
              IconButton(
                  key: const Key('fire'),
                  tooltip: 'Diesen Cue jetzt starten',
                  icon: const Icon(Icons.play_arrow),
                  color: ScColors.active,
                  onPressed: () => l.send('/show/fire', [id])),
              IconButton(
                  key: const Key('halt'),
                  tooltip: 'Anhalten',
                  icon: const Icon(Icons.stop),
                  onPressed:
                      running ? () => l.send('/show/stop', [id, 0.5]) : null),
            ]),
            if (locked)
              Text(
                  l.connected
                      ? 'Backup im Mitlauf: Bearbeiten am Hauptrechner.'
                      : 'Keine Verbindung zum Server.',
                  style: const TextStyle(color: ScColors.warn)),
            _txt('number', 'Nr.'),
            _txt('name', 'Name', hint: cueName({...c, 'name': ''})),
            _txt('notes', 'Notiz',
                hint: 'Stichwort, Hinweis für die Inspizienz', lines: 2),
            StageHead(ty.name),
            ..._typeForm(),
            const StageHead('Ablauf'),
            _num('pre', 'Vorlauf', unit: 's'),
            _sel('cont', 'Danach', const [
              ('none', 'wartet auf GO'),
              ('continue', '↓ nächster Cue startet mit'),
              ('follow', '⤓ nächster folgt, wenn dieser fertig ist')
            ]),
            _sel('group', 'Gruppe', [
              ('', '–'),
              for (final x in l.cues)
                if (x['type'] == 'group' && x['id'] != id)
                  ('${x['id']}', '${x['number']}  ${cueName(x)}')
            ]),
            _chk('armed', 'scharf (sonst wird der Cue übersprungen)'),
            const StageHead('Auslöser'),
            _txt('trig', 'MIDI', hint: 'note 1 60'),
            _txt('tc', 'Timecode', hint: '00:12:30:00'),
            StageRow(
              'Farbe',
              Wrap(spacing: 8, children: [
                for (final col in const [
                  '',
                  '#e2574c',
                  '#e0a63a',
                  '#5cc46a',
                  '#4f8fd8',
                  '#b98cf0'
                ])
                  InkWell(
                    key: Key('col:$col'),
                    onTap: () => l.setCue(id, {'color': col}),
                    child: Container(
                      width: 26,
                      height: 26,
                      alignment: Alignment.center,
                      decoration: BoxDecoration(
                        color: parseColor(col) ?? Colors.transparent,
                        borderRadius: BorderRadius.circular(6),
                        border: Border.all(
                            width: _s('color') == col ? 2 : 1,
                            color: _s('color') == col
                                ? ScColors.textPrimary
                                : ScColors.divider),
                      ),
                      child: col.isEmpty
                          ? const Text('∅',
                              style: TextStyle(color: ScColors.textSecondary))
                          : null,
                    ),
                  ),
              ]),
            ),
            StageNote('Von außen per OSC: /cue/${c['number']}/start'),
            const SizedBox(height: 10),
            Wrap(spacing: 8, runSpacing: 8, children: [
              OutlinedButton(
                  key: const Key('dup'),
                  onPressed: _duplicate,
                  child: const Text('Duplizieren')),
              OutlinedButton(
                  key: const Key('del'),
                  style:
                      OutlinedButton.styleFrom(foregroundColor: ScColors.error),
                  onPressed: () => _remove(context),
                  child: const Text('Löschen')),
            ]),
          ]),
        ),
      ),
    );
  }
}
