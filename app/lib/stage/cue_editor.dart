// Cue-Liste bearbeiten: Auswahl, Kopieren, Ziehen. Breit: links der Inspektor, in der Mitte die Liste mit
// Zeitbalken ab GO, rechts die Palette für neue Cues, darunter die Wellenform. Schmal (Handy): der Inspektor
// kommt als Blatt von unten, Liste und GO bleiben zu sehen.
import 'dart:async';
import 'dart:math' as math;

import 'package:desktop_drop/desktop_drop.dart';
import 'package:file_selector/file_selector.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../showcontrol/ui/design_system/sc_colors.dart';
import '../showcontrol/ui/design_system/sc_typography.dart';
import 'cue_clip.dart';
import 'cue_inspector.dart';
import 'cue_lists.dart';
import 'cue_text.dart';
import 'fields.dart';
import 'media.dart';
import 'media_screen.dart';
import 'stage_link.dart';
import 'transport.dart' show runText;
import 'wave_editor.dart';

/// Cue-Arten im Menü „Neuer Cue“, in Gruppen
const _typeTips = [
  {
    'audio': 'Audio-Datei oder Klang aus der Bibliothek',
    'video': 'Film, Standbild, Text, Kamera oder Farbe',
    'scene': 'Soundscape-Szene laden',
    'fade': 'Pegel eines Cues, einer Gruppe oder des Masters fahren',
  },
  {
    'group': 'Mehrere Cues zusammenfassen, auch als Playlist',
    'wait': 'Pause in einer Kette',
    'memo': 'Hinweis ohne Wirkung',
  },
  {
    'start': 'Einen anderen Cue starten',
    'stop': 'Cue ausblenden und beenden (ohne Ziel: alle)',
    'pause': 'Cue anhalten; noch einmal: weiter',
    'devamp': 'Schleife einer Audio-Datei zu Ende spielen und verlassen',
    'load': 'Cue ab einer bestimmten Stelle bereitlegen',
    'goto': 'Zeiger auf einen anderen Cue setzen',
    'arm': 'Cue für diesen Lauf scharf schalten',
    'disarm': 'Cue für diesen Lauf unscharf schalten',
    'target': 'Einem Cue für diesen Lauf ein anderes Ziel geben',
    'reset': 'Zurück auf Anfang',
  },
  {
    'ma3': 'Befehl an die grandMA3',
    'osc': 'OSC-Nachricht an ein fremdes Gerät',
    'midi': 'Note, Controller oder Programmwechsel',
    'msc': 'MIDI Show Control',
    'engine': 'Beliebiger Befehl an die Soundscape-Engine',
    'seq': 'Aufgezeichneten Ablauf starten',
  }
];

/// Neue Cues dieser Arten zielen gleich auf den gewählten Cue
const _aims = {
  'fade', 'stop', 'start', 'goto', 'pause', 'devamp', 'load', 'arm', //
  'disarm', 'target', 'reset'
};

/// Die häufigsten Arten stehen direkt in der Palette, der Rest unter „Mehr“
const _palette = {
  'audio': 'Ton',
  'video': 'Bild',
  'ma3': 'Licht',
  'scene': 'Szene',
  'group': 'Gruppe',
  'memo': 'Notiz'
};

class CuePane extends StatefulWidget {
  final StageLink l;
  const CuePane(this.l, {super.key});
  @override
  State<CuePane> createState() => _CuePaneState();
}

class _CuePaneState extends State<CuePane> {
  /// zuletzt gewählter Cue; [_set] enthält ihn und alle weiteren gewählten
  String _sel = '';
  Set<String> _set = {};

  /// am Handy: Antippen fügt zur Auswahl hinzu (nach langem Druck)
  bool _collect = false;
  bool _wide = false;

  /// Handy: Blatt mit dem Inspektor offen, und wie viel der Höhe es nimmt (1 = alles)
  bool _sheet = false;
  double _part = _half;
  static const _half = 0.6;
  bool _dropping = false;

  /// Platz im Cart, auf den der nächste neue Cue kommt
  int? _cell;
  StreamSubscription? _addedSub;
  final _q = TextEditingController();
  final _qFocus = FocusNode();
  final _scroll = ScrollController();

  StageLink get l => widget.l;
  bool get _locked => !l.canEdit;

  /// Zeiger setzen geht auch im Show-Modus
  bool get _canPoint => l.connected && !l.standby;

  /// gewählte Cues, die es noch gibt, in Listenreihenfolge
  List<Map<String, dynamic>> get _chosen => [
        for (final c in l.listCues)
          if (_set.contains(c['id'])) c
      ];
  List<String> get _ids => [for (final c in _chosen) '${c['id']}'];

  /// Sichtbare Cues: Suche (Nummer, Name, Notiz, Art, Wirkung), sonst ohne zugeklappte Gruppen
  List<Map<String, dynamic>> get _shown {
    final q = _q.text.trim().toLowerCase();
    if (q.isEmpty) {
      return [
        for (final c in l.listCues)
          if (!l.parents(c).any((g) => l.folded.contains(g['id']))) c
      ];
    }
    return [
      for (final c in l.listCues)
        if ('${c['number']}' == q ||
            '${c['number']} ${cueName(c)} ${c['notes'] ?? ''} ${typeOf(c).name} ${cueInfo(l, c)}'
                .toLowerCase()
                .contains(q))
          c
    ];
  }

