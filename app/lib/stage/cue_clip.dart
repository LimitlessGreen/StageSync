// Kopieren und Einfügen von Cues über die Zwischenablage (auch in eine andere Show) und Übertragen einzelner
// Eigenschaften auf andere Cues.
import 'dart:convert';

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import 'cue_text.dart';
import 'stage_link.dart';

const _mark = 'stagesync-cues';

/// Cues samt dem Inhalt gewählter Gruppen, in Listenreihenfolge
List<Map<String, dynamic>> withKids(StageLink l, Iterable<String> ids) {
  final set = ids.toSet();
  return [
    for (final c in l.cues)
      if (set.contains(c['id']) ||
          l.parents(c).any((g) => set.contains(g['id'])))
        c
  ];
}

Future<void> copyCues(StageLink l, Iterable<String> ids) => Clipboard.setData(
    ClipboardData(text: jsonEncode({_mark: 1, 'cues': withKids(l, ids)})));

/// Cues aus der Zwischenablage; leer, wenn dort etwas anderes liegt
Future<List<Map<String, dynamic>>> clipCues() async {
  try {
    final t = (await Clipboard.getData(Clipboard.kTextPlain))?.text ?? '';
    if (!t.contains(_mark)) return const [];
    return ((jsonDecode(t) as Map)['cues'] as List)
        .cast<Map<String, dynamic>>();
  } catch (_) {
    return const [];
  }
}

void pasteCues(StageLink l, List<Map<String, dynamic>> cues,
        {String after = '', String? cart}) =>
    l.op({
      'op': 'paste',
      'cues': cues,
      'after': after,
      if (cart != null) 'list': cart,
      'tag': l.tag,
    });

/// Eigenschaften, die sich zusammen übertragen lassen, mit den Vorgaben für Felder, die im Cue fehlen
const clipParts = <String, (String, Map<String, Object>)>{
  'level': (
    'Pegel und Ausgabe',
    {
      'gain': 0.0,
      'fadeIn': 0.05,
      'route': '',
      'levels': <String, Object>{},
      'x': 0.0,
      'y': -4.0,
      'width': 0.0
    }
  ),
  'time': (
    'Ausschnitt, Schleifen, Tempo',
    {
      'start': 0.0,
      'end': 0.0,
      'loops': 1,
      'slices': <Object>[],
      'rate': 1.0,
      'keep': false
    }
  ),
  'env': ('Lautstärkekurve', {'env': <Object>[]}),
  'flow': (
    'Ablauf (Vorlauf, Danach, scharf)',
    {'pre': 0.0, 'post': 0.0, 'cont': 'none', 'armed': true, 'skip': false}
  ),
  'effect': (
    'Zweites Auslösen, Wirkung auf andere',
    {
      'second': '',
      'over': '',
      'overTime': 2.0,
      'duck': 0.0,
      'duckTime': 1.0,
      'release': false
    }
  ),
  'pic': (
    'Lage und Aussehen des Bildes',
    {
      'stage': '',
      'layer': 0,
      'fit': '',
      'pic': <String, Object>{},
      'crop': <Object>[],
      'blend': '',
      'style': <String, Object>{}
    }
  ),
  'mark': ('Farbe und Merker', {'color': '', 'color2': '', 'flag': false}),
};

/// Nur Cues mit Ton haben Pegel, Zeiten und Kurve. „rate“ heißt beim Fade etwas anderes.
const _audioParts = {'level', 'time', 'env'};

Map<String, Object?> partPatch(Map<String, dynamic> from, Set<String> parts) =>
    {
      for (final p in parts)
        for (final e in clipParts[p]!.$2.entries) e.key: from[e.key] ?? e.value
    };

/// Fragt, welche Eigenschaften des kopierten Cues auf [ids] übergehen sollen
Future<void> askPasteParts(BuildContext context, StageLink l,
    Map<String, dynamic> from, List<String> ids) async {
  bool file(Map<String, dynamic>? c) =>
      c?['type'] == 'audio' || c?['type'] == 'video';
  final audio = file(from) && ids.every((i) => file(l.cue(i)));
  final pic =
      from['type'] == 'video' && ids.every((i) => l.cue(i)?['type'] == 'video');
  final parts = [
    for (final k in clipParts.keys)
      if ((audio || !_audioParts.contains(k)) && (pic || k != 'pic')) k
  ];
  final on = <String>{if (audio) 'level' else 'flow'};
  final ok = await showDialog<bool>(
    context: context,
    builder: (d) => StatefulBuilder(
      builder: (d, set) => AlertDialog(
        title: Text('Eigenschaften von „${cueName(from)}“'),
        content: Column(mainAxisSize: MainAxisSize.min, children: [
          for (final k in parts)
            CheckboxListTile(
                key: Key('part:$k'),
                dense: true,
                contentPadding: EdgeInsets.zero,
                controlAffinity: ListTileControlAffinity.leading,
                title: Text(clipParts[k]!.$1),
                value: on.contains(k),
                onChanged: (v) =>
                    set(() => v == true ? on.add(k) : on.remove(k))),
        ]),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(d, false),
              child: const Text('Abbrechen')),
          FilledButton(
              key: const Key('partsOk'),
              onPressed: on.isEmpty ? null : () => Navigator.pop(d, true),
              child: Text(ids.length == 1
                  ? 'Übernehmen'
                  : 'Auf ${ids.length} Cues übernehmen')),
        ],
      ),
    ),
  );
  if (ok == true) l.setCues(ids, partPatch(from, on));
}
