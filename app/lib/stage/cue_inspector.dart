// Cue-Inspektor: Eigenschaften eines Cues oder mehrerer zugleich, in Reitern.
import 'dart:convert';

import 'package:material_ui/material_ui.dart';

import '../showcontrol/ui/design_system/sc_colors.dart';
import 'cue_text.dart';
import 'fields.dart';
import 'pic_editor.dart';
import 'pic_picker.dart';
import 'pills.dart';
import 'media.dart';
import 'sound_picker.dart';
import 'stage_link.dart';
import 'video.dart';
import 'wave_editor.dart';

/// Lautheit, auf die „Angleichen“ zielt, wenn die Show nichts anderes sagt (EBU R128)
const defaultLufs = -23.0;

/// Cue aus einer Liste mit Suche wählen; Rückgabe: Kennung, '' = [none], null = abgebrochen
Future<String?> pickCue(BuildContext context, StageLink l,
    {String current = '',
    String? none,
    bool Function(Map<String, dynamic>)? where}) {
  final opts = [
    for (final c in l.cues)
      if (where == null || where(c)) c
  ];
  var q = '';
  return showDialog<String>(
    context: context,
    builder: (d) => Dialog(
      insetPadding: const EdgeInsets.all(16),
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 480, maxHeight: 620),
        child: StatefulBuilder(builder: (d, set) {
          final hit = [
            for (final c in opts)
              if (q.isEmpty ||
                  '${cueTitle(c)} ${c['notes'] ?? ''}'
                      .toLowerCase()
                      .contains(q.toLowerCase()))
                c
          ];
          return Column(mainAxisSize: MainAxisSize.min, children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 16, 16, 8),
              child: TextField(
                  key: const Key('cuePickQuery'),
                  autofocus: true,
                  decoration: const InputDecoration(
                      hintText: 'Nummer oder Name',
                      prefixIcon: Icon(Icons.search, size: 20)),
                  onChanged: (v) => set(() => q = v),
                  onSubmitted: (v) {
                    // genaue Nummer geht vor
                    final c = hit.where((c) => '${c['number']}' == v.trim());
                    if (c.isNotEmpty) {
                      Navigator.pop(d, '${c.first['id']}');
                    } else if (hit.length == 1) {
                      Navigator.pop(d, '${hit.first['id']}');
                    }
                  }),
            ),
            Flexible(
              child: ListView(shrinkWrap: true, children: [
                if (none != null && q.isEmpty)
                  ListTile(
                      dense: true,
                      title: Text(none),
                      selected: current.isEmpty,
                      onTap: () => Navigator.pop(d, '')),
                for (final c in hit)
                  ListTile(
                      key: Key('cuePick:${c['id']}'),
                      dense: true,
                      selected: c['id'] == current,
                      selectedTileColor: ScColors.selected,
                      selectedColor: ScColors.textPrimary,
                      leading: CueIcon(typeOf(c)),
                      title: Text(cueTitle(c), overflow: TextOverflow.ellipsis),
                      onTap: () => Navigator.pop(d, '${c['id']}')),
              ]),
            ),
            Align(
              alignment: Alignment.centerRight,
              child: Padding(
                padding: const EdgeInsets.all(8),
                child: TextButton(
                    onPressed: () => Navigator.pop(d),
                    child: const Text('Abbrechen')),
              ),
            ),
          ]);
        }),
      ),
    ),
  );
}

/// Pegel so setzen, dass alle Dateien gleich laut klingen; ein Rückgängig-Schritt
void matchLoudness(
    StageLink l, List<Map<String, dynamic>> cues, double target) {
  final ops = [
    for (final c in cues)
      if (l.mediaOf('${c['src']}')?.lufs case final lufs?)
        {
          'op': 'set',
          'id': c['id'],
          'patch': {
            'gain':
                ((target - lufs).clamp(-60.0, 12.0) * 10).roundToDouble() / 10
          }
        }
  ];
  if (ops.isEmpty) return;
  l.op({
    'op': 'batch',
    'ops': [
      if (target != num0(l.settings['lufs'], defaultLufs))
        {
          'op': 'settings',
          'patch': {'lufs': target}
        },
      ...ops
    ]
  });
}

Future<void> askLoudness(
    BuildContext context, StageLink l, List<Map<String, dynamic>> cues) async {
  final f = TextEditingController(
      text: numText(num0(l.settings['lufs'], defaultLufs)));
  final r = await showDialog<String>(
    context: context,
    builder: (d) => AlertDialog(
      title: const Text('Lautheit angleichen'),
      content: SizedBox(
        width: 340,
        child: Column(mainAxisSize: MainAxisSize.min, children: [
          TextField(
              key: const Key('lufs'),
              controller: f,
              autofocus: true,
              onSubmitted: (v) => Navigator.pop(d, v),
              decoration: const InputDecoration(
                  labelText: 'Ziel (LUFS)', suffixText: 'LUFS')),
          const StageNote(
              'Setzt den Pegel jedes Cues so, dass seine Datei im Mittel so laut klingt wie das Ziel. '
              'Höher als +12 dB geht nicht.'),
        ]),
      ),
      actions: [
        TextButton(
            onPressed: () => Navigator.pop(d), child: const Text('Abbrechen')),
        FilledButton(
            key: const Key('lufsOk'),
            onPressed: () => Navigator.pop(d, f.text),
            child: const Text('Angleichen')),
      ],
    ),
  );
  final x =
      double.tryParse((r ?? '').replaceAll(',', '.').replaceAll('−', '-'));
  if (x != null) matchLoudness(l, cues, x.clamp(-60.0, 0.0).toDouble());
}

class CueInspector extends StatefulWidget {
  final StageLink l;

  /// gewählte Cues; bei mehreren gilt jede Eingabe für alle
  final List<Map<String, dynamic>> cs;

  final VoidCallback onDelete, onDuplicate;

  /// Wellenform hier zeigen (am Handy; am Bedienplatz steht sie unter der Liste)
  final bool wave;

  /// Kanalzug mit Fader unten zeigen, wenn der Cue klingt und Platz ist (Bedienplatz)
  final bool strip;
  const CueInspector(this.l, this.cs,
      {super.key,
      required this.onDelete,
      required this.onDuplicate,
      this.wave = false,
      this.strip = false});
  @override
  State<CueInspector> createState() => _CueInspectorState();
}

enum _Tab { cue, pic, trig, time, level }