  /// Sprung aus Prüfung oder Protokoll: Cue wählen und in den Blick rollen
  void _reveal() {
    final id = l.reveal.value;
    final c = l.cue(id);
    if (id.isEmpty || !mounted || c == null) return;
    l.reveal.value = '';
    _q.clear();
    if (l.listOf(c) != l.shown.id) l.showList(l.listOf(c));
    l.folded.removeWhere((g) => l.inside(c, g));
    _select(id);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || !_scroll.hasClients) return;
      _scrollTo(id);
    });
  }

  double get _rowH => _wide ? 42 : 56;

  void _scrollTo(String id) {
    if (!mounted || !_scroll.hasClients) return;
    final p = _scroll.position;
    final i = _shown.indexWhere((c) => c['id'] == id);
    _scroll.jumpTo(
        (i * _rowH - p.viewportDimension / 3).clamp(0.0, p.maxScrollExtent));
  }

  @override
  void initState() {
    super.initState();
    // selbst angelegte Cues gleich auswählen
    _addedSub = l.added.listen((id) {
      if (!mounted) return;
      if (l.lists.any((x) => x.id == id)) {
        l.showList(id);
      } else {
        _select(id);
      }
    });
    FocusManager.instance.addEarlyKeyEventHandler(_onKey);
    l.reveal.addListener(_reveal);
    WidgetsBinding.instance.addPostFrameCallback((_) => _reveal());
  }

  @override
  void dispose() {
    FocusManager.instance.removeEarlyKeyEventHandler(_onKey);
    l.reveal.removeListener(_reveal);
    _addedSub?.cancel();
    _q.dispose();
    _qFocus.dispose();
    _scroll.dispose();
    super.dispose();
  }

  // -------------------------------------------------------------- Tasten
  /// Entf löschen · Enter Zeiger auf den gewählten Cue · Strg+Z rückgängig, mit Umschalt wiederholen · Strg+C/X/V ·
  /// Strg+Umschalt+V Eigenschaften einfügen · Strg+D duplizieren · Strg+G gruppieren · Strg+A alle · Strg+F suchen.
  /// GO, Stopp und Zeiger macht der Rahmen (stage_shell).
  KeyEventResult _onKey(KeyEvent e) {
    if (e is! KeyDownEvent) return KeyEventResult.ignored;
    final k = e.logicalKey;
    if (k == LogicalKeyboardKey.escape && _qFocus.hasFocus) {
      setState(_q.clear);
      _qFocus.unfocus();
      return KeyEventResult.handled;
    }
    if (!keysFree(context)) return KeyEventResult.ignored;
    final hw = HardwareKeyboard.instance;
    if (hw.isControlPressed || hw.isMetaPressed) {
      final f = _ctrl(k, hw.isShiftPressed);
      if (f == null) return KeyEventResult.ignored;
      f();
      return KeyEventResult.handled;
    }
    if (_set.isEmpty) return KeyEventResult.ignored;
    if (!_locked &&
        (k == LogicalKeyboardKey.delete || k == LogicalKeyboardKey.backspace)) {
      _delete();
      return KeyEventResult.handled;
    }
    if (_canPoint &&
        l.cart == null &&
        l.cue(_sel) != null &&
        (k == LogicalKeyboardKey.enter ||
            k == LogicalKeyboardKey.numpadEnter)) {
      l.send('/show/playhead', [_sel]);
      return KeyEventResult.handled;
    }
    return KeyEventResult.ignored;
  }

  VoidCallback? _ctrl(LogicalKeyboardKey k, bool shift) {
    if (k == LogicalKeyboardKey.keyF) return _qFocus.requestFocus;
    if (k == LogicalKeyboardKey.keyC && _set.isNotEmpty) return _copy;
    if (k == LogicalKeyboardKey.keyA) {
      return () => setState(() {
            _set = {for (final c in _shown) '${c['id']}'};
            if (!_set.contains(_sel)) _sel = _set.isEmpty ? '' : _set.first;
          });
    }
    if (_locked) return null;
    if (k == LogicalKeyboardKey.keyY ||
        (k == LogicalKeyboardKey.keyZ && shift)) {
      return _redo;
    }
    if (k == LogicalKeyboardKey.keyZ) return _undo;
    if (k == LogicalKeyboardKey.keyV) return shift ? _pasteParts : _paste;
    if (_set.isEmpty) return null;
    if (k == LogicalKeyboardKey.keyX) return _cut;
    if (k == LogicalKeyboardKey.keyD) return _duplicate;
    if (k == LogicalKeyboardKey.keyG) return _group;
    return null;
  }

  // -------------------------------------------------------------- Auswahl
  void _select(String id) {
    setState(() {
      _sel = id;
      _set = {if (id.isNotEmpty) id};
      _collect = false;
    });
    if (_wide || id.isEmpty) return;
    _openSheet();
  }

  void _toggle(String id) => setState(() {
        if (!_set.remove(id)) {
          _set.add(id);
          _sel = id;
        } else if (_sel == id) {
          _sel = _set.isEmpty ? '' : _set.last;
        }
        if (_set.isEmpty) _collect = false;
      });

  void _tap(String id) {
    final hw = HardwareKeyboard.instance;
    if (_collect || hw.isControlPressed || hw.isMetaPressed) return _toggle(id);
    if (hw.isShiftPressed && _sel.isNotEmpty) {
      final list = _shown;
      final a = list.indexWhere((c) => c['id'] == _sel),
          b = list.indexWhere((c) => c['id'] == id);
      if (a >= 0 && b >= 0) {
        setState(() => _set = {
              for (var i = a < b ? a : b; i <= (a < b ? b : a); i++)
                '${list[i]['id']}'
            });
        return;
      }
    }
    _select(id);
  }

  Widget _inspector({bool page = false}) {
    final cs = _chosen;
    if (cs.isEmpty) {
      return page
          ? const Center(child: Text('Der Cue wurde gelöscht.'))
          : const Padding(
              padding: EdgeInsets.all(20),
              child: Text(
                  'Einen Cue wählen, um ihn zu bearbeiten.\n\nMehrere wählen: Strg oder Umschalt halten.',
                  style: TextStyle(color: ScColors.textSecondary)));
    }
    return CueInspector(l, cs,
        key: ValueKey('insp:${_ids.join(',')}'),
        wave: page || !_wavePanel,
        strip: !page,
        onDelete: _delete,
        onDuplicate: _duplicate);
  }

  /// steht die Wellenform unter der Liste?
  bool _wavePanel = false;

  void _openSheet() {
    if (_sheet) return;
    setState(() {
      _sheet = true;
      _part = _half;
    });
    // die Liste ist jetzt niedriger: der gewählte Cue soll zu sehen bleiben
    WidgetsBinding.instance.addPostFrameCallback((_) => _scrollTo(_sel));
  }

  void _closeSheet() {
    FocusManager.instance.primaryFocus?.unfocus();
    setState(() {
      _sheet = false;
      _set = {};
      _sel = '';
      _collect = false;
    });
  }

  // -------------------------------------------------------------- Befehle
  void _undo() {
    if (l.undo > 0) l.send('/show/undo');
  }

  void _redo() {
    if (l.redo > 0) l.send('/show/redo');
  }

  void _copy() {
    copyCues(l, _ids);
    _say(_ids.length == 1 ? 'Cue kopiert' : '${_ids.length} Cues kopiert');
  }

  void _cut() {
    copyCues(l, _ids);
    _delete();
  }

  void _say(String t) {
    ScaffoldMessenger.maybeOf(context)
      ?..clearSnackBars()
      ..showSnackBar(SnackBar(
          content: Text(t),
          duration: const Duration(seconds: 2),
          behavior: SnackBarBehavior.floating,
          width: 320));
  }

  String get _after {
    if (l.cue(_sel) != null && _set.contains(_sel)) return _sel;
    final cues = l.listCues;
    return cues.isEmpty ? '' : '${cues.last['id']}';
  }

  Future<void> _paste() async {
    final cues = await clipCues();
    if (!mounted || _locked) return;
    if (cues.isEmpty) return _say('In der Zwischenablage liegen keine Cues.');
    pasteCues(l, cues, after: _after, cart: l.cart);
  }

  Future<void> _pasteParts() async {
    final cues = await clipCues();
    if (!mounted || _locked || _set.isEmpty) return;
    if (cues.isEmpty) return _say('Erst einen Cue kopieren.');
    await askPasteParts(context, l, cues.first, _ids);
  }

  /// Hinter sich selbst verdoppeln; der neue Cue wird über `/show/added` gewählt.
  void _duplicate() {
    final cs = _chosen;
    if (cs.length == 1 && cs.first['type'] != 'group') {
      final name = '${cs.first['name'] ?? ''}';
      l.addCue(
          Map<String, Object?>.of(cs.first)
            ..remove('id')
            ..['number'] = ''
            ..['name'] = name.isEmpty ? '' : '$name Kopie',
          after: '${cs.first['id']}');
    } else if (cs.isNotEmpty) {
      pasteCues(l, withKids(l, _ids), after: _ids.last, cart: l.cart);
    }
  }

  Future<void> _group() async {
    if (_set.isEmpty || l.cart != null) return;
    l.op({
      'op': 'group',
      'ids': _ids,
      'mode': 'all',
      'name': 'Gruppe',
      'tag': l.tag
    });
  }

  /// Löschen (Nachfrage bei Gruppen, ihr Inhalt bleibt); wählt danach den Nachbarn.
  Future<void> _delete() async {
    final ids = _ids;
    if (ids.isEmpty) return;
    final groups = [
      for (final c in _chosen)
        if (c['type'] == 'group') c
    ];
    final kids = l.cues
        .where((x) =>
            !ids.contains(x['id']) &&
            groups.any((g) => l.inside(x, '${g['id']}')))
        .length;
    if (kids > 0) {
      final ok = await showDialog<bool>(
        context: context,
        builder: (d) => AlertDialog(
          title: Text(groups.length == 1
              ? 'Gruppe „${cueName(groups.first)}“ löschen?'
              : '${groups.length} Gruppen löschen?'),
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
      if (ok != true || !mounted) return;
    }
    final list = _shown;
    final i = list.lastIndexWhere((x) => ids.contains(x['id']));
    String next = '';
    for (final x in [...list.skip(i + 1), ...list.take(i).toList().reversed]) {
      if (!ids.contains(x['id'])) {
        next = '${x['id']}';
        break;
      }
    }
    l.op({'op': 'del', 'ids': ids});
    // nur die Auswahl weiterrücken, am Handy das Blatt schließen
    setState(() {
      _sel = next;
      _set = {if (next.isNotEmpty) next};
      _collect = false;
      _sheet = false;
    });
  }

  /// freie Plätze des Carts, beginnend beim angetippten
  List<int> _cells() {
    final cells = cartCells(l, l.shown);
    final free = [
      for (final (i, c) in cells.indexed)
        if (c == null) i
    ];
    final at = _cell;
    return at == null
        ? free
        : [...free.where((i) => i >= at), ...free.where((i) => i < at)];
  }

  void _add(String type) {
    final cue = <String, Object?>{'type': type};
    final s = _set.contains(_sel) ? l.cue(_sel) : null;
    if (s != null && _aims.contains(type)) {
      cue['target'] = s['id']; // zielt auf den gewählten Cue
    }
    if (type == 'fade') {
      cue['curve'] = 's';
      if (s != null) cue['name'] = 'Fade ${cueName(s)}';
    }
    if ((type == 'ma3' || type == 'osc') && l.patches.isNotEmpty) {
      cue['patch'] = l.patches.first['id'];
    }
    if (l.cart != null) {
      cue['inlist'] = l.cart;
      cue['cell'] = _cells().firstOrNull ?? 0;
      l.addCue(cue);
      _cell = null;
      return;
    }
    l.addCue(cue, after: _after);
  }

  /// Dateien hochladen und je Datei einen Cue anlegen
  Future<void> _addFiles(List<XFile> files) async {
    if (files.isEmpty || _locked) return;
    final cart = l.cart, after = _after;
    final cells = cart == null ? const <int>[] : _cells();
    _cell = null;
    final (ok, bad) = await l.uploadAll(files);
    if (!mounted) return;
    if (ok.isNotEmpty) {
      l.addFileCues(ok,
          after: cart == null ? after : '', cart: cart, cells: cells);
    }
    if (bad != null) _say(bad);
  }

  Future<void> _pickFiles() async {
    try {
      await _addFiles(await pickMedia() ?? const []);
    } catch (_) {
      if (mounted) _say('Dateiauswahl geht auf diesem Gerät nicht.');
    }
  }

  /// Verschieben: eine gezogene Zeile nimmt die ganze Auswahl mit
  void _reorder(int from, int to) {
    final list = _shown;
    if (to == from || to == from + 1) return;
    final id = '${list[from]['id']}';
    final ids = _set.contains(id) ? _ids : [id];
    final target = to < list.length ? list[to] : null;
    // direkt hinter eine leere, offene Gruppe: hinein
    final above = list[to - 1];
    final into = above['type'] == 'group' &&
        !ids.contains(above['id']) &&
        !l.folded.contains(above['id']) &&
        !l.cues.any((c) => c['group'] == above['id']);
    l.op({
      'op': 'move',
      'ids': ids,
      'before': target?['id'] ?? '',
      'group': into ? above['id'] : target?['group'] ?? '',
    });
  }

  Future<void> _moveTo() async {
    final to = await showDialog<String>(
      context: context,
      builder: (d) => SimpleDialog(
        title: const Text('In welche Liste?'),
        children: [
          for (final x in l.lists)
            if (x.id != l.shown.id)
              SimpleDialogOption(
                  key: Key('moveTo:${x.id}'),
                  onPressed: () => Navigator.pop(d, x.id),
                  child: Row(children: [
                    Icon(x.cart ? Icons.grid_view : Icons.format_list_bulleted,
                        size: 18),
                    const SizedBox(width: 12),
                    Text(x.name),
                  ])),
        ],
      ),
    );
    if (to == null) return;
    l.op({'op': 'move', 'ids': _ids, 'before': '', 'group': '', 'list': to});
  }

  Future<void> _renumber() async {
    final ids = _set.length > 1 ? _ids : const <String>[];
    final a = TextEditingController(
        text: ids.isEmpty ? '1' : '${_chosen.first['number']}');
    final b = TextEditingController(text: '1');
    double? num(TextEditingController c) =>
        double.tryParse(c.text.trim().replaceAll(',', '.'));
    final ok = await showDialog<bool>(
      context: context,
      builder: (d) => AlertDialog(
        title: Text(ids.isEmpty
            ? 'Liste neu nummerieren'
            : '${ids.length} Cues neu nummerieren'),
        content: Row(children: [
          Expanded(
              child: TextField(
                  key: const Key('numStart'),
                  controller: a,
                  decoration: const InputDecoration(labelText: 'ab'))),
          const SizedBox(width: 12),
          Expanded(
              child: TextField(
                  controller: b,
                  decoration: const InputDecoration(labelText: 'Schritt'))),
        ]),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(d, false),
              child: const Text('Abbrechen')),
          FilledButton(
              key: const Key('numOk'),
              onPressed: () => Navigator.pop(d, true),
              child: const Text('Nummerieren')),
        ],
      ),
    );
    if (ok != true) return;
    l.op({
      'op': 'renumber',
      if (ids.isNotEmpty) 'ids': ids,
      'start': num(a) ?? 1,
      'step': num(b) ?? 1
    });
  }

  // -------------------------------------------------------------- Ansicht
  /// Menü mit allen Cue-Arten
  Widget _addMenu(Widget child) => PopupMenuButton<String>(
        key: const Key('addCue'),
        enabled: !_locked,
        tooltip: 'Neuen Cue hinter dem gewählten anlegen',
        constraints: BoxConstraints(
            minWidth: 280,
            maxWidth:
                (MediaQuery.sizeOf(context).width - 24).clamp(280.0, 560.0)),
        onSelected: _add,
        itemBuilder: (_) => [
          for (final (i, part) in _typeTips.indexed) ...[
            if (i > 0) const PopupMenuDivider(),
            for (final t in part.keys)
              PopupMenuItem(
                key: Key('new:$t'),
                height: 40,
                value: t,
                child: Row(children: [
                  CueIcon(cueTypes[t]!),
                  const SizedBox(width: 12),
                  SizedBox(
                      width: 136,
                      child: Text(cueTypes[t]!.name,
                          overflow: TextOverflow.ellipsis)),
                  const SizedBox(width: 10),
                  Expanded(
                      child: Text(part[t]!,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(
                              color: ScColors.textSecondary, fontSize: 12))),
                ]),
              ),
          ]
        ],
        child: child,
      );

  static const _gutter = 88.0;

  /// Palette rechts über der Liste: ein Druck legt den Cue hinter dem gewählten an
  Widget _tools() {
    Widget face(IconData icon, String text) => SizedBox(
          width: 64,
          height: 50,
          child: Column(mainAxisAlignment: MainAxisAlignment.center, children: [
            Icon(icon, size: 19, color: ScColors.textPrimary),
            const SizedBox(height: 3),
            Text(text, style: const TextStyle(fontSize: 11.5)),
          ]),
        );
    return Material(
      color: ScColors.surface2,
      elevation: 8,
      shadowColor: Colors.black,
      borderRadius: BorderRadius.circular(16),
      clipBehavior: Clip.antiAlias,
      child: SingleChildScrollView(
        padding: const EdgeInsets.symmetric(vertical: 6),
        child: Column(mainAxisSize: MainAxisSize.min, children: [
          for (final e in _palette.entries)
            Tooltip(
              message: _typeTips
                  .expand((m) => m.entries)
                  .firstWhere((x) => x.key == e.key)
                  .value,
              child: InkWell(
                  key: Key('add:${e.key}'),
                  canRequestFocus: false,
                  onTap: () => _add(e.key),
                  child: face(cueTypes[e.key]!.icon, e.value)),
            ),
          _addMenu(face(Icons.more_horiz, 'Mehr')),
        ]),
      ),
    );
  }

  Widget _toolbar(double width) {
    final tight = width < 560;
    final some = _set.isNotEmpty;
    final audio = _chosen.where((c) => l.mediaOf('${c['src']}') != null);
    PopupMenuItem<VoidCallback> item(String text, VoidCallback f,
            {bool on = true, String hint = '', Key? key}) =>
        PopupMenuItem(
            key: key,
            value: f,
            enabled: on,
            child: Row(children: [
              Expanded(child: Text(text)),
              if (hint.isNotEmpty)
                Text(hint,
                    style:
                        const TextStyle(color: ScColors.textDim, fontSize: 12)),
            ]));
    return Container(
      height: 48,
      color: _wide ? null : ScColors.bar,
      padding: const EdgeInsets.only(left: 12, right: 6),
      child: Row(children: [
        if (!_wide)
          _addMenu(Container(
            height: 38,
            padding: const EdgeInsets.only(left: 10, right: 16),
            decoration: const ShapeDecoration(
                color: ScColors.surface2, shape: StadiumBorder()),
            child: Opacity(
              opacity: _locked ? 0.4 : 1,
              child: const Row(mainAxisSize: MainAxisSize.min, children: [
                Icon(Icons.add, size: 20),
                SizedBox(width: 6),
                Text('Cue'),
              ]),
            ),
          )),
        IconButton(
            key: const Key('addFiles'),
            tooltip: 'Tondateien hinzufügen, je Datei ein Cue',
            icon: const Icon(Icons.audio_file_outlined, size: 20),
            onPressed: _locked ? null : _pickFiles),
        Expanded(
          child: Align(
            alignment: Alignment.centerLeft,
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 300),
              child: SizedBox(
                  height: 38,
                  child: TextField(
                    key: const Key('cueQuery'),
                    controller: _q,
                    focusNode: _qFocus,
                    onChanged: (_) => setState(() {}),
                    decoration: InputDecoration(
                        isDense: true,
                        contentPadding: EdgeInsets.zero,
                        hintText: _wide ? 'Cue suchen' : 'Suchen',
                        border: OutlineInputBorder(
                            borderRadius: BorderRadius.circular(19),
                            borderSide: BorderSide.none),
                        enabledBorder: OutlineInputBorder(
                            borderRadius: BorderRadius.circular(19),
                            borderSide: BorderSide.none),
                        prefixIcon: const Icon(Icons.search, size: 18),
                        suffixIcon: _q.text.isEmpty
                            ? null
                            : IconButton(
                                tooltip: 'Alle Cues zeigen',
                                icon: const Icon(Icons.close, size: 18),
                                onPressed: () => setState(_q.clear))),
                  )),
            ),
          ),
        ),
        IconButton(
            key: const Key('undo'),
            tooltip: 'Letzte Änderung zurücknehmen (Strg+Z)',
            icon: const Icon(Icons.undo, size: 20),
            onPressed: _locked || l.undo == 0 ? null : _undo),
        if (!tight)
          IconButton(
              key: const Key('redo'),
              tooltip: 'Wiederherstellen (Strg+Umschalt+Z)',
              icon: const Icon(Icons.redo, size: 20),
              onPressed: _locked || l.redo == 0 ? null : _redo),
        PopupMenuButton<VoidCallback>(
          key: const Key('cueMenu'),
          tooltip: 'Kopieren, Gruppieren, Nummern, Dateien',
          icon: const Icon(Icons.more_vert, size: 20),
          onSelected: (f) => f(),
          itemBuilder: (_) => [
            item('Kopieren', _copy, on: some, hint: 'Strg+C'),
            item('Ausschneiden', _cut, on: some && !_locked, hint: 'Strg+X'),
            item('Einfügen', _paste, on: !_locked, hint: 'Strg+V'),
            item('Eigenschaften einfügen …', _pasteParts,
                on: some && !_locked, hint: 'Strg+Umschalt+V'),
            const PopupMenuDivider(),
            item('Gruppieren', _group,
                on: some && !_locked && l.cart == null,
                hint: 'Strg+G',
                key: const Key('groupSel')),
            if (l.lists.length > 1)
              item('In andere Liste …', _moveTo,
                  on: some && !_locked, key: const Key('moveTo')),
            item('Lautheit angleichen …',
                () => askLoudness(context, l, audio.toList()),
                on: !_locked && audio.isNotEmpty),
            item('Neu nummerieren …', _renumber,
                on: !_locked && l.listCues.isNotEmpty,
                key: const Key('renumber')),
            const PopupMenuDivider(),
            if (tight)
              item('Wiederherstellen', _redo, on: !_locked && l.redo > 0),
            item('Dateien …', () => showMedia(context, l),
                key: const Key('media')),
          ],
        ),
      ]),
    );
  }

  /// Handy: Leiste, solange mehrere Cues gesammelt werden
  Widget _collectBar() => Material(
        color: ScColors.surface2,
        child: Row(children: [
          const SizedBox(width: 14),
          Expanded(child: Text('${_ids.length} gewählt')),
          IconButton(
              tooltip: 'Gruppieren',
              icon: const Icon(Icons.create_new_folder_outlined),
              onPressed: _locked || l.cart != null ? null : _group),
          IconButton(
              tooltip: 'Löschen',
              icon: const Icon(Icons.delete_outline),
              onPressed: _locked ? null : _delete),
          if (!_wide)
            IconButton(
                tooltip: 'Bearbeiten',
                icon: const Icon(Icons.edit_outlined),
                onPressed: _openSheet),
          IconButton(
              tooltip: 'Auswahl aufheben',
              icon: const Icon(Icons.close),
              onPressed: () => setState(() {
                    _collect = false;
                    _set = {};
                    _sel = '';
                  })),
        ]),
      );

  Widget _rows(double width) {
    final shown = _shown;
    final all = _q.text.trim().isEmpty;
    if (l.listCues.isEmpty) {
      return Padding(
          padding: const EdgeInsets.all(24),
          child: Text(
              'Noch keine Cues.\n\nTondateien hierher ziehen oder ${_wide ? 'rechts in der Palette' : 'oben mit „Cue“'} eine Art wählen – z. B. Szene '
              'für eine Soundscape, Audio für einen Einzelklang, MA3 für einen Befehl ans Lichtpult.',
              style: const TextStyle(color: ScColors.textSecondary)));
    }
    if (shown.isEmpty) {
      return const Center(
          child: Text('Kein Cue passt zur Suche.',
              style: TextStyle(color: ScColors.textSecondary)));
    }
    final bars = _wide && width >= 620 ? cueBars(l) : null;
    final span = bars == null ? 0.0 : _span(bars.values);
    final right = _wide && !_locked ? _gutter : 12.0;
    final list = ReorderableListView.builder(
      scrollController: _scroll,
      buildDefaultDragHandles: false,
      itemCount: shown.length,
      itemExtent: _rowH,
      onReorder: _locked || !all ? (_, __) {} : _reorder,
      itemBuilder: (_, i) {
        final id = '${shown[i]['id']}';
        return _CueRow(
          key: ValueKey('cue:$id'),
          l: l,
          c: shown[i],
          index: i,
          selected: _set.contains(id),
          canPoint: _canPoint,
          // am Handy erst beim Sammeln, sonst zieht der Daumen beim Rollen
          canDrag: !_locked && all && (_wide || _collect),
          wide: _wide,
          bar: bars?[id],
          span: span,
          right: right,
          onTap: () => _tap(id),
          onLongPress: () {
            if (!_collect) setState(() => _collect = true);
            if (!_set.contains(id)) _toggle(id);
          },
        );
      },
    );
    if (!_wide) return list;
    return Column(children: [
      _Ruler(span: span, right: right),
      Expanded(child: list),
    ]);
  }

  /// Länge der Zeitspalte: so, dass die meisten Balken ganz hineinpassen, höchstens eine Minute
  static double _span(Iterable<CueBar> bars) {
    var end = 0.0;
    for (final b in bars) {
      if (b.len >= 0 && b.at + b.len > end) end = b.at + b.len;
    }
    return end <= 0
        ? 30
        : const [10.0, 20.0, 30.0, 60.0]
            .firstWhere((x) => x >= end, orElse: () => 60);
  }

  /// Liste oder Cart, nimmt gezogene Dateien an
  Widget _field(double width) => DropTarget(
        enable: !_locked && (ModalRoute.of(context)?.isCurrent ?? true),
        onDragEntered: (_) => setState(() => _dropping = true),
        onDragExited: (_) => setState(() => _dropping = false),
        onDragDone: (d) {
          setState(() => _dropping = false);
          _addFiles(d.files);
        },
        child: Stack(fit: StackFit.expand, children: [
          l.shown.cart
              ? Padding(
                  padding:
                      EdgeInsets.only(right: _wide && !_locked ? _gutter : 0),
                  child: CartGrid(l, l.shown, selected: _sel, onSelect: _tap,
                      onEmpty: (i) {
                    _cell = i;
                    _pickFiles();
                  }),
                )
              : _rows(width),
          if (_wide && !_locked)
            Positioned(
                right: 12,
                top: 36,
                bottom: 8,
                child: Align(alignment: Alignment.topRight, child: _tools())),
          if (_dropping)
            IgnorePointer(
              child: Container(
                margin: const EdgeInsets.all(6),
                alignment: Alignment.center,
                decoration: BoxDecoration(
                    color: ScColors.bg.withValues(alpha: 0.75),
                    borderRadius: BorderRadius.circular(14),
                    border: Border.all(color: ScColors.textPrimary, width: 2)),
                child: const Text('Loslassen: je Datei ein Cue',
                    style: TextStyle(fontSize: 18)),
              ),
            ),
        ]),
      );

  @override
  Widget build(BuildContext context) => LayoutBuilder(builder: (context, box) {
        _wide = box.maxWidth >= 820;
        return _wide ? _desk(box) : _phone(box);
      });

  Widget _desk(BoxConstraints box) {
    final one = _set.length == 1 ? l.cue(_sel) : null;
    _wavePanel = box.maxHeight >= 460 &&
        one != null &&
        '${one['src'] ?? ''}'.startsWith('file:') &&
        l.mediaOf('${one['src']}')?.still != true;
    const side = 330.0;
    final width = box.maxWidth - side;
    return Row(children: [
      SizedBox(
        width: side,
        child: Material(
            color: ScColors.surface,
            child: SizedBox.expand(child: _inspector())),
      ),
      Expanded(
        child: Column(children: [
          _toolbar(width),
          UploadBar(l),
          if (_collect) _collectBar(),
          Expanded(child: _field(width)),
          if (_wavePanel)
            Container(
              height: (box.maxHeight * 0.36).clamp(190.0, 300.0),
              color: ScColors.surface,
              child: WaveEditor(l, one!, key: ValueKey('wave:$_sel')),
            ),
        ]),
      ),
    ]);
  }

  Widget _phone(BoxConstraints box) {
    _wavePanel = false;
    final open = _sheet && _chosen.isNotEmpty;
    // beim Tippen oder quer gehört dem Blatt die ganze Höhe
    final typing = View.of(context).viewInsets.bottom > 0;
    final full = open && (typing || box.maxHeight < 420 || _part > 0.85);
    return PopScope(
      canPop: !open,
      onPopInvokedWithResult: (done, _) {
        if (!done) _closeSheet();
      },
      child: Column(children: [
        if (!full) ...[
          ListBar(l, edit: true),
          _toolbar(box.maxWidth),
          UploadBar(l),
          if (_collect) _collectBar(),
          Expanded(child: _field(box.maxWidth)),
        ],
        if (open)
          full
              ? Expanded(child: _sheetBox(box.maxHeight))
              : SizedBox(
                  height: box.maxHeight * _part,
                  child: _sheetBox(box.maxHeight)),
      ]),
    );
  }

  /// Blatt von unten: am Griff ziehen ändert die Höhe, Antippen wechselt zwischen halb und ganz
  Widget _sheetBox(double height) => Material(
        color: ScColors.surface,
        borderRadius: const BorderRadius.vertical(top: Radius.circular(24)),
        clipBehavior: Clip.antiAlias,
        child: Column(children: [
          SizedBox(
            height: 40,
            child: Row(children: [
              const SizedBox(width: 48),
              Expanded(
                child: Semantics(
                  button: true,
                  label: 'Blatt größer oder kleiner',
                  child: GestureDetector(
                    key: const Key('grip'),
                    behavior: HitTestBehavior.opaque,
                    onTap: () =>
                        setState(() => _part = _part > 0.85 ? _half : 1),
                    onVerticalDragUpdate: (d) => setState(() =>
                        _part = (_part - d.delta.dy / height).clamp(0.15, 1.0)),
                    onVerticalDragEnd: (_) {
                      if (_part < 0.35) return _closeSheet();
                      setState(() => _part = _part > 0.8 ? 1 : _half);
                    },
                    child: Center(
                      child: Container(
                          width: 40,
                          height: 4,
                          decoration: const ShapeDecoration(
                              color: ScColors.past, shape: StadiumBorder())),
                    ),
                  ),
                ),
              ),
              IconButton(
                  key: const Key('sheetClose'),
                  tooltip: 'Schließen',
                  icon: const Icon(Icons.close, size: 20),
                  onPressed: _closeSheet),
            ]),
          ),
          Expanded(child: _inspector(page: true)),
        ]),
      );
}