const _tabNames = {
  _Tab.cue: 'Cue',
  _Tab.pic: 'Bild',
  _Tab.trig: 'Auslöser',
  _Tab.time: 'Zeit',
  _Tab.level: 'Pegel'
};

class _CueInspectorState extends State<CueInspector> {
  /// zuletzt offener Reiter, gilt auch für den nächsten Cue
  static _Tab _last = _Tab.cue;

  StageLink get l => widget.l;
  List<Map<String, dynamic>> get cs => widget.cs;
  Map<String, dynamic> get c => cs.first;
  bool get many => cs.length > 1;
  String get id => '${c['id']}';
  List<String> get ids => [for (final x in cs) '${x['id']}'];
  String get type => '${c['type']}';
  bool get oneType => cs.every((x) => x['type'] == c['type']);

  /// lauter Cues mit einer Datei, die Zeit verbraucht (Ton oder Film)
  bool get isFile =>
      (type == 'audio' || type == 'video') &&
      cs.every((x) => '${x['src']}'.startsWith('file:') && !_still(x));
  bool _still(Map<String, dynamic> x) =>
      l.mediaOf('${x['src']}')?.still ??
      stillTypes.contains('${x['src']}'.split('.').last.toLowerCase());

  /// hat etwas, das klingt?
  bool get _sounds =>
      isFile &&
      (type == 'audio' ||
          cs.any((x) => l.mediaOf('${x['src']}')?.sound ?? true));

  // -------------------------------------------------------------- Werte
  /// Wert als Text; [def] steht für ein fehlendes Zusatzfeld
  String _of(Map<String, dynamic> x, String k, Object? def) =>
      '${x[k] ?? def ?? ''}';

  /// haben die gewählten Cues hier verschiedene Werte?
  bool _mixed(String k, [Object? def]) {
    final v = _of(c, k, def);
    return cs.any((x) => _of(x, k, def) != v);
  }

  String _s(String k, [Object? def]) => _of(c, k, def);
  void _set(Map<String, Object?> patch) => l.setCues(ids, patch);
  static const _diff = 'verschieden';

  Widget _txt(String k, String label, {String? hint, int lines = 1}) {
    final mix = _mixed(k);
    return StageRow(
        label,
        StageField(
            key: Key('f:$k'),
            value: mix ? '' : _s(k),
            hint: mix ? _diff : hint,
            lines: lines,
            onCommit: (v) => _set({k: v})));
  }

  Widget _num(String k, String label, {String unit = '', double def = 0}) {
    final mix = _mixed(k, def);
    final v = num0(c[k], def);
    return StageRow(
        unit.isEmpty ? label : '$label ($unit)',
        StageField(
            key: Key('f:$k'),
            value: mix ? '' : _plain(v),
            hint: mix ? _diff : null,
            number: true,
            onCommit: (t) {
              final x = double.tryParse(
                  t.trim().replaceAll(',', '.').replaceAll('−', '-'));
              if (x != null || t.trim().isEmpty) _set({k: x ?? def});
            }));
  }

  /// Zahl mit Komma, ohne Rundung des gespeicherten Werts
  static String _plain(double v) =>
      v == v.roundToDouble() ? '${v.toInt()}' : '$v'.replaceFirst('.', ',');

  Widget _time(String k, String label, {String? hint, String? zero}) {
    final mix = _mixed(k, 0);
    final v = num0(c[k]);
    return StageRow(
        label,
        StageField(
            key: Key('f:$k'),
            value: mix || (zero != null && v == 0) ? '' : timeField(v),
            hint: mix ? _diff : zero ?? hint,
            onCommit: (t) {
              final x = parseTime(t);
              if (x != null) _set({k: x});
            }));
  }

  Widget _sel(String k, String label, List<(String, String)> options,
      {String def = ''}) {
    final mix = _mixed(k, def);
    return StageRow(
        label,
        StageSelect(
            key: Key('f:$k'),
            value: mix ? '\u0000' : _s(k, def),
            options: [if (mix) ('\u0000', _diff), ...options],
            onChanged: (v) {
              if (v != '\u0000') _set({k: v});
            }));
  }

  Widget _chk(String k, String label, {bool def = false}) {
    final mix = _mixed(k, def);
    return CheckboxListTile(
      key: Key('f:$k'),
      contentPadding: EdgeInsets.zero,
      dense: true,
      controlAffinity: ListTileControlAffinity.leading,
      title: Text(label),
      tristate: mix,
      value: mix ? null : (c[k] ?? def) == true,
      onChanged: (v) => _set({k: mix ? true : v == true}),
    );
  }

  Widget _cue(String k, String label,
      {String none = '– wählen –',
      bool must = true,
      bool Function(Map<String, dynamic>)? where}) {
    final mix = _mixed(k);
    final v = _s(k);
    final t = l.cue(v);
    return StageRow(
      label,
      _Pick(
        key: Key('f:$k'),
        icon: Icons.ads_click,
        text: mix
            ? _diff
            : v.isEmpty
                ? none
                : t == null
                    ? 'gibt es nicht mehr'
                    : cueTitle(t),
        color: v.isNotEmpty && t == null
            ? ScColors.warn
            : v.isEmpty || mix
                ? ScColors.textSecondary
                : null,
        onTap: () async {
          final r = await pickCue(context, l,
              current: v,
              none: must ? null : none,
              where: (x) => !ids.contains(x['id']) && (where?.call(x) ?? true));
          if (r != null && r != v) _set({k: r});
        },
      ),
    );
  }

  Widget _colors(String k, String label) => StageRow(
        label,
        Wrap(spacing: 8, runSpacing: 6, children: [
          for (final col in const [
            '', '#e2574c', '#e0a63a', '#5cc46a', //
            '#3fb0a0', '#4f8fd8', '#b98cf0', '#d85a9a'
          ])
            InkWell(
              key: Key(k == 'color' ? 'col:$col' : '$k:$col'),
              onTap: () => _set({k: col}),
              child: Container(
                width: 26,
                height: 26,
                alignment: Alignment.center,
                decoration: BoxDecoration(
                  color: parseColor(col) ?? Colors.transparent,
                  borderRadius: BorderRadius.circular(6),
                  border: Border.all(
                      width: !_mixed(k) && _s(k) == col ? 2 : 1,
                      color: !_mixed(k) && _s(k) == col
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
      );

  List<(String, String)> get _patchOpts => [
        ('', '– Ziel wählen –'),
        for (final p in l.patches)
          ('${p['id']}', '${p['name']} (${p['host']}:${p['port']})')
      ];

  // -------------------------------------------------------------- je Art
  List<Widget> _typeForm() {
    switch (type) {
      case 'audio':
        return [
          if (!many)
            StageRow('Klang',
                _SoundField(l, id, _s('src'), key: const Key('f:src'))),
          _gain(),
          _num('fadeIn', 'Einblenden', unit: 's', def: 0.05),
          if (!isFile) ...[
            _num('x', 'Ort quer', unit: 'm'),
            _num('y', 'Ort Tiefe', unit: 'm', def: -4),
            _num('width', 'Breite', unit: 'm'),
            const StageNote(
                'Ort: quer 0 = Mitte, Tiefe 0 = Bühnenkante, Publikum positiv. Breite 0 = Punktquelle. '
                'Solange der Cue läuft, steht er auch auf der Bühne und lässt sich dort ziehen.'),
          ],
        ];
      case 'video':
        return _videoForm();
      case 'scene':
        return [
          _sel('scene', 'Szene',
              [('', '– wählen –'), for (final s in l.scenes) (s, s)]),
          _num('fade', 'Überblenden', unit: 's'),
        ];
      case 'fade':
        final rel = c['rel'] == true;
        return [
          _cue('target', 'Ziel-Cue',
              none: '–',
              must: false,
              where: (x) =>
                  const ['audio', 'video', 'group'].contains(x['type'])),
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
          if (c['only'] != 'pic')
            _num('gain', rel ? 'ändern um' : 'auf', unit: 'dB', def: -60),
          _num('time', 'in', unit: 's', def: 5),
          _sel('curve', 'Verlauf', const [
            ('s', 'sanft an und ab (S)'),
            ('lin', 'gleichmäßig'),
            ('auf', 'schnell los, sanft an'),
            ('ab', 'sanft los, schnell an'),
            ('', 'wie früher (weich nachziehend)'),
          ]),
          _chk('rel', 'Pegel ändern statt auf festen Wert'),
          _chk('stop', 'danach anhalten / entfernen', def: true),
          if (c['only'] != 'pic')
            _num('rate', 'Tempo auf', unit: '×, 0 = gleich'),
          ..._fadePic(),
          const StageNote('Eine Gruppe als Ziel blendet alle Klänge darin. '
              'Ein Objekt der Szene hat Vorrang vor dem Ziel-Cue. Das Tempo ändert sich nur bei Audio-Dateien.'),
        ];
      case 'stop':
        return [
          _cue('target', 'Ziel-Cue', none: 'alle laufenden Cues', must: false),
          _num('time', 'Ausblenden', unit: 's', def: 2),
        ];
      case 'pause':
        return [
          _cue('target', 'Ziel-Cue', none: 'alle laufenden Cues', must: false),
          const StageNote(
              'Noch einmal ausgelöst läuft der Ziel-Cue an derselben Stelle weiter.'),
        ];
      case 'load':
        return [
          _cue('target', 'Ziel-Cue'),
          _time('at', 'ab Stelle', zero: 'Anfang'),
          const StageNote(
              'Der Ziel-Cue startet beim nächsten Auslösen an dieser Stelle; läuft er schon, springt er dorthin. '
              'Mit Minus vom Ende gezählt: -10 = zehn Sekunden vor Schluss.'),
        ];
      case 'devamp':
        return [
          _cue('target', 'Ziel-Cue',
              where: (x) => '${x['src']}'.startsWith('file:')),
          _chk('whole', 'die Schleife der ganzen Datei (statt des Abschnitts)'),
          _chk('next', 'am Ende des Abschnitts den nächsten Cue starten'),
          _chk('halt', 'am Ende des Abschnitts anhalten'),
        ];
      case 'reset':
        return [
          _cue('target', 'Ziel-Cue', none: 'ganze Show', must: false),
          const StageNote(
              'Hält das Ziel an und vergisst, was dieser Lauf geändert hat: geladene Stelle, scharf/unscharf, neue Ziele.'),
        ];
      case 'arm':
      case 'disarm':
        return [
          _cue('target', 'Ziel-Cue'),
          const StageNote(
              'Gilt nur, bis die Show neu geöffnet oder zurückgesetzt wird. Die Cue-Liste selbst bleibt, wie sie ist.'),
        ];
      case 'target':
        return [
          _cue('target', 'Cue'),
          _cue('to', 'zielt jetzt auf'),
          const StageNote(
              'Gilt nur, bis die Show neu geöffnet oder zurückgesetzt wird.'),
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
        final list = c['mode'] == 'playlist';
        return [
          _sel('mode', 'Beim GO', const [
            ('all', 'alle Cues darin zugleich'),
            ('first', 'ersten Cue, Rest der Reihe nach mit GO'),
            ('playlist', 'Playlist: einer nach dem anderen von selbst'),
            ('random', 'zufällig einen, erst alle, dann wieder von vorn'),
            ('one', 'nur den ersten Cue'),
          ]),
          if (list || c['mode'] == 'random')
            const StageNote('Titel kommen als Cues in die Gruppe.'),
          if (list) ...[
            _num('xfade', 'Überblenden', unit: 's'),
            _chk('shuffle', 'gemischt'),
            _chk('loop', 'am Ende von vorn'),
          ],
          const StageNote(
              'Cues kommen durch Ziehen in die Gruppe, über „Gruppe“ unter Ablauf oder gewählt mit Strg+G.'),
        ];
      case 'start':
      case 'goto':
        return [_cue('target', 'Ziel-Cue')];
    }
    return const [
      StageNote(
          'Dieser Cue hat keine Wirkung – er steht als Hinweis in der Liste.')
    ];
  }

  // -------------------------------------------------------------- Bild
  /// Wert in einem der Sammelfelder (`pic`, `style`); null oder Vorgabe nimmt ihn heraus
  void _setIn(String field, String key, Object? v) {
    Map<String, Object?> put(Map<String, dynamic> x) {
      final m = <String, Object?>{
        ...?(x[field] as Map?)?.cast<String, Object?>()
      };
      v == null ? m.remove(key) : m[key] = v;
      return {field: m};
    }

    if (cs.length == 1) return l.setCue(id, put(c));
    l.op({
      'op': 'batch',
      'ops': [
        for (final x in cs) {'op': 'set', 'id': x['id'], 'patch': put(x)}
      ]
    });
  }

  Object? _in(Map<String, dynamic> x, String field, String key) =>
      (x[field] as Map?)?[key];

  /// Zahl in einem Sammelfeld, angezeigt mal [k]. [def] null = leer heißt „bleibt“
  Widget _numIn(String field, String key, String label,
      {double k = 1, double? def, String unit = '', double? min}) {
    final v = _in(c, field, key) ?? def;
    final mix = cs.any((x) => (_in(x, field, key) ?? def) != v);
    return StageRow(
        unit.isEmpty ? label : '$label ($unit)',
        StageField(
            key: Key('f:$field.$key'),
            value: mix || v == null ? '' : numText(num0(v) * k),
            hint: mix
                ? _diff
                : def == null
                    ? 'bleibt'
                    : null,
            number: true,
            onCommit: (t) {
              if (t.trim().isEmpty) return _setIn(field, key, null);
              final x = double.tryParse(
                  t.trim().replaceAll(',', '.').replaceAll('−', '-'));
              if (x == null) return;
              var n = x / k;
              if (min != null && n < min) n = min;
              _setIn(field, key, n == def ? null : n);
            }));
  }

  Widget _picNum(String k, {bool fade = false}) {
    final (name, def, f, unit) = picKeys[k]!;
    return _numIn('pic', k, name,
        k: f,
        def: fade ? null : def,
        unit: unit,
        min: const ['x', 'y', 'rot', 'hue'].contains(k) || c['rel'] == true
            ? null
            : 0);
  }

  Widget _onIn(String field, String key, String label) => _chk2(
      'f:$field.$key',
      label,
      _in(c, field, key) == true,
      (on) => _setIn(field, key, on ? true : null));

  Widget _colorIn(String key, String label, {String none = 'keiner'}) =>
      StageRow(
          label,
          ColorField(
              key: Key('f:style.$key'),
              value: '${_in(c, 'style', key) ?? ''}',
              none: none,
              onCommit: (v) => _setIn('style', key, v.isEmpty ? null : v)));

  List<Widget> _videoForm() {
    final kind = picKind(c['src']);
    final one = cs.every((x) => picKind(x['src']) == kind);
    final src = _s('src');
    final rest = src.contains(':') ? src.substring(src.indexOf(':') + 1) : '';
    final cams = [
      for (final p in l.players)
        for (final x in (p['cams'] as List?) ?? const [])
          ('${x['id']}', '${x['name']} (${p['name']})')
    ];
    return [
      if (!many) ...[
        StageRow(
            'Quelle',
            StageSelect(
                key: const Key('f:kind'),
                value: kind,
                options: picKinds,
                onChanged: (k) => _set({
                      'src': switch (k) {
                        'file' => '',
                        'text' => 'text',
                        'cam' => 'cam:${cams.firstOrNull?.$1 ?? ''}',
                        'url' => 'url:',
                        _ => 'color:#000000'
                      }
                    }))),
        switch (kind) {
          'file' => StageRow(
              'Datei',
              _Pick(
                  key: const Key('f:src'),
                  icon: Icons.movie_outlined,
                  text: rest.isEmpty
                      ? 'wählen …'
                      : l.mediaOf(src) == null
                          ? '$rest (nicht da)'
                          : rest,
                  color: rest.isEmpty
                      ? ScColors.textSecondary
                      : l.mediaOf(src) == null
                          ? ScColors.warn
                          : null,
                  onTap: () async {
                    final s = await pickPicture(context, l, src);
                    if (s != null && s != src) {
                      _set(swapSound(l, src, s)..remove('route'));
                    }
                  })),
          'text' =>
            _txt('text', 'Text', hint: 'Übertitel, Ort, Pause …', lines: 3),
          'cam' => StageRow(
              'Kamera',
              StageSelect(
                  key: const Key('f:src'),
                  value: rest.split('?').first,
                  options: [('', '– wählen –'), ...cams],
                  onChanged: (v) => _set({
                        'src':
                            'cam:$v${rest.contains('?') ? '?${rest.split('?').last}' : ''}'
                      }))),
          'url' => StageRow(
              'Adresse',
              StageField(
                  key: const Key('f:src'),
                  value: rest,
                  hint: 'rtsp://… oder srt://…',
                  onCommit: (v) => _set({'src': 'url:${v.trim()}'}))),
          _ => StageRow(
              'Farbe',
              ColorField(
                  key: const Key('f:src'),
                  value: rest,
                  onCommit: (v) => _set({'src': 'color:$v'}))),
        },
        if (kind == 'cam') ...[
          StageRow(
              'Bildgröße',
              StageField(
                  key: const Key('f:camsize'),
                  value: rest.contains('?') ? rest.split('?').last : '',
                  hint: 'von selbst, sonst 1280x720@30',
                  onCommit: (v) => _set({
                        'src':
                            'cam:${rest.split('?').first}${v.trim().isEmpty ? '' : '?${v.trim()}'}'
                      }))),
          if (cams.isEmpty)
            const StageNote(
                'Es ist kein Bildrechner mit einer Kamera verbunden.'),
        ],
      ],
      if (one && kind == 'text') ...[
        _numIn('style', 'size', 'Schriftgröße',
            k: 100, def: 0.1, unit: '%', min: 0.005),
        StageRow(
            'Schrift',
            StageSelect(
                key: const Key('f:style.font'),
                value: '${_in(c, 'style', 'font') ?? ''}',
                options: [('', 'Standard'), for (final f in l.fonts) (f, f)],
                onChanged: (v) =>
                    _setIn('style', 'font', v.isEmpty ? null : v))),
        StageRow(
            'Ausrichtung',
            StageSelect(
                key: const Key('f:style.align'),
                value: '${_in(c, 'style', 'align') ?? ''}',
                options: const [
                  ('', 'mittig'),
                  ('left', 'links'),
                  ('right', 'rechts')
                ],
                onChanged: (v) =>
                    _setIn('style', 'align', v.isEmpty ? null : v))),
        Row(children: [
          Expanded(child: _onIn('style', 'bold', 'fett')),
          Expanded(child: _onIn('style', 'italic', 'kursiv')),
        ]),
        _colorIn('color', 'Schriftfarbe', none: 'weiß'),
        _colorIn('back', 'Hintergrund'),
        _numIn('style', 'outline', 'Umriss', k: 100, def: 0, unit: '%', min: 0),
        if (num0(_in(c, 'style', 'outline')) > 0)
          _colorIn('outlineColor', 'Umrissfarbe', none: 'schwarz'),
        _numIn('style', 'shadow', 'Schatten',
            k: 100, def: 0, unit: '%', min: 0),
        _numIn('style', 'width', 'Spaltenbreite',
            k: 100, def: 0.9, unit: '%', min: 0.02),
        _numIn('style', 'line', 'Zeilenabstand', def: 1.2, min: 0.5),
        const StageNote(
            'Schriftgröße in Teilen der Leinwandhöhe, Spaltenbreite in Teilen der Breite.'),
      ],
      if (_sounds) _gain(),
      _num('fadeIn', 'Einblenden', unit: 's'),
      _num('fadeOut', 'Ausblenden am Ende', unit: 's'),
      if (isFile)
        _chk('hold', 'am Ende auf dem letzten Bild stehen bleiben')
      else ...[
        _time('dur', 'Standzeit', zero: 'bis zum Stopp'),
      ],
    ];
  }

  List<Widget> _picTab() {
    final crop = cropOf(c);
    final kinds = {for (final x in cs) picKind(x['src'])};
    final fit = !kinds.contains('text') && !kinds.contains('color');
    final stage = _s('stage');
    return [
      if (!many)
        PicEditor(l, c)
      else
        const StageNote('Eingaben gelten für alle gewählten Cues.'),
      if (l.stages.length > 1 || stage.isNotEmpty)
        _sel('stage', 'Leinwand', [
          ('', '${l.stages.first.name} (erste)'),
          for (final s in l.stages.skip(stage == l.stages.first.id ? 0 : 1))
            (s.id, s.name)
        ]),
      _num('layer', 'Ebene'),
      if (fit) _sel('fit', 'Anpassen', picFits),
      _sel('blend', 'Mischen', const [
        ('', 'darüberlegen'),
        ('add', 'addieren (Licht auf Licht)'),
        ('screen', 'aufhellen'),
        ('multiply', 'abdunkeln'),
      ]),
      const StageNote('Höhere Ebenen liegen vorn.'),
      const StageHead('Lage'),
      for (final k in const ['x', 'y', 'scale', 'rot']) _picNum(k),
      const StageNote(
          'In Teilen der Leinwand, ab Mitte; hoch zählt nach unten. Doppelklick auf das Bild setzt die Lage zurück.'),
      const StageHead('Aussehen'),
      for (final k in const ['opacity', 'bright', 'contrast', 'sat', 'hue'])
        _picNum(k),
      if (fit) ...[
        const StageHead('Beschneiden'),
        for (final (i, n) in const ['links', 'oben', 'rechts', 'unten'].indexed)
          StageRow(
              '$n (%)',
              StageField(
                  key: Key('f:crop:$i'),
                  value: _mixed('crop') ? '' : numText(crop[i] * 100),
                  hint: _mixed('crop') ? _diff : null,
                  number: true,
                  onCommit: (t) {
                    final x = double.tryParse(t.trim().replaceAll(',', '.'));
                    if (x == null) return;
                    final v = [...crop];
                    v[i] = (x / 100).clamp(0.0, 0.95).toDouble();
                    _set({'crop': v.every((e) => e == 0) ? <Object>[] : v});
                  })),
      ],
    ];
  }

  /// Bildwerte eines Fades; leer = bleibt, wie es ist
  List<Widget> _fadePic() {
    final t = l.cue(_s('target'));
    final have = cs.any((x) => (x['pic'] as Map?)?.isNotEmpty == true);
    if (!have &&
        c['only'] != 'pic' &&
        t?['type'] != 'video' &&
        t?['type'] != 'group') {
      return const [];
    }
    return [
      const StageHead('Bild fährt'),
      _chk2('f:only', 'nur das Bild, der Ton bleibt', c['only'] == 'pic',
          (on) => _set({'only': on ? 'pic' : ''})),
      for (final k in picKeys.keys) _picNum(k, fade: true),
    ];
  }

  /// steht der Pegel schon im Kanalzug?
  bool _strip = false;

  Widget _gain() => _strip ? const SizedBox.shrink() : _gainRow();
  Widget _gainRow() => StageRow(
      'Pegel',
      DbBar(
          key: const Key('f:gain'),
          value: num0(c['gain']),
          mixed: _mixed('gain') ? _diff : null,
          onLive: many || l.activeOf(id) == null
              ? null
              : (v) => l.send('/obj/cue_$id/gain', [v, 0.05]),
          onCommit: (v) => _set({'gain': v})));

  // -------------------------------------------------------------- Reiter
  List<Widget> _cueTab() => [
        if (!many) ...[
          _txt('number', 'Nr.'),
          _txt('name', 'Name', hint: cueName({...c, 'name': ''})),
          _txt('notes', 'Notiz',
              hint: 'Stichwort, Hinweis für die Inspizienz', lines: 2),
        ],
        if (oneType) ...[StageHead(typeOf(c).name), ..._typeForm()],
        const StageHead('Ablauf'),
        _num('pre', 'Vorlauf', unit: 's'),
        _sel('cont', 'Danach', const [
          ('none', 'wartet auf GO'),
          ('continue', 'nächster Cue startet mit'),
          ('follow', 'nächster folgt, wenn dieser fertig ist')
        ]),
        if (cs.any((x) => x['cont'] != 'none' && x['cont'] != null) ||
            cs.any((x) => num0(x['post']) > 0))
          _num('post', 'Nachlauf', unit: 's'),
        _sel('group', 'Gruppe', [
          ('', '–'),
          for (final x in l.cues)
            if (x['type'] == 'group' &&
                !ids.contains(x['id']) &&
                !cs.any((k) => l.inside(x, '${k['id']}')))
              ('${x['id']}', cueTitle(x))
        ]),
        _chk('armed', 'scharf (sonst ohne Wirkung)', def: true),
        if (cs.any((x) => x['armed'] == false))
          _chk('skip', 'unscharf ganz übergehen, der nächste rückt nach'),
        const StageHead('Kennzeichen'),
        _colors('color', 'Farbe'),
        _colors('color2', 'schon gelaufen'),
        _chk('flag', 'Merker (Fähnchen in der Liste)'),
        const SizedBox(height: 10),
        Wrap(spacing: 8, runSpacing: 8, children: [
          OutlinedButton(
              key: const Key('dup'),
              onPressed: widget.onDuplicate,
              child: const Text('Duplizieren')),
          OutlinedButton(
              key: const Key('del'),
              style: OutlinedButton.styleFrom(foregroundColor: ScColors.error),
              onPressed: widget.onDelete,
              child: const Text('Löschen')),
        ]),
      ];

  List<Widget> _trigTab() {
    final days = _s('days');
    final over = cs.any((x) => '${x['over'] ?? ''}'.isNotEmpty);
    final duck = cs.any((x) => num0(x['duck']) != 0);
    return [
      const StageHead('Von außen'),
      if (!many)
        StageRow(
            'Taste',
            KeyField(
                key: const Key('f:key'),
                value: _s('key'),
                onCommit: (v) => _set({'key': v}))),
      if (cs.any((x) => '${x['key'] ?? ''}'.isNotEmpty))
        _chk('release', 'beim Loslassen der Taste wieder anhalten'),
      if (!many) ...[
        _txt('trig', 'MIDI', hint: 'note 1 60'),
        _txt('tc', 'Timecode', hint: '00:12:30:00'),
      ],
      _txt('wall', 'Uhrzeit', hint: '19:30 oder 19:30:15'),
      if (cs.any((x) => '${x['wall'] ?? ''}'.isNotEmpty))
        StageRow(
          'an',
          Wrap(spacing: 4, runSpacing: 4, children: [
            for (final (i, d) in const [
              'Mo', 'Di', 'Mi', 'Do', 'Fr', 'Sa', 'So' //
            ].indexed)
              FilterChip(
                key: Key('day:${i + 1}'),
                label: Text(d),
                showCheckmark: false,
                visualDensity: VisualDensity.compact,
                selected: days.isEmpty || days.contains('${i + 1}'),
                onSelected: (on) {
                  final v = {
                    for (var k = 1; k <= 7; k++)
                      if (days.isEmpty || days.contains('$k')) k
                  };
                  on ? v.add(i + 1) : v.remove(i + 1);
                  final t = (v.toList()..sort()).join();
                  _set({'days': t.length == 7 ? '' : t});
                },
              ),
          ]),
        ),
      if (!many && _s('number').isNotEmpty)
        StageNote('Von außen per OSC: /cue/${c['number']}/start'),
      const StageHead('Läuft der Cue schon'),
      _sel('second', 'und wird ausgelöst', secondModes),
      const StageHead('Wirkung auf andere'),
      _sel('over', 'beim Start ausblenden', overModes),
      if (over) _num('overTime', 'Ausblenden', unit: 's', def: 2),
      _num('duck', 'andere absenken', unit: 'dB'),
      if (duck) _num('duckTime', 'Absenken in', unit: 's', def: 1),
      const StageNote(
          'Absenken gilt, solange dieser Cue läuft, z. B. -10 für eine Ansage über der Musik. '
          'Danach kommen die anderen Klänge von selbst zurück.'),
    ];
  }

  List<Widget> _timeTab() {
    final loops = num0(c['loops'], 1).toInt();
    final f = l.mediaOf(_s('src'));
    final len = many ? null : playTime(l, c);
    return [
      if (widget.wave && !many)
        Container(
            height: 210,
            margin: const EdgeInsets.only(top: 8),
            decoration:
                BoxDecoration(border: Border.all(color: ScColors.divider)),
            child: WaveEditor(l, c)),
      const StageHead('Ausschnitt'),
      _time('start', 'Anfang', zero: 'Anfang der Datei'),
      _time('end', 'Ende',
          zero: f == null || f.sec <= 0
              ? 'Ende der Datei'
              : 'Ende der Datei (${timeField(f.sec)})'),
      const StageHead('Schleife'),
      _chk2('loopOn', 'endlos wiederholen', loops == 0,
          (on) => _set({'loops': on ? 0 : 1})),
      if (loops != 0) _num('loops', 'Durchgänge', def: 1),
      if (!many)
        StageNote(slicesOf(c).isEmpty
            ? 'Einzelne Abschnitte wiederholen: in der Wellenform mit „Abschnitt teilen“ schneiden und das Schild antippen.'
            : 'Die Datei hat eigene Abschnitte; die Zahl gilt für alle zusammen.'),
      const StageHead('Tempo'),
      _num('rate', 'Tempo', unit: '×', def: 1),
      _chk('keep', 'Tonhöhe halten'),
      const StageNote(
          'Tonhöhe halten rechnet der Server einmal vorab; bis das fertig ist, ändert sich die Tonhöhe mit.'),
      if (len != null)
        StageNote(
            len < 0 ? 'Der Cue läuft endlos.' : 'Spieldauer ${fmtLen(len)}'),
    ];
  }

  Widget _chk2(String key, String label, bool v, ValueChanged<bool> f) =>
      CheckboxListTile(
          key: Key(key),
          contentPadding: EdgeInsets.zero,
          dense: true,
          controlAffinity: ListTileControlAffinity.leading,
          title: Text(label),
          value: v,
          onChanged: (x) => f(x == true));

  List<Widget> _levelTab() {
    final f = many ? null : l.mediaOf(_s('src'));
    final direct = c['route'] == 'direct';
    return [
      const SizedBox(height: 8),
      _gain(),
      StageRow(
        'Lautheit',
        Row(children: [
          Expanded(
              child: Text(
                  many
                      ? ''
                      : f?.lufs == null
                          ? 'nicht gemessen'
                          : '${f!.lufs!.toStringAsFixed(1)} LUFS'
                              .replaceFirst('.', ',')
                              .replaceFirst('-', '−'),
                  style: const TextStyle(color: ScColors.textSecondary))),
          TextButton(
              key: const Key('match'),
              onPressed: () => askLoudness(context, l, cs),
              child: const Text('Angleichen …')),
        ]),
      ),
      const StageHead('Ausgabe'),
      _sel('route', 'Klang kommt', const [
        ('', 'von einem Ort im Raum'),
        ('direct', 'fest aus Lautsprechern'),
      ]),
      if (_mixed('route'))
        const SizedBox.shrink()
      else if (!direct) ...[
        _num('x', 'Ort quer', unit: 'm'),
        _num('y', 'Ort Tiefe', unit: 'm', def: -4),
        _num('width', 'Breite', unit: 'm'),
        const StageNote(
            'Quer 0 = Mitte, Tiefe 0 = Bühnenkante, Publikum positiv. Eine Stereo-Datei braucht Breite, '
            'sonst kommen beide Kanäle von einem Punkt.'),
      ] else
        ..._matrix(f?.ch ?? 2),
    ];
  }

  /// Pegel je Lautsprecher; ohne Angaben gilt Kanal 1 links, Kanal 2 rechts auf der Haupt-PA (wie im Kern)
  Map<String, List<double>> _levels(int ch) {
    final m = c['levels'];
    if (m is Map && m.isNotEmpty) {
      return {
        for (final s in l.speakers)
          s.name: [
            for (var i = 0; i < 2; i++)
              switch (m[s.name]) {
                List v when i < v.length => num0(v[i], DbBar.low),
                _ => DbBar.low
              }
          ]
      };
    }
    double at(StageSpk s, int i) {
      if (s.role != 'main') return DbBar.low;
      if (ch < 2) return i == 0 ? 0 : DbBar.low;
      if (s.x < -0.1) return i == 0 ? 0 : DbBar.low;
      if (s.x > 0.1) return i == 1 ? 0 : DbBar.low;
      return -3;
    }

    return {
      for (final s in l.speakers) s.name: [at(s, 0), at(s, 1)]
    };
  }

  List<Widget> _matrix(int ch) {
    final now = _levels(ch);
    Map<String, List<double>> put(String spk, int i, double v) => {
          for (final e in now.entries)
            e.key: [
              for (var k = 0; k < 2; k++)
                e.key == spk && k == i ? v : e.value[k]
            ]
        };
    const st = TextStyle(color: ScColors.textDim, fontSize: 11);
    return [
      if (l.speakers.isEmpty)
        const StageNote('Es sind keine Lautsprecher eingerichtet.')
      else
        Padding(
          padding: const EdgeInsets.only(top: 6, bottom: 2),
          child: Row(children: [
            const SizedBox(width: 96),
            for (var i = 0; i < (ch < 2 ? 1 : 2); i++) ...[
              if (i > 0) const SizedBox(width: 6),
              Expanded(
                  child: Text(
                      ch < 2
                          ? 'Datei'
                          : (i == 0 ? 'Kanal 1 (L)' : 'Kanal 2 (R)'),
                      textAlign: TextAlign.center,
                      style: st)),
            ]
          ]),
        ),
      for (final s in l.speakers)
        Padding(
          padding: const EdgeInsets.symmetric(vertical: 2),
          child: Row(children: [
            SizedBox(
                width: 96,
                child: Text(s.name,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(color: ScColors.textSecondary))),
            for (var i = 0; i < (ch < 2 ? 1 : 2); i++) ...[
              if (i > 0) const SizedBox(width: 6),
              Expanded(
                child: DbBar(
                    key: Key('lv:${s.name}:$i'),
                    value: now[s.name]![i],
                    onLive: many || l.activeOf(id) == null
                        ? null
                        : (v) => l.send('/obj/cue_$id/levels',
                            [jsonEncode(put(s.name, i, v))]),
                    onCommit: (v) => _set({'levels': put(s.name, i, v)})),
              ),
            ]
          ]),
        ),
      const StageNote(
          'Seitlich ziehen, antippen für eine Zahl, Doppelklick = 0 dB. Läuft der Cue, hört man die Änderung sofort.'),
      if ((c['levels'] as Map?)?.isNotEmpty == true)
        Align(
            alignment: Alignment.centerLeft,
            child: TextButton(
                onPressed: () => _set({'levels': <String, Object>{}}),
                child: const Text('Zurück auf Haupt-PA'))),
    ];
  }

  // -------------------------------------------------------------- Rahmen
  /// Abschnitte als Karten: jede Überschrift fängt eine neue an
  List<Widget> _cards(List<Widget> list) {
    final parts = <List<Widget>>[[]];
    for (final w in list) {
      if (w is StageHead && parts.last.isNotEmpty) parts.add([]);
      parts.last.add(w);
    }
    return [
      for (final p in parts)
        if (p.isNotEmpty) PillCard(children: p)
    ];
  }

  /// Kanalzug: Pegel als Fader, dazu Lautheit und Ausgabe
  Widget _channel() {
    final v = num0(c['gain']);
    final f = l.mediaOf(_s('src'));
    final live = l.activeOf(id) != null;
    Widget line(String a, String b, [VoidCallback? tap]) => InkWell(
          onTap: tap,
          borderRadius: BorderRadius.circular(8),
          child: Padding(
            padding: const EdgeInsets.symmetric(vertical: 5, horizontal: 4),
            child: Row(children: [
              Expanded(
                  child: Text(a,
                      style: const TextStyle(color: ScColors.textSecondary))),
              Flexible(child: Text(b, overflow: TextOverflow.ellipsis)),
            ]),
          ),
        );
    return Container(
      height: 214,
      margin: const EdgeInsets.fromLTRB(10, 8, 10, 10),
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
          color: ScColors.card, borderRadius: BorderRadius.circular(12)),
      child: Row(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        const SizedBox(
            width: 24, child: CustomPaint(painter: FaderScale(DbBar.top))),
        const SizedBox(width: 6),
        SizedBox(
          width: 46,
          child: VFader(
              key: const Key('f:gain'),
              value: v,
              max: DbBar.top,
              onDrag: (x) => _dragDb.value = x,
              onChanged: !l.canEdit
                  ? null
                  : (x) {
                      if (live) l.send('/obj/cue_$id/gain', [x, 0.05]);
                    },
              onEnd: (x) => _set({'gain': x})),
        ),
        const SizedBox(width: 12),
        Expanded(
          child:
              Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            ValueListenableBuilder(
                valueListenable: _dragDb,
                builder: (_, x, __) => line(
                    'Pegel',
                    (x ?? v) <= DbBar.low ? 'aus' : '${dbText(x ?? v)} dB',
                    !l.canEdit
                        ? null
                        : () async {
                            final x = await askDb(context, v);
                            if (x != null) _set({'gain': x});
                          })),
            if (f?.lufs != null) line('Lautheit', '${dbText(f!.lufs!)} LUFS'),
            line(
                'Ausgabe',
                c['route'] == 'direct'
                    ? 'Lautsprecher'
                    : '${numText(c['x'])} / ${numText(num0(c['y'], -4))} m'
                        .replaceAll('-', '−'),
                tabsFor.contains(_Tab.level)
                    ? () => setState(() => _last = _Tab.level)
                    : null),
          ]),
        ),
      ]),
    );
  }

  final _dragDb = ValueNotifier<double?>(null);

  @override
  void dispose() {
    _dragDb.dispose();
    super.dispose();
  }

  List<_Tab> get tabsFor => [
        _Tab.cue,
        if (oneType && type == 'video') _Tab.pic,
        _Tab.trig,
        if (oneType && isFile) _Tab.time,
        if (oneType && _sounds) _Tab.level,
      ];

  @override
  Widget build(BuildContext context) => LayoutBuilder(builder: (_, box) {
        _strip = widget.strip &&
            !many &&
            box.maxHeight >= 520 &&
            (type == 'audio' || (type == 'video' && _sounds));
        return _body();
      });

  Widget _body() {
    final ty = typeOf(c);
    final locked = !l.canEdit;
    final drive = l.connected && !l.standby;
    final running = cs.any((x) => l.activeOf('${x['id']}') != null);
    final bad = many
        ? const <Problem>[]
        : [
            for (final p in l.problems)
              if (p.id == id) p
          ];
    final tabs = tabsFor;
    final tab = tabs.contains(_last) ? _last : _Tab.cue;
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      Container(
        margin: const EdgeInsets.fromLTRB(10, 10, 10, 8),
        padding: const EdgeInsets.fromLTRB(14, 4, 4, 4),
        decoration: BoxDecoration(
            color: ScColors.card, borderRadius: BorderRadius.circular(22)),
        child: Row(children: [
          if (oneType)
            CueIcon(ty, size: 20)
          else
            const Icon(Icons.layers, size: 20),
          const SizedBox(width: 10),
          Expanded(
              child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                if (!many)
                  Text(cueTitle(c),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                          fontSize: 15,
                          height: 1.2,
                          fontWeight: FontWeight.w600)),
                Text(
                    many
                        ? '${cs.length} ${oneType ? '${ty.name}-Cues' : 'Cues'}'
                        : '${ty.name}-Cue',
                    style: many
                        ? const TextStyle(
                            fontSize: 15, fontWeight: FontWeight.w600)
                        : const TextStyle(
                            fontSize: 12, color: ScColors.textDim)),
              ])),
          if (!many) ...[
            IconButton(
                key: const Key('fire'),
                tooltip: 'Diesen Cue jetzt starten (der Zeiger bleibt stehen)',
                icon: const Icon(Icons.play_arrow, size: 22),
                color: ScColors.textPrimary,
                onPressed: drive ? () => l.send('/show/fire', [id]) : null),
            IconButton(
                key: const Key('halt'),
                tooltip: 'Anhalten',
                icon: const Icon(Icons.stop, size: 22),
                color: ScColors.textPrimary,
                onPressed: drive && running
                    ? () => l.send('/show/stop', [id, 0.5])
                    : null),
          ] else
            const SizedBox(height: 40),
        ]),
      ),
      if (locked)
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
          child: Text(
              !l.connected
                  ? 'Keine Verbindung zum Server.'
                  : l.standby
                      ? 'Backup im Mitlauf: Bearbeiten am Hauptrechner.'
                      : 'Show-Modus: Bearbeiten ist gesperrt.',
              style: const TextStyle(color: ScColors.warn)),
        ),
      for (final p in bad)
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
          child: Text(p.text,
              style: TextStyle(
                  color: p.isErr
                      ? ScColors.error
                      : p.level == 'warn'
                          ? ScColors.warn
                          : ScColors.textSecondary)),
        ),
      Padding(
        padding: const EdgeInsets.fromLTRB(10, 0, 10, 8),
        child: Segments<_Tab>(
            expand: true,
            height: widget.strip ? 34 : 42,
            color: ScColors.bg,
            items: [
              for (final t in tabs)
                Seg(t, _tabNames[t]!, key: Key('tab:${t.name}'))
            ],
            value: tab,
            onChanged: (t) {
              // angefangene Eingabe übernehmen, bevor das Feld verschwindet
              FocusManager.instance.primaryFocus?.unfocus();
              setState(() => _last = t);
            }),
      ),
      Expanded(
        // kein träges ListView: Felder außerhalb des Bildes sollen ihren Text behalten
        child: SingleChildScrollView(
          key: ValueKey(tab),
          padding: const EdgeInsets.fromLTRB(10, 0, 10, 16),
          child: AbsorbPointer(
            absorbing: locked,
            child: Opacity(
              opacity: locked ? 0.5 : 1,
              child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: _cards(switch (tab) {
                    _Tab.cue => _cueTab(),
                    _Tab.pic => _picTab(),
                    _Tab.trig => _trigTab(),
                    _Tab.time => _timeTab(),
                    _Tab.level => _levelTab(),
                  })),
            ),
          ),
        ),
      ),
      if (_strip) _channel(),
    ]);
  }
}