const _wNr = 46.0, _wInfo = 128.0, _wMarks = 40.0, _wDrag = 28.0;

/// Kopf der Liste mit der Zeitleiste ab GO
class _Ruler extends StatelessWidget {
  final double span, right;
  const _Ruler({required this.span, required this.right});
  @override
  Widget build(BuildContext context) {
    const st = TextStyle(color: ScColors.textDim, fontSize: 11.5);
    return Container(
      height: 28,
      decoration: const BoxDecoration(
          border: Border(bottom: BorderSide(color: ScColors.line))),
      child: Row(children: [
        const SizedBox(width: _wNr),
        const Expanded(
            flex: 5,
            child: Padding(
                padding: EdgeInsets.only(left: 62),
                child: Text('Cue', style: st))),
        const SizedBox(width: _wInfo, child: Text('Wirkung', style: st)),
        if (span > 0)
          Expanded(
              flex: 6,
              child: CustomPaint(
                  painter: _TicksPainter(span), child: const SizedBox.expand()))
        else
          const SizedBox(width: 70),
        SizedBox(width: _wMarks + _wDrag + right),
      ]),
    );
  }
}

class _TicksPainter extends CustomPainter {
  final double span;
  _TicksPainter(this.span);
  @override
  void paint(Canvas c, Size s) {
    final step = span <= 10
        ? 2
        : span <= 30
            ? 5
            : 10;
    final line = Paint()..color = ScColors.past;
    var free = 0.0;
    for (var t = 0; t < span; t += step) {
      final x = t / span * s.width;
      if (x < free) continue;
      c.drawLine(Offset(x, 10), Offset(x, s.height), line);
      final p = TextPainter(
          text: TextSpan(
              text: t == 0 ? 'GO' : '$t s',
              style: const TextStyle(
                  fontFamily: ScText.font,
                  color: ScColors.textDim,
                  fontSize: 11.5)),
          textDirection: TextDirection.ltr)
        ..layout();
      p.paint(c, Offset(x + 5, 8));
      free = x + p.width + 12;
      p.dispose();
    }
  }