/// Anderen Klang in einen Cue legen. Ausschnitt, Abschnitte und Kurve passen nur zu einer etwa gleich langen Datei.
Map<String, Object?> swapSound(StageLink l, String old, String src) {
  final a = l.mediaOf(old), b = l.mediaOf(src);
  final same = a != null && b != null && (a.sec - b.sec).abs() < 0.5;
  return {
    'src': src,
    // eine Datei kommt zunächst wie aufgenommen aus der Haupt-PA
    if (src.startsWith('file:') && !old.startsWith('file:')) 'route': 'direct',
    if (!same && '$old$src'.contains('file:')) ...{
      'start': 0,
      'end': 0,
      'slices': <Object>[],
      'env': <Object>[]
    }
  };
}

/// Feld, das beim Antippen eine Auswahl öffnet
class _Pick extends StatelessWidget {
  final String text;
  final Color? color;
  final IconData icon;
  final VoidCallback onTap;
  const _Pick(
      {super.key,
      required this.text,
      required this.icon,
      required this.onTap,
      this.color});
  @override
  Widget build(BuildContext context) => InkWell(
        borderRadius: BorderRadius.circular(10),
        onTap: onTap,
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 9),
          decoration: BoxDecoration(
              color: ScColors.surface2,
              border: Border.all(color: ScColors.divider),
              borderRadius: BorderRadius.circular(10)),
          child: Row(children: [
            Expanded(
                child: Text(text,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(color: color))),
            Icon(icon, size: 18, color: ScColors.textSecondary),
          ]),
        ),
      );
}

/// Klang eines Audio-Cues: zeigt den Namen, ein Tipp öffnet die Auswahl mit Suche
class _SoundField extends StatelessWidget {
  final StageLink l;
  final String id, src;
  const _SoundField(this.l, this.id, this.src, {super.key});

  @override
  Widget build(BuildContext context) {
    final there = l.mediaOf(src) != null || l.sources.any((s) => s.$1 == src);
    return _Pick(
      icon: src.startsWith('file:')
          ? Icons.audio_file_outlined
          : Icons.library_music_outlined,
      text: src.isEmpty
          ? 'wählen …'
          : there
              ? l.soundName(src)
              : '${l.soundName(src)} (nicht da)',
      color: src.isEmpty
          ? ScColors.textSecondary
          : there
              ? null
              : ScColors.warn,
      onTap: () async {
        final s = await pickSound(context, l, src, files: true);
        if (s != null && s != src) l.setCue(id, swapSound(l, src, s));
      },
    );
  }
}