  @override
  bool shouldRepaint(_TicksPainter o) => o.span != span;
}

/// Ein Balken: ab wann nach dem GO und wie lange. Was über den Rand läuft, endet dort offen (ohne Rundung).
class _BarPainter extends CustomPainter {
  final CueBar bar;
  final double span;
  final Color color;

  /// so weit ist der laufende Cue (s ab seinem Lauf); null = läuft nicht
  final double? el;
  _BarPainter(this.bar, this.span, this.color, this.el);

  @override
  void paint(Canvas c, Size s) {
    double x(double t) => t / span * s.width;
    void text(String t, double at, Color col) {
      final p = TextPainter(
          text: TextSpan(
              text: t,
              style: TextStyle(
                  fontFamily: ScText.font,
                  fontSize: 11.5,
                  color: col,
                  fontFeatures: const [FontFeature.tabularFigures()])),
          textDirection: TextDirection.ltr)
        ..layout();
      if (at + p.width <= s.width) {
        p.paint(c, Offset(at, (s.height - p.height) / 2));
      }
      p.dispose();
    }

    const h = 24.0;
    final y = (s.height - h) / 2, a = x(bar.at);
    // beginnt erst hinter dem Rand
    if (a >= s.width - 4) {
      return text('ab ${fmtLen(bar.at)}', s.width - 52, ScColors.textDim);
    }
    final open = bar.len < 0;
    final end = open ? double.infinity : x(bar.at + bar.len);
    final over = end > s.width;
    final b = over ? s.width : math.max(end, a + 5);
    const r = Radius.circular(6);
    final box = RRect.fromLTRBAndCorners(a, y, b, y + h,
        topLeft: r,
        bottomLeft: r,
        topRight: over ? Radius.zero : r,
        bottomRight: over ? Radius.zero : r);
    c.drawRRect(box, Paint()..color = color);
    final t = el;
    if (t != null) {
      final now = x(bar.at + t).clamp(a, b).toDouble();
      c.save();
      c.clipRRect(box);
      c.drawRect(
          Rect.fromLTRB(a, y, now, y + h), Paint()..color = Colors.black26);
      c.restore();
      c.drawRect(Rect.fromLTWH(now - 1, y - 3, 2, h + 6),
          Paint()..color = ScColors.active);
    }
    final label = open
        ? 'endlos'
        : bar.len == 0
            ? ''
            : fmtLen(bar.len);
    if (label.isEmpty) return;
    b - a > 48
        ? text(label, a + 8, const Color(0xFF161617))
        : text(label, b + 6, ScColors.textDim);
  }

  @override
  bool shouldRepaint(_BarPainter o) =>
      o.bar != bar || o.span != span || o.color != color || o.el != el;
}

/// Eine Zeile der Liste. Breit in einer Zeile mit Wirkung und Zeitbalken; am Handy höher, mit Notiz darunter und Zeit.
class _CueRow extends StatelessWidget {
  final StageLink l;
  final Map<String, dynamic> c;
  final int index;
  final bool selected, canPoint, canDrag, wide;
  final CueBar? bar;

  /// Länge der Zeitspalte in Sekunden (0 = keine) und Platz für die Palette
  final double span, right;
  final VoidCallback onTap, onLongPress;
  const _CueRow(
      {super.key,
      required this.l,
      required this.c,
      required this.index,
      required this.selected,
      required this.canPoint,
      required this.canDrag,
      required this.wide,
      required this.bar,
      required this.span,
      required this.right,
      required this.onTap,
      required this.onLongPress});

  @override
  Widget build(BuildContext context) {
    final id = c['id'] as String;
    final a = l.activeOf(id);
    final play = id == l.playhead;
    final notes = '${c['notes'] ?? ''}';
    final key = '${c['key'] ?? ''}';
    final trig = [c['trig'], c['tc'], c['wall']]
        .where((x) => x != null && '$x'.isNotEmpty)
        .join(' · ');
    final wait = a != null && (a.hold || a.state == 'pre');
    final cont = contOf(c);
    final bad = l.problemOf(id);
    final state = a != null
        ? (wait ? ScColors.warn : ScColors.active)
        : play
            ? ScColors.next
            : null;
    final bg = selected
        ? ScColors.selected
        : a != null
            ? (wait ? ScColors.warnBg : ScColors.activeBg)
            : play
                ? ScColors.nextBg
                : Colors.transparent;
    final mark = cueColor(l, c);
    final p = a == null ? null : progress(l, a);
    final strong = TextStyle(
        fontSize: wide ? 14.5 : 17,
        height: 1.2,
        fontWeight: c['type'] == 'group' ? FontWeight.w600 : FontWeight.w500);
    const soft = TextStyle(color: ScColors.textDim, fontSize: 13);
    return Opacity(
      opacity: l.armed(c) ? 1 : 0.45,
      child: Material(
        color: bg,
        child: InkWell(
          onTap: onTap,
          onLongPress: onLongPress,
          child: Container(
            decoration: const BoxDecoration(
                border: Border(bottom: BorderSide(color: ScColors.line))),
            child: Row(children: [
              // läuft grün, wartet gelb, als Nächstes blau
              Container(
                  width: wide ? 4 : 6,
                  height: wide ? 28 : double.infinity,
                  margin: EdgeInsets.only(left: wide ? 6 : 0),
                  decoration: BoxDecoration(
                      color: state,
                      borderRadius: BorderRadius.circular(wide ? 2 : 0))),
              // Nummer antippen setzt den Zeiger auf diesen Cue
              Tooltip(
                message: canPoint && !play ? 'Zeiger hierher' : '',
                child: InkResponse(
                  key: Key('ph:$id'),
                  radius: 22,
                  onTap: canPoint ? () => l.send('/show/playhead', [id]) : null,
                  child: Container(
                    width: wide ? _wNr - 10 : 40,
                    height: double.infinity,
                    alignment: Alignment.centerRight,
                    child: Text('${c['number']}',
                        maxLines: 1,
                        style: ScText.number.copyWith(
                            fontSize: wide ? 13.5 : 18,
                            fontWeight:
                                wide ? FontWeight.w400 : FontWeight.w600,
                            color: play
                                ? ScColors.nextText
                                : wide
                                    ? ScColors.textDim
                                    : ScColors.textPrimary)),
                  ),
                ),
              ),
              Expanded(
                flex: 5,
                child: Row(children: [
                  SizedBox(width: 12.0 + l.parents(c).length.clamp(0, 5) * 16),
                  FoldMark(l, c),
                  if (mark != null)
                    Container(
                        width: 4,
                        height: 20,
                        margin: const EdgeInsets.only(right: 8),
                        decoration: BoxDecoration(
                            color: mark,
                            borderRadius: BorderRadius.circular(2))),
                  if (wide) ...[
                    CueIcon(typeOf(c)),
                    const SizedBox(width: 12),
                  ],
                  Expanded(
                    child: wide
                        ? Text.rich(
                            TextSpan(children: [
                              TextSpan(text: cueName(c), style: strong),
                              if (notes.isNotEmpty)
                                TextSpan(
                                    text: '    ${notes.replaceAll('\n', ' ')}',
                                    style: soft),
                            ]),
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis)
                        : Column(
                            mainAxisAlignment: MainAxisAlignment.center,
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                                Text(cueName(c),
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: strong),
                                if (notes.isNotEmpty)
                                  Text(notes,
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                      style: soft),
                              ]),
                  ),
                  if (c['flag'] == true)
                    const Tooltip(
                        message: 'Merker',
                        child: Icon(Icons.flag,
                            size: 16, color: ScColors.textPrimary)),
                  if (key.isNotEmpty)
                    Padding(
                        padding: const EdgeInsets.only(left: 6),
                        child:
                            Tooltip(message: 'Taste $key', child: KeyCap(key))),
                  if (bad != null)
                    Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 6),
                      child: Tooltip(
                          message: bad.text,
                          child: Icon(Icons.warning_amber_rounded,
                              size: 18,
                              color:
                                  bad.isErr ? ScColors.error : ScColors.warn)),
                    ),
                ]),
              ),
              if (wide)
                SizedBox(
                  width: _wInfo,
                  child: Padding(
                    padding: const EdgeInsets.only(right: 10),
                    child: Text(bad?.text ?? cueShort(l, c),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                            color: bad == null
                                ? ScColors.textSecondary
                                : bad.isErr
                                    ? ScColors.error
                                    : ScColors.warn,
                            fontSize: 13)),
                  ),
                ),
              if (wide && span > 0)
                Expanded(
                  flex: 6,
                  child: bar == null
                      ? const SizedBox()
                      : CustomPaint(
                          painter: _BarPainter(bar!, span, typeOf(c).col,
                              p == null || p.pre ? null : p.el),
                          child: const SizedBox.expand()),
                )
              else
                SizedBox(
                  width: wide ? 70 : 88,
                  child: Text(a != null ? runText(l, a) : plannedText(l, c),
                      maxLines: 1,
                      textAlign: TextAlign.right,
                      style: ScText.numberSmall.copyWith(
                          fontSize: wide ? 13 : 15,
                          color: a == null
                              ? ScColors.textDim
                              : wait
                                  ? ScColors.warn
                                  : ScColors.activeText)),
                ),
              SizedBox(
                width: _wMarks,
                child:
                    Row(mainAxisAlignment: MainAxisAlignment.center, children: [
                  if (cont != null)
                    Tooltip(
                        message: cont.$2,
                        child: Icon(cont.$1,
                            size: 15, color: ScColors.textSecondary)),
                  if (trig.isNotEmpty)
                    Tooltip(
                        message: 'Auslöser: $trig',
                        child: const Icon(Icons.bolt,
                            size: 15, color: ScColors.textSecondary)),
                ]),
              ),
              if (canDrag)
                ReorderableDragStartListener(
                  index: index,
                  child: SizedBox(
                    width: wide ? _wDrag : 44,
                    height: double.infinity,
                    child: const Icon(Icons.drag_handle,
                        size: 18, color: ScColors.textDim),
                  ),
                )
              else if (wide)
                const SizedBox(width: _wDrag),
              if (wide) SizedBox(width: right),
            ]),
          ),
        ),
      ),
    );
  }
}
