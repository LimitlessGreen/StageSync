// Graph-Editor: Knoten aus dem Katalog, Felder, Verbinden, Lösen, Hinzufügen, Löschen, Rückgängig.
import 'dart:convert';
import 'dart:math' as math;
import 'dart:io';

import 'package:flutter/gestures.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:theatre_companion_app/stage/catalog.dart';
import 'package:theatre_companion_app/stage/graph_editor.dart';
import 'package:theatre_companion_app/stage/graph_fields.dart';
import 'package:theatre_companion_app/stage/motion.dart';
import 'package:theatre_companion_app/stage/pills.dart';
import 'package:theatre_companion_app/stage/stage_link.dart';

import 'stage_shell_test.dart' show FakeLink, fed, pump, settle;

FakeLink graphFed() {
  final l = fed();
  l.catalog =
      Catalog.parse(File('../core/src/catalog.json').readAsStringSync());
  l.handle('/state/objs', [
    ...['moewen', 'src_gulls', 'atmos', 1, 2, -4.0, 0.3, 0, 1],
    ...[5, 1, 20000, 20, 1, 0, 'synth', 0],
    ...['wellen', 'src_waves', 'atmos', -8, 20, -6.0, 0.5, 1, 0],
    ...[0, 1, 8000, 20, 1, 0, 'textur', 0],
  ]);
  l.handle('/state/room', [
    jsonEncode({
      'name': 'salon',
      'p': {'t60': 1.5, 'size': 1, 'damp': 6000, 'pre': 0.02, 'amp': 1}
    })
  ]);
  l.handle('/graph/state', [
    jsonEncode({
      'len': 60,
      'nodes': [
        {
          'id': 'n1',
          'type': 'orbit',
          'p': {
            'cx': 0,
            'cy': 10,
            'rx': 8,
            'ry': 8,
            'period': 20,
            'dir': 1,
            'phase': 0
          },
          'ux': 0,
          'uy': 0
        },
        {
          'id': 'n2',
          'type': 'lfo',
          'p': {'period': 10, 'min': 0, 'max': 1, 'shape': 'sine', 'phase': 0},
          'ux': 0,
          'uy': 260
        },
      ],
      'links': [
        {
          'from': ['n1', 'pos'],
          'to': ['obj:moewen', 'pos']
        }
      ],
      'ui': {
        'obj:moewen': [320, 0],
        'master': [320, 300]
      }
    }),
    ''
  ]);
  return l;
}

Map<String, dynamic> lastDoc(FakeLink l) {
  final m = l.sent.lastWhere((s) => s.startsWith('/graph/set '));
  final args = jsonDecode(m.substring('/graph/set '.length)) as List;
  return jsonDecode(args[0] as String) as Map<String, dynamic>;
}

Map<String, dynamic> nodeOf(Map<String, dynamic> doc, String id) =>
    (doc['nodes'] as List).firstWhere((n) => n['id'] == id)
        as Map<String, dynamic>;

void main() {
  late GraphPaneState st;
  late Offset origin;
  Future<void> open(WidgetTester t, FakeLink l,
      {Size size = const Size(1300, 800)}) async {
    await pump(t, l, size: size);
    if (size.width < 1000) {
      await t.tap(find.byKey(const Key('menu'))); // am Handy unter „Mehr“
      await settle(t);
    }
    await t.tap(find.text('Graph'));
    await settle(t);
    st = t.state<GraphPaneState>(find.byType(GraphPane));
    origin = t.getTopLeft(find.byKey(const Key('graphCanvas')));
  }

  Offset sock(String id, bool out, String key) =>
      origin + st.sockAt(id, out, key)!;

  testWidgets('Graph: Knoten aus dem Katalog, Felder ziehen und eintippen',
      (t) async {
    final l = graphFed();
    await open(t, l);
    expect(find.text('Kreisen'), findsOneWidget);
    expect(find.text('Schwingung'), findsOneWidget);
    expect(find.text('Master'), findsOneWidget);
    expect(find.byKey(const ValueKey('node:obj:moewen')), findsOneWidget);
    // nicht verbundene, nicht abgelegte Ziele liegen nicht im Graphen
    expect(find.byKey(const ValueKey('node:obj:wellen')), findsNothing);
    expect(find.byKey(const ValueKey('node:room')), findsNothing);
    // Feld im Knoten: ziehen ändert den Wert
    l.sent.clear();
    await t.drag(find.byKey(const Key('f:n1:rx')), const Offset(60, 0));
    await settle(t);
    final rx = nodeOf(lastDoc(l), 'n1')['p']['rx'] as num;
    expect(rx, greaterThan(8));
    // antippen und eintippen
    await t.tap(find.byKey(const Key('f:n1:period')));
    await t.pump();
    await t.enterText(
        find.descendant(
            of: find.byKey(const Key('f:n1:period')),
            matching: find.byType(TextField)),
        '12,5');
    await t.testTextInput.receiveAction(TextInputAction.done);
    await settle(t);
    expect(nodeOf(lastDoc(l), 'n1')['p']['period'], 12.5);
    // Auswahl ohne Anschluss
    await t.tap(find.byKey(const Key('f:n2:shape')));
    await settle(t);
    await t.tap(find.byKey(const Key('opt:tri')));
    await settle(t);
    expect(nodeOf(lastDoc(l), 'n2')['p']['shape'], 'tri');
    // Regler am Klang gehen als Befehl an den Server, nicht in den Graphen
    l.sent.clear();
    await t.drag(
        find.byKey(const Key('f:obj:moewen:gain')), const Offset(40, 0));
    await settle(t);
    expect(l.sent.where((s) => s.startsWith('/obj/moewen/gain')), isNotEmpty);
    expect(l.sent.where((s) => s.startsWith('/graph/set')), isEmpty);
    await t.drag(find.byKey(const Key('f:master:gain')), const Offset(-30, 0));
    expect(l.sent.where((s) => s.startsWith('/master/gain')), isNotEmpty);
  });

  testWidgets('Graph: verbinden, Feld weicht der Verbindung, lösen, Gruppen',
      (t) async {
    final l = graphFed();
    await open(t, l);
    l.sent.clear();
    // Ausgang auf Eingang ziehen
    final a = sock('n2', true, 'val'), b = sock('obj:moewen', false, 'gain');
    await t.timedDragFrom(a, b - a, const Duration(milliseconds: 300));
    await settle(t);
    expect(l.graph.linkInto('obj:moewen', 'gain')?['from'], ['n2', 'val']);
    expect((lastDoc(l)['links'] as List).length, 2);
    expect(find.byKey(const Key('f:obj:moewen:gain')),
        findsNothing); // verbunden: kein Feld mehr
    // falscher Typ wird nicht verbunden (Zahl auf Position)
    final p = sock('obj:moewen', false, 'pos');
    await t.timedDragFrom(a, p - a, const Duration(milliseconds: 300));
    await settle(t);
    expect(l.graph.linkInto('obj:moewen', 'pos')?['from'], ['n1', 'pos']);
    // vom Eingang wegziehen löst die Verbindung
    final b2 = sock('obj:moewen', false, 'gain');
    await t.timedDragFrom(
        b2, const Offset(-60, 150), const Duration(milliseconds: 300));
    await settle(t);
    expect(l.graph.linkInto('obj:moewen', 'gain'), isNull);
    expect(find.byKey(const Key('f:obj:moewen:gain')), findsOneWidget);
    // Gruppe aufklappen: weitere Regler erscheinen
    expect(find.byKey(const Key('f:obj:moewen:width')), findsNothing);
    await t.tap(find.descendant(
        of: find.byKey(const ValueKey('node:obj:moewen')),
        matching: find.text('Raum')));
    await settle(t);
    expect(find.byKey(const Key('f:obj:moewen:width')), findsOneWidget);
    // Rückgängig holt die Verbindung zurück
    await t.tap(find.byKey(const Key('graphUndo')));
    await settle(t);
    expect(l.graph.linkInto('obj:moewen', 'gain')?['from'], ['n2', 'val']);
  });

  testWidgets('Graph: hinzufügen, ins Leere ziehen, wählen, löschen, Tasten',
      (t) async {
    final l = graphFed();
    await open(t, l);
    // Timeline eingeklappt: der Test legt Knoten im unteren Teil der Fläche an
    await t.tap(find.byKey(const Key('tlFold')));
    await settle(t);
    l.sent.clear();
    // „＋ Knoten“ mit Suche
    await t.tap(find.byKey(const Key('graphAdd')));
    await settle(t);
    await t.enterText(find.byKey(const Key('addSearch')), 'rech');
    await settle(t);
    expect(find.byKey(const Key('add:lfo')), findsNothing);
    await t.tap(find.byKey(const Key('add:math')));
    await settle(t);
    expect(nodeOf(lastDoc(l), 'n3')['type'], 'math');
    expect(nodeOf(lastDoc(l), 'n3')['p']['op'], 'add');
    expect(st.sel, {'n3'});
    expect(find.byKey(const Key('nodeName')),
        findsOneWidget); // Inspektor zeigt den Knoten
    // X löscht die Auswahl, Strg+Z holt sie zurück
    await t.sendKeyEvent(LogicalKeyboardKey.keyX);
    await settle(t);
    expect(l.graph.node('n3'), isNull);
    await t.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
    await t.sendKeyEvent(LogicalKeyboardKey.keyZ);
    await t.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
    await settle(t);
    expect(l.graph.node('n3'), isNotNull);
    // Ausgang ins Leere ziehen: nur passende Knoten, gleich verbunden
    final a = sock('n2', true, 'val');
    await t.timedDragFrom(
        a, const Offset(120, 160), const Duration(milliseconds: 300));
    await settle(t);
    expect(find.byKey(const Key('addSearch')), findsOneWidget);
    expect(find.byKey(const Key('add:time')),
        findsNothing); // „Zeit“ hat keinen Zahlen-Eingang
    await t.enterText(find.byKey(const Key('addSearch')), 'Bereich');
    await settle(t);
    await t.tap(find.byKey(const Key('add:map')));
    await settle(t);
    final id = st.sel.single;
    expect(l.graph.node(id)?['type'], 'map');
    expect(l.graph.linkInto(id, 'val')?['from'], ['n2', 'val']);
    // Klang in den Graphen legen
    await t.tap(find.byKey(const Key('graphAdd')));
    await settle(t);
    await t.tap(find.byKey(const Key('add:obj:wellen')));
    await settle(t);
    expect(find.byKey(const ValueKey('node:obj:wellen')), findsOneWidget);
    expect(l.graph.ui['obj:wellen'], isA<List>());
    // Knoten am Kopf ziehen
    final head = t.getTopLeft(find.byKey(const ValueKey('node:n1'))) +
        const Offset(80, 8);
    final before = l.graph.node('n1')!['ux'] as num;
    await t.timedDragFrom(
        head, const Offset(-50, 0), const Duration(milliseconds: 300));
    await settle(t);
    expect(l.graph.node('n1')!['ux'] as num, lessThan(before));
    expect(st.sel, {'n1'});
    // H klappt ein, Umschalt+D verdoppelt samt eingehender Verbindungen
    await t.sendKeyEvent(LogicalKeyboardKey.keyH);
    await settle(t);
    expect(l.graph.node('n1')!['uc'], true);
    expect(
        find.descendant(
            of: find.byKey(const ValueKey('node:n1')),
            matching: find.byKey(const Key('f:n1:rx'))),
        findsNothing);
    await t.tapAt(
        t.getTopLeft(find.byKey(ValueKey('node:$id'))) + const Offset(80, 8));
    await settle(t);
    await t.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
    await t.sendKeyEvent(LogicalKeyboardKey.keyD);
    await t.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
    await settle(t);
    final copy = st.sel.single;
    expect(copy, isNot(id));
    expect(l.graph.linkInto(copy, 'val')?['from'], ['n2', 'val']);
    // Ziel löschen nimmt es nur aus dem Graphen
    await t.tapAt(t.getTopLeft(find.byKey(const ValueKey('node:obj:moewen'))) +
        const Offset(80, 8));
    await settle(t);
    await t.sendKeyEvent(LogicalKeyboardKey.delete);
    await settle(t);
    expect(find.byKey(const ValueKey('node:obj:moewen')), findsNothing);
    expect(l.graph.linkInto('obj:moewen', 'pos'), isNull);
    expect(l.sent.where((s) => s.startsWith('/obj/moewen/remove')), isEmpty);
  });

  testWidgets('Graph: Ton-Eingänge addieren, Schleifen werden abgelehnt',
      (t) async {
    final l = graphFed();
    final doc = jsonDecode(l.graph.toJson()) as Map<String, dynamic>;
    (doc['nodes'] as List).addAll([
      {
        'id': 'n5',
        'type': 'verb',
        'p': {'t60': 2},
        'ux': 320,
        'uy': 420
      },
      {'id': 'n6', 'type': 'echo', 'p': {}, 'ux': 620, 'uy': 420},
    ]);
    (doc['ui'] as Map)['obj:wellen'] = [0, 480];
    l.handle('/graph/state', [jsonEncode(doc), '']);
    await open(t, l);
    Future<void> wire(String a, String b) async {
      final p = sock(a, true, 'snd'), q = sock(b, false, 'snd');
      await t.timedDragFrom(p, q - p, const Duration(milliseconds: 300));
      await settle(t);
    }

    await wire('obj:moewen', 'n5');
    await wire('obj:wellen', 'n5');
    expect(l.graph.linksInto('n5', 'snd').length, 2);
    await wire('n5', 'n6');
    await wire('n6', 'n5'); // Schleife
    expect(l.graph.linksInto('n5', 'snd').length, 2);
    expect(l.graph.linksInto('n6', 'snd').length, 1);
  });

  testWidgets('Graph: Gruppe über Filter/Pegel zur Bühne, Summe nicht, Trim',
      (t) async {
    final l = graphFed();
    final doc = jsonDecode(l.graph.toJson()) as Map<String, dynamic>;
    (doc['nodes'] as List).addAll([
      {
        'id': 'n5',
        'type': 'filter',
        'p': {'gain': -6, 'lpf': 20000, 'hpf': 20},
        'ux': 620,
        'uy': 0
      },
      {'id': 'n6', 'type': 'verb', 'p': {}, 'ux': 620, 'uy': 200},
    ]);
    (doc['ui'] as Map).addAll(<String, dynamic>{
      'obj:wellen': [320, 420],
      'stage': [900, 0]
    });
    (doc['links'] as List).add({
      'from': ['n2', 'val'],
      'to': ['obj:moewen', 'gain']
    });
    l.handle('/graph/state', [jsonEncode(doc), '']);
    await open(t, l);
    expect(find.text('Bühne'), findsWidgets);
    // verbundener Pegel: der eigene Regler bleibt als Trim sichtbar
    expect(find.text('Trim -4.0 dB'), findsOneWidget);
    Future<void> wire(String a, String b) async {
      final p = sock(a, true, 'snd'), q = sock(b, false, 'snd');
      await t.timedDragFrom(p, q - p, const Duration(milliseconds: 300));
      await settle(t);
    }

    // Klang nur in den Hall: an seiner Stelle nicht mehr zu hören → Hinweis am Knoten
    await wire('obj:wellen', 'n6');
    expect(find.text('nicht auf der Bühne'), findsOneWidget);
    // Summe aus dem Hall hat keine Position: die Bühne nimmt sie nicht
    await wire('n6', 'stage');
    expect(l.graph.linksInto('stage', 'snd'), isEmpty);
    // Gruppe: beide Klänge → Filter/Pegel → Bühne
    await wire('obj:moewen', 'n5');
    await wire('obj:wellen', 'n5');
    await wire('n5', 'stage');
    expect(l.graph.linksInto('n5', 'snd').length, 2);
    expect(l.graph.linksInto('stage', 'snd').single['from'], ['n5', 'snd']);
    expect(find.text('nicht auf der Bühne'), findsNothing);
    // Mischer zeigt den Fader als Trim
    await t.tap(find.text('Mischer'));
    await settle(t);
    expect(find.textContaining('Trim zum Graphen'), findsOneWidget);
    // Gruppen-Fader: Streifen für n5 mit beiden Klängen, M schaltet die Gruppe im Graphen stumm
    final grp = find.byKey(const Key('grp-n5'));
    expect(grp, findsOneWidget);
    expect(
        find.descendant(
            of: grp, matching: find.textContaining('moewen, wellen')),
        findsOneWidget);
    await t.tap(find.descendant(of: grp, matching: find.text('Stumm')));
    await settle(t);
    expect(lastDoc(l)['nodes'].firstWhere((n) => n['id'] == 'n5')['p']['mute'],
        true);
    // Fader ohne Verbindung in den Pegel stellt den Pegel des Knotens; verbunden wird er zum Trim
    await t.drag(find.descendant(of: grp, matching: find.byType(VFader)),
        const Offset(0, 60));
    await settle(t);
    final p5 = lastDoc(l)['nodes'].firstWhere((n) => n['id'] == 'n5')['p'];
    expect(p5['gain'], lessThan(0));
    expect(p5['trim'], isNull);
    // umbenennen: Name im Mischer und als Titel im Graphen
    await t.tap(
        find.descendant(of: grp, matching: find.byIcon(Icons.edit_outlined)));
    await settle(t);
    await t.enterText(find.byKey(const Key('grp-name')), 'Chor');
    await t.tap(find.text('OK'));
    await settle(t);
    expect(find.descendant(of: grp, matching: find.textContaining('Chor')),
        findsOneWidget);
    expect(lastDoc(l)['nodes'].firstWhere((n) => n['id'] == 'n5')['p']['name'],
        'Chor');
    // Mischer-Änderungen gehen ins gemeinsame Rückgängig: Name, Fader, Stumm
    expect(l.graphUndo.length, greaterThanOrEqualTo(3));
    await t.tap(find.text('Graph'));
    await settle(t);
    expect(find.text('Chor'), findsOneWidget);
    await t.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
    await t.sendKeyEvent(LogicalKeyboardKey.keyZ);
    await t.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
    await settle(t);
    expect(find.text('Chor'), findsNothing);
    expect(lastDoc(l)['nodes'].firstWhere((n) => n['id'] == 'n5')['p']['name'],
        isNull);
  });

  testWidgets(
      'Graph: Plugin-Knoten – Plugin wählen, Regler freigeben, je Stimme',
      (t) async {
    final l = graphFed();
    final doc = jsonDecode(l.graph.toJson()) as Map<String, dynamic>;
    (doc['nodes'] as List).add({
      'id': 'n7',
      'type': 'vst',
      'p': {'mix': 1, 'bypass': 0, 'voices': false},
      'ux': 620,
      'uy': 0
    });
    (doc['ui'] as Map).addAll(<String, dynamic>{
      'stage': [900, 0]
    });
    l.handle('/graph/state', [jsonEncode(doc), '']);
    l.handle('/setup/plugins', [
      jsonEncode([
        {
          'key': 'Dragonfly Hall Reverb.vst3',
          'name': 'Dragonfly Hall Reverb',
          'vendor': 'x',
          'category': 'Fx|Reverb|Stereo',
          'editor': true
        },
        {
          'key': 'Limiter Stereo.vst3',
          'name': 'Limiter Stereo',
          'vendor': 'y',
          'category': 'Fx|Dynamics|Stereo',
          'editor': false
        },
      ])
    ]);
    await open(t, l);
    expect(find.text('Plugin (VST3)'), findsOneWidget);
    // Plugin wählen: Liste mit Suche, nach Kategorie gruppiert
    await t.tap(find.byKey(const Key('act:n7:plugin')));
    await settle(t);
    expect(find.text('REVERB'), findsOneWidget);
    await t.enterText(find.byKey(const Key('addSearch')), 'drag');
    await settle(t);
    expect(find.byKey(const Key('add:Limiter Stereo.vst3')), findsNothing);
    await t.tap(find.byKey(const Key('add:Dragonfly Hall Reverb.vst3')));
    await settle(t);
    expect(
        nodeOf(lastDoc(l), 'n7')['p']['plugin'], 'Dragonfly Hall Reverb.vst3');
    expect(find.text('öffnet …'), findsOneWidget);
    // der Server meldet das geöffnete Plugin
    void fx(double decay) => l.handle('/state/fx', [
          jsonEncode({
            'room': [],
            'ag:n7': [
              {
                'fid': 'p',
                'key': 'Dragonfly Hall Reverb.vst3',
                'ready': true,
                'failed': false,
                'editor': true,
                'latency': 240,
                'voices': 0,
                'touched': [15],
                'params': [
                  for (var i = 0; i < 18; i++)
                    [
                      i == 15 ? 'Decay' : (i == 3 ? 'Size' : 'Regler $i'),
                      i == 15 ? decay : 0.5
                    ]
                ]
              }
            ]
          })
        ]);
    fx(0.7);
    l.notifyListeners();
    await settle(t);
    expect(find.text('Latenz 5 ms'), findsOneWidget);
    // Regler freigeben: im Fenster bewegte zuerst, Suche, Haken
    await t.tap(find.byKey(const Key('act:n7:expose')));
    await settle(t);
    expect(find.text('bewegt'), findsOneWidget);
    await t.tap(find.byKey(const Key('expose:15')));
    await t.enterText(find.byKey(const Key('exposeSearch')), 'size');
    await settle(t);
    expect(find.byKey(const Key('expose:15')), findsNothing);
    await t.tap(find.byKey(const Key('expose:3')));
    await settle(t);
    await t.tap(find.byKey(const Key('exposeOk')));
    await settle(t);
    expect(nodeOf(lastDoc(l), 'n7')['p']['show'], [15, 3]);
    // freigegebener Regler: Feld am Knoten, der Wert geht ans Plugin (nicht ins Dokument)
    l.sent.clear();
    await t.drag(
        find.byKey(const Key('f:n7:fx.p.15')).first, const Offset(40, 0));
    await settle(t);
    final sets = l.sent.where((s) => s.startsWith('/ag/n7/fx ')).toList();
    expect(sets, isNotEmpty);
    final last = jsonDecode(sets.last.substring('/ag/n7/fx '.length)) as List;
    expect(last.sublist(0, 3), ['param', 'p', 15]);
    expect(last[3], greaterThan(0.7));
    expect(l.sent.where((s) => s.startsWith('/graph/set ')), isEmpty);
    // … und bekommt einen Anschluss: Schwingung → Decay
    final p = sock('n2', true, 'val'), q = sock('n7', false, 'fx.p.15');
    await t.timedDragFrom(p, q - p, const Duration(milliseconds: 300));
    await settle(t);
    expect(l.graph.linkInto('n7', 'fx.p.15')!['from'], ['n2', 'val']);
    // Freigabe zurücknehmen löst die Verbindung
    await t.tap(find.byKey(const Key('act:n7:expose')));
    await settle(t);
    await t.tap(find.byKey(const Key('expose:15')));
    await settle(t);
    await t.tap(find.byKey(const Key('exposeOk')));
    await settle(t);
    expect(nodeOf(lastDoc(l), 'n7')['p']['show'], [3]);
    expect(l.graph.linkInto('n7', 'fx.p.15'), isNull);
    // Fenster
    l.sent.clear();
    await t.tap(find.byKey(const Key('act:n7:editor')));
    await settle(t);
    expect(l.sent.single, '/ag/n7/fx ${jsonEncode(['editor', 'p', 1])}');
    // Summe: an die Bühne geht nichts; „je Stimme“: der Klang behält seine Position
    Future<void> wire(String a, String b) async {
      final p = sock(a, true, 'snd'), q = sock(b, false, 'snd');
      await t.timedDragFrom(p, q - p, const Duration(milliseconds: 300));
      await settle(t);
    }

    await wire('obj:moewen', 'n7');
    await wire('n7', 'stage');
    expect(l.graph.linksInto('stage', 'snd'), isEmpty);
    await t.tap(find.byKey(const Key('f:n7:voices')).first);
    await settle(t);
    expect(nodeOf(lastDoc(l), 'n7')['p']['voices'], true);
    await wire('n7', 'stage');
    expect(l.graph.linksInto('stage', 'snd').single['from'], ['n7', 'snd']);
  });

  testWidgets('Graph: Sidechain am Plugin-Knoten addiert, Schleife abgelehnt',
      (t) async {
    final l = graphFed();
    final doc = jsonDecode(l.graph.toJson()) as Map<String, dynamic>;
    (doc['nodes'] as List).addAll([
      {
        'id': 'n7',
        'type': 'vst',
        'p': {'plugin': 'Hall.vst3', 'voices': false},
        'ux': 620,
        'uy': 0
      },
      {'id': 'n8', 'type': 'echo', 'p': {}, 'ux': 620, 'uy': 520},
    ]);
    (doc['ui'] as Map)['obj:wellen'] = [0, 480];
    l.handle('/graph/state', [jsonEncode(doc), '']);
    l.handle('/setup/plugins', [
      jsonEncode([
        {
          'key': 'Hall.vst3',
          'name': 'Hall',
          'vendor': 'x',
          'category': 'Fx',
          'editor': false,
          'sidechain': false
        },
        {
          'key': 'Comp.vst3',
          'name': 'Comp',
          'vendor': 'x',
          'category': 'Fx',
          'editor': false,
          'sidechain': true
        },
      ])
    ]);
    void fx(String key) => l.handle('/state/fx', [
          jsonEncode({
            'room': [],
            'ag:n7': [
              {
                'fid': 'p',
                'key': key,
                'ready': true,
                'failed': false,
                'editor': false,
                'latency': 0,
                'voices': 0,
                'touched': [],
                'params': []
              }
            ]
          })
        ]);
    fx('Hall.vst3');
    await open(t, l);
    Future<void> wire(String a, String b, String to) async {
      final p = sock(a, true, 'snd'), q = sock(b, false, to);
      await t.timedDragFrom(p, q - p, const Duration(milliseconds: 300));
      await settle(t);
    }

    expect(find.text('Sidechain'), findsOneWidget);
    await wire('obj:moewen', 'n7', 'sc');
    await wire('obj:wellen', 'n7', 'sc');
    expect(l.graph.linksInto('n7', 'sc').length, 2, reason: 'Ton addiert');
    expect(find.text('Plugin hat keinen Sidechain-Eingang'), findsOneWidget);
    // n7 → n8, dann n8 → Sidechain von n7 wäre eine Schleife
    await wire('n7', 'n8', 'snd');
    await wire('n8', 'n7', 'sc');
    expect(l.graph.linksInto('n7', 'sc').length, 2);
    // Plugin mit zweitem Eingang: kein Hinweis
    final d2 = jsonDecode(l.graph.toJson()) as Map<String, dynamic>;
    nodeOf(d2, 'n7')['p']['plugin'] = 'Comp.vst3';
    l.handle('/graph/state', [jsonEncode(d2), '']);
    fx('Comp.vst3');
    l.notifyListeners();
    await settle(t);
    expect(find.text('Plugin hat keinen Sidechain-Eingang'), findsNothing);
  });

  test('Timeline: Kurve rechnet wie der Kern (weich, gerade, Stufe, Schleife)',
      () {
    final keys = [
      [0, 0, 'lin'],
      [10, 1, 'smooth'],
      [20, 0, 'hold'],
    ];
    expect(curveEval(keys, 5, 30, true), closeTo(0.5, 1e-9));
    expect(curveEval(keys, 15, 30, true),
        closeTo(0.5, 1e-9)); // weich: Mitte = halber Weg
    expect(curveEval(keys, 12, 30, true),
        greaterThan(0.9)); // weich löst sich langsam (gerade: 0,8)
    expect(
        curveEval(keys, 25, 30, true), 0); // Stufe hält bis zum Schleifenende
    expect(
        curveEval([
          [5, 2, 'lin'],
          [15, 4, 'lin']
        ], 0, 20, true),
        closeTo(3, 1e-9));
    expect(
        curveEval([
          [5, 2, 'lin'],
          [15, 4, 'lin']
        ], 0, 20, false),
        2);
    expect(
        curveEval([
          [5, 2, 'lin'],
          [15, 4, 'lin']
        ], 18, 20, false),
        4);
  });

  testWidgets('Timeline: Spuren, Abspielen, Springen, Länge', (t) async {
    final l = graphFed();
    final doc = jsonDecode(l.graph.toJson()) as Map<String, dynamic>;
    (doc['nodes'] as List).add({
      'id': 'n9',
      'type': 'curve',
      'p': {
        'keys': [
          [0, -60, 'smooth'],
          [30, 0, 'smooth']
        ]
      },
      'ux': 0,
      'uy': 420
    });
    (doc['links'] as List).add({
      'from': ['n9', 'val'],
      'to': ['obj:moewen', 'gain']
    });
    l.handle('/graph/state', [jsonEncode(doc), '']);
    l.handle('/state/tl', [12.5, 60, 0]);
    await open(t, l);
    // Kurve mit Ziel und Bereich des Reglers, Schwingung mit ihrer Periode, Kreisen ebenso
    expect(find.byKey(const Key('lane:n9')), findsOneWidget);
    expect(find.text('moewen · Pegel'), findsOneWidget);
    expect(find.byKey(const Key('lane:n2')), findsOneWidget);
    expect(find.textContaining('· 10 s'), findsOneWidget);
    expect(find.text('0:12.5'), findsOneWidget);
    // Abspielen: Knopf und Leertaste
    l.sent.clear();
    await t.tap(find.byKey(const Key('tlPlay')));
    await settle(t);
    expect(l.sent.last, '/tl/play [1]');
    expect(l.tlPlaying, true);
    await t.sendKeyEvent(LogicalKeyboardKey.space);
    await settle(t);
    expect(l.sent.last, '/tl/play [0]');
    // Lineal: Klick springt
    final ruler = find.byKey(const Key('tlRuler'));
    final r = t.getRect(ruler);
    await t.tapAt(Offset(r.left + r.width / 4, r.center.dy));
    await settle(t);
    final seek = l.sent.lastWhere((x) => x.startsWith('/tl/seek '));
    expect((jsonDecode(seek.substring(9)) as List)[0], closeTo(15, 0.5));
    // Länge: Feld ziehen ändert die Schleife im Dokument
    await t.drag(find.byKey(const Key('tlLen')), const Offset(-60, 0));
    await settle(t);
    expect(lastDoc(l)['len'], lessThan(60));
    // Periode ziehen: Schwingung n2 bekommt eine kürzere Dauer
    final lane = t.getRect(find.byKey(const Key('lane:n2')));
    final from = Offset(lane.left + 150 + 60, lane.center.dy);
    await t.timedDragFrom(
        from, const Offset(-30, 0), const Duration(milliseconds: 300));
    await settle(t);
    final per = nodeOf(lastDoc(l), 'n2')['p']['period'] as num;
    expect(per, lessThan(10));
    expect(st.sel, {'n2'});
  });

  testWidgets(
      'Timeline: Zoom und Ausschnitt (Strg+Mausrad, Umschalt, Lineal, Pos1, zwei Finger)',
      (t) async {
    final l = graphFed();
    await open(t, l);
    await t.tap(find.byKey(const Key('tlAdd')));
    await settle(t);
    final id = st.sel.single;
    final len = l.graph.len;
    expect(st.tlView(), (0.0, len));
    expect(find.byKey(const Key('tlAll')), findsNothing);
    final area = t.getRect(find.byKey(Key('lane:$id')));
    final w = area.width - 150;
    final mid = Offset(area.left + 150 + w / 2, area.center.dy);

    // Mausrad ohne Strg über den Spuren: kein Zoom
    await t.sendEventToBinding(
        PointerScrollEvent(position: mid, scrollDelta: const Offset(0, -200)));
    await settle(t);
    expect(st.tlView(), (0.0, len));
    // Strg+Mausrad: hinein um die Maus – die Zeit unter der Maus bleibt stehen
    await t.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
    await t.sendEventToBinding(
        PointerScrollEvent(position: mid, scrollDelta: const Offset(0, -400)));
    await t.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
    await settle(t);
    var (a, b) = st.tlView();
    expect(b - a, lessThan(len * 0.7));
    expect((a + b) / 2, closeTo(len / 2, 0.01));
    expect(find.byKey(const Key('tlAll')), findsOneWidget);
    // Doppelklick setzt den Punkt an der Zeit des Ausschnitts
    final x = area.left + 150 + w * 0.25;
    await t.tapAt(Offset(x, area.top + 20));
    await t.pump(const Duration(milliseconds: 50));
    await t.tapAt(Offset(x, area.top + 20));
    await settle(t);
    final keys = l.graph.node(id)!['p']['keys'] as List;
    expect(keys.map((k) => gnum((k as List)[0])),
        contains(closeTo(a + (b - a) * 0.25, 0.05)));
    // Umschalt+Mausrad: schiebt, Breite bleibt
    final span = b - a;
    await t.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
    await t.sendEventToBinding(
        PointerScrollEvent(position: mid, scrollDelta: const Offset(0, 100)));
    await t.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
    await settle(t);
    final (a2, b2) = st.tlView();
    expect(b2 - a2, closeTo(span, 1e-6));
    expect(a2, greaterThan(a));
    // Pos1 über der Timeline: ganze Schleife; über dem Graphen bleibt die Timeline, wie sie ist
    final ruler = t.getRect(find.byKey(const Key('tlRuler')));
    await t.sendEventToBinding(PointerScrollEvent(
        position: ruler.center, scrollDelta: const Offset(0, -400)));
    await settle(t);
    expect(st.tlZoomed, isTrue,
        reason: 'Mausrad über dem Lineal zoomt ohne Strg');
    final gesture = await t.createGesture(kind: PointerDeviceKind.mouse);
    await gesture.addPointer(location: mid);
    await gesture.moveTo(mid);
    await t.pump();
    await t.sendKeyEvent(LogicalKeyboardKey.home);
    await settle(t);
    expect(st.tlView(), (0.0, len));
    await gesture.removePointer();
    // zwei Finger auf dem Lineal auseinander: hinein
    final c = ruler.center;
    final f1 = await t.startGesture(c - const Offset(40, 0), pointer: 7);
    final f2 = await t.startGesture(c + const Offset(40, 0), pointer: 8);
    for (var i = 1; i <= 5; i++) {
      await f1.moveTo(c - Offset(40.0 + i * 20, 0));
      await f2.moveTo(c + Offset(40.0 + i * 20, 0));
      await t.pump(const Duration(milliseconds: 16));
    }
    await f1.up();
    await f2.up();
    await settle(t);
    (a, b) = st.tlView();
    // Breite schrumpft wie der Fingerabstand wächst (die Geste beginnt erst nach der Ziehschwelle)
    expect(b - a, inInclusiveRange(len * 80 / 280, len * 120 / 280 + 0.01));
    // „Alles zeigen“
    await t.tap(find.byKey(const Key('tlAll')));
    await settle(t);
    expect(st.tlView(), (0.0, len));
  });

  testWidgets(
      'Timeline: Rahmenauswahl über Spuren, Umschalt+Klick, gemeinsam ziehen, T, X, Esc',
      (t) async {
    final l = graphFed();
    await open(t, l);
    await t.tap(find.byKey(const Key('tlAdd')));
    await settle(t);
    final a = st.sel.single;
    await t.tap(find.byKey(const Key('tlAdd')));
    await settle(t);
    final b = st.sel.single;
    final len = l.graph.len;
    // die zweite Kurve liegt nicht auf der ersten
    final na = l.graph.node(a)!, nb = l.graph.node(b)!;
    final ra0 = st.layout.box(a)!.rect, rb0 = st.layout.box(b)!.rect;
    expect(ra0.overlaps(rb0), isFalse, reason: '$ra0 / $rb0');
    expect(na['ux'], nb['ux']);
    List keys(String id) => l.graph.node(id)!['p']['keys'] as List;
    // je Kurve ein dritter Punkt bei 40 s
    for (final id in [a, b]) {
      keys(id).add([40.0, 0.5, 'smooth']);
    }
    l.commitGraph(now: true);
    await settle(t);
    Offset at(String id, double sec, double v) {
      final r = t.getRect(find.byKey(Key('lane:$id')));
      final w = r.width - 150;
      return Offset(
          r.left + 150 + sec / len * w, r.top + 6 + (1 - v) * (r.height - 12));
    }

    // Rahmen von der freien Stelle oben links bei 20 s über beide Spuren bis hinter 40 s: die Punkte bei 30 s
    // (Wert 1) und 40 s beider Kurven
    final ra = t.getRect(find.byKey(Key('lane:$a'))),
        rb = t.getRect(find.byKey(Key('lane:$b')));
    final top = math.min(ra.top, rb.top) + 2,
        bottom = math.max(ra.bottom, rb.bottom) - 2;
    final from = Offset(at(a, 20, 0).dx, top),
        to = Offset(at(a, 45, 0).dx, bottom);
    final gsture = await t.startGesture(from);
    for (var i = 1; i <= 6; i++) {
      await gsture.moveTo(Offset.lerp(from, to, i / 6)!);
      await t.pump(const Duration(milliseconds: 16));
    }
    expect(find.byKey(const Key('tlBox')), findsOneWidget);
    await gsture.up();
    await settle(t);
    expect(find.byKey(const Key('tlBox')), findsNothing);
    expect(st.tlSel.length, 4);
    expect(st.tlSel.any((k) => identical(k, keys(a)[0])), isFalse);

    // Umschalt+Klick nimmt den Punkt bei 0 s von a dazu, nochmal heraus
    await t.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
    await t.tapAt(at(a, 0, 0));
    await t.pump(const Duration(milliseconds: 400));
    expect(st.tlSel.length, 5);
    await t.tapAt(at(a, 0, 0));
    await t.pump(const Duration(milliseconds: 400));
    await t.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
    await settle(t);
    expect(st.tlSel.length, 4);

    // einen gewählten Punkt ziehen: alle vier wandern um dieselbe Zeit
    final before = [
      for (final id in [a, b])
        for (final k in keys(id)) gnum((k as List)[0])
    ];
    await t.timedDragFrom(
        at(a, 40, 0.5),
        Offset(at(a, 45, 0.5).dx - at(a, 40, 0.5).dx, 0),
        const Duration(milliseconds: 300));
    await settle(t);
    final ta = [for (final k in keys(a)) gnum((k as List)[0])];
    final tb = [for (final k in keys(b)) gnum((k as List)[0])];
    expect(ta[0], before[0], reason: 'ungewählter Punkt bleibt');
    expect(ta[1] - before[1], closeTo(5, 0.6));
    expect(ta[2] - before[2], closeTo(5, 0.6));
    expect(tb[1] - before[4], closeTo(ta[1] - before[1], 0.01));
    expect(tb[2] - before[5], closeTo(ta[2] - before[2], 0.01));
    expect(st.tlSel.length, 4);

    // T: Übergang für alle gewählten
    await t.sendKeyEvent(LogicalKeyboardKey.keyT);
    await settle(t);
    for (final id in [a, b]) {
      expect(
          [for (final k in keys(id).skip(1)) (k as List)[2]], ['lin', 'lin']);
      expect((keys(id)[0] as List)[2], 'smooth');
    }
    // X löscht alle gewählten, in jeder Kurve bleibt mindestens einer; Rückgängig bringt sie wieder
    await t.sendKeyEvent(LogicalKeyboardKey.keyX);
    await settle(t);
    expect(keys(a).length, 1);
    expect(keys(b).length, 1);
    expect(st.tlSel, isEmpty);
    await t.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
    await t.sendKeyEvent(LogicalKeyboardKey.keyZ);
    await t.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
    await settle(t);
    expect(keys(a).length, 3);
    // Esc hebt die Auswahl auf
    await t.tapAt(at(a, 0, 0));
    await settle(t);
    expect(st.tlSel.length, 1);
    await t.sendKeyEvent(LogicalKeyboardKey.escape);
    await settle(t);
    expect(st.tlSel, isEmpty);
    expect(st.tlKey, isNull);
  });

  testWidgets('Timeline: Kurvenpunkte setzen, ziehen, Übergang, löschen',
      (t) async {
    final l = graphFed();
    await open(t, l);
    // „+ Kurve“ legt eine Kurve mit zwei Punkten an und wählt sie
    await t.tap(find.byKey(const Key('tlAdd')));
    await settle(t);
    final id = st.sel.single;
    expect(l.graph.node(id)!['type'], 'curve');
    List keys() => nodeOf(lastDoc(l), id)['p']['keys'] as List;
    expect(keys().length, 2);
    final area = t.getRect(find.byKey(Key('lane:$id')));
    final w = area.width - 150, len = l.graph.len;
    Offset at(double sec, double v) => Offset(area.left + 150 + sec / len * w,
        area.top + 6 + (1 - v) * (area.height - 12 - 1));
    // Doppelklick auf eine freie Stelle: neuer (weicher) Punkt, nach der Zeit einsortiert
    await t.tapAt(at(15, 0.8));
    await t.pump(const Duration(milliseconds: 50));
    await t.tapAt(at(15, 0.8));
    await settle(t);
    expect(keys().length, 3);
    expect((keys()[1] as List)[0], closeTo(15, 0.5));
    expect((keys()[1] as List)[2], 'smooth');
    expect(st.tlKey, (id, 1));
    // Punkt ziehen: Zeit und Wert folgen
    await t.timedDragFrom(
        at(15, 0.8), const Offset(60, 20), const Duration(milliseconds: 300));
    await settle(t);
    final moved = keys()[1] as List;
    expect(moved[0], greaterThan(15));
    expect(moved[1], lessThan(0.8));
    // T wechselt den Übergang (weich → gerade), X löscht nur den Punkt, nicht den Knoten
    await t.sendKeyEvent(LogicalKeyboardKey.keyT);
    await settle(t);
    expect((keys()[1] as List)[2], 'lin');
    await t.sendKeyEvent(LogicalKeyboardKey.keyX);
    await settle(t);
    expect(keys().length, 2);
    expect(l.graph.node(id), isNotNull);
    expect(st.tlKey, isNull);
    // Rechtsklick auf einen Punkt: Menü mit Übergang
    await t.tapAt(at(0, 0), buttons: kSecondaryButton);
    await settle(t);
    await t.tap(find.byKey(const Key('interp:hold')));
    await settle(t);
    expect((keys()[0] as List)[2], 'hold');
    // Strg+Z holt den gelöschten Punkt zurück
    await t.tapAt(at(0, 0));
    await settle(t);
    await t.sendKeyEvent(LogicalKeyboardKey.escape);
    await t.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
    await t.sendKeyEvent(LogicalKeyboardKey.keyZ);
    await t.sendKeyEvent(LogicalKeyboardKey.keyZ);
    await t.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
    await settle(t);
    expect((l.graph.node(id)!['p']['keys'] as List).length, 3);
  });

  test('Bézier rechnet wie der Kern (bez_eval, gleiche Zahlen)', () {
    final o = [
      [
        0,
        0,
        'bez',
        [3, 2]
      ],
      [
        10,
        1,
        'lin',
        [1, 0],
        [-3, 0.5]
      ]
    ];
    expect(curveEval(o, 2.5, 20, false), closeTo(1.094973, 1e-5));
    expect(curveEval(o, 5, 20, false), closeTo(1.4375, 1e-5));
    expect(curveEval(o, 8, 20, false), closeTo(1.291405, 1e-5));
    expect(
        curveEval([
          [2, 0, 'lin'],
          [
            8,
            1,
            'bez',
            [1, 0]
          ]
        ], 1, 10, true),
        closeTo(0.144194, 1e-5));
    // ohne Griffe: flach an den Enden, Mitte halber Weg
    final flat = [
      [0, 0, 'bez'],
      [10, 1, 'lin']
    ];
    expect(curveEval(flat, 5, 20, false), closeTo(0.5, 1e-9));
    expect(curveEval(flat, 1, 20, false), lessThan(0.05));
    // Griffe: aus nur bei Bézier, ein nur nach einem Bézier-Punkt
    expect(tlHandles(flat, 0, 20).keys, [3]);
    expect(tlHandles(flat, 0, 20)[3], (10 / 3, 0.0));
    expect(tlHandles(flat, 1, 20).keys, [4]);
  });

  testWidgets('Timeline: Bézier-Griffe ziehen (ausgerichtet), zurücksetzen',
      (t) async {
    final l = graphFed();
    await open(t, l);
    await t.tap(find.byKey(const Key('tlAdd')));
    await settle(t);
    final id = st.sel.single;
    l.graph.node(id)!['p']['keys'] = [
      [0.0, 0.0, 'bez'],
      [30.0, 1.0, 'bez']
    ];
    l.commitGraph(now: true);
    await settle(t);
    List key0() => (nodeOf(lastDoc(l), id)['p']['keys'] as List)[0] as List;
    final area = t.getRect(find.byKey(Key('lane:$id')));
    final w = area.width - 150, len = l.graph.len;
    Offset at(double sec, double v) => Offset(area.left + 150 + sec / len * w,
        area.top + 6 + (1 - v) * (area.height - 12));
    // Punkt wählen: Griff „aus“ liegt ein Drittel des Abschnitts weiter, flach
    await t.tapAt(at(0, 0.02));
    await settle(t);
    expect(st.tlKey, (id, 0));
    // Griff nach oben ziehen: aus bekommt einen Wert, ein (vor dem Punkt) zeigt in die Gegenrichtung
    await t.timedDragFrom(
        at(10, 0), const Offset(0, -30), const Duration(milliseconds: 300));
    await settle(t);
    final k = key0();
    expect(k.length, 5);
    expect((k[3] as List)[0], closeTo(10, 0.5));
    expect((k[3] as List)[1], greaterThan(0.2));
    expect((k[4] as List)[0], lessThan(0));
    expect((k[4] as List)[1], lessThan(0), reason: 'Gegengriff ausgerichtet');
    // die Kurve steigt jetzt schneller an als ohne Griff
    final ks = nodeOf(lastDoc(l), id)['p']['keys'] as List;
    expect(
        curveEval(ks, 5, len, true),
        greaterThan(curveEval([
          [0.0, 0.0, 'bez'],
          [30.0, 1.0, 'bez']
        ], 5, len, true)));
    // Menü: Griffe zurücksetzen
    await t.tapAt(at(0, 0.02), buttons: kSecondaryButton);
    await settle(t);
    await t.tap(find.byKey(const Key('keyFlat')));
    await settle(t);
    expect(key0().length, 3);
    // T wechselt weiter: Bézier → weich
    await t.tapAt(at(0, 0.02));
    await settle(t);
    await t.sendKeyEvent(LogicalKeyboardKey.keyT);
    await settle(t);
    expect(key0()[2], 'smooth');
  });

  testWidgets(
      'Timeline: Kurven auf dasselbe Ziel in einer Spur, einzeln zeigen',
      (t) async {
    final l = graphFed();
    final doc = jsonDecode(l.graph.toJson()) as Map<String, dynamic>;
    for (final (id, sock, keys) in [
      (
        'n8',
        'gain',
        [
          [0, -60, 'lin'],
          [30, 0, 'lin']
        ]
      ),
      (
        'n9',
        'density',
        [
          [0, 1, 'lin'],
          [30, 0, 'lin']
        ]
      ),
    ]) {
      (doc['nodes'] as List).add({
        'id': id,
        'type': 'curve',
        'p': {'keys': keys},
        'ux': 0,
        'uy': id == 'n8' ? 420 : 560
      });
      (doc['links'] as List).add({
        'from': [id, 'val'],
        'to': ['obj:moewen', sock]
      });
    }
    l.handle('/graph/state', [jsonEncode(doc), '']);
    await open(t, l);
    // eine Spur für beide, je Kurve ein Name im Kopf
    expect(find.byKey(const Key('lane:to:obj:moewen')), findsOneWidget);
    expect(find.byKey(const Key('lane:n8')), findsNothing);
    expect(find.byKey(const Key('tlCurve:n8')), findsOneWidget);
    expect(find.byKey(const Key('tlCurve:n9')), findsOneWidget);
    // Punkt der zweiten Kurve antippen (Dichte 1 bei 0 s, oben): wählt n9
    final r = t.getRect(find.byKey(const Key('lane:to:obj:moewen')));
    final w = r.width - 150;
    await t.tapAt(Offset(r.left + 150 + 1, r.top + 7));
    await settle(t);
    expect(st.tlKey, ('n9', 0));
    expect(st.sel, {'n9'});
    // Name im Kopf wählt die Kurve; Doppelklick setzt den Punkt in sie
    await t.tap(find.byKey(const Key('tlCurve:n8')));
    await settle(t);
    expect(st.sel, {'n8'});
    final p = Offset(r.left + 150 + 45 / l.graph.len * w, r.center.dy);
    await t.tapAt(p);
    await t.pump(const Duration(milliseconds: 50));
    await t.tapAt(p);
    await settle(t);
    expect((nodeOf(lastDoc(l), 'n8')['p']['keys'] as List).length, 3);
    expect((nodeOf(lastDoc(l), 'n9')['p']['keys'] as List).length, 2);
    // einzeln zeigen und wieder zusammen
    await t.tap(find.byKey(const Key('tlStack:obj:moewen')));
    await settle(t);
    expect(find.byKey(const Key('lane:n8')), findsOneWidget);
    expect(find.byKey(const Key('lane:n9')), findsOneWidget);
    await t.tap(find.byKey(const Key('tlStack:obj:moewen')).first);
    await settle(t);
    expect(find.byKey(const Key('lane:to:obj:moewen')), findsOneWidget);
  });

  testWidgets(
      'Timeline: Marker setzen, ziehen, anspringen, umbenennen, löschen',
      (t) async {
    final l = graphFed();
    l.handle('/state/tl', [12.0, 60, 0]);
    await open(t, l);
    List marks() => (lastDoc(l)['ui'] as Map)['markers'] as List;
    // Knopf: Marker an der Abspielstelle
    await t.tap(find.byKey(const Key('tlMarker')));
    await settle(t);
    expect(marks().length, 1);
    expect((marks()[0] as List)[0], closeTo(12, 0.1));
    expect((marks()[0] as List)[1], 'M1');
    // M über der Timeline setzt einen zweiten (Maus über den Spuren)
    l.handle('/state/tl', [40.0, 60, 0]);
    final ruler = t.getRect(find.byKey(const Key('tlRuler')));
    final ptr = TestPointer(1, PointerDeviceKind.mouse);
    await t.sendEventToBinding(ptr.hover(ruler.center + const Offset(0, 40)));
    await settle(t);
    await t.sendKeyEvent(LogicalKeyboardKey.keyM);
    await settle(t);
    expect(marks().length, 2);
    expect((marks()[1] as List)[1], 'M2');
    double x(double sec) => ruler.left + sec / l.graph.len * ruler.width;
    // Marker M1 ziehen nach 20 s
    await t.timedDragFrom(Offset(x(12), ruler.center.dy),
        Offset(x(20) - x(12), 0), const Duration(milliseconds: 300));
    await settle(t);
    expect((marks()[0] as List)[0], closeTo(20, 0.5));
    // Klick neben den Marker springt genau auf ihn
    final m1 = (marks()[0] as List)[0];
    l.sent.clear();
    await t.tapAt(Offset(x(20) + 4, ruler.center.dy));
    await settle(t);
    final seek = l.sent.lastWhere((s) => s.startsWith('/tl/seek '));
    expect((jsonDecode(seek.substring(9)) as List)[0], m1);
    // Rechtsklick: umbenennen
    await t.tapAt(Offset(x(20), ruler.center.dy), buttons: kSecondaryButton);
    await settle(t);
    await t.tap(find.byKey(const Key('markRename')));
    await settle(t);
    await t.enterText(find.byKey(const Key('markName')), 'Auftritt');
    await t.tap(find.byKey(const Key('markOk')));
    await settle(t);
    expect((marks()[0] as List)[1], 'Auftritt');
    // löschen und rückgängig
    await t.tapAt(Offset(x(20), ruler.center.dy), buttons: kSecondaryButton);
    await settle(t);
    await t.tap(find.byKey(const Key('markDelete')));
    await settle(t);
    expect(marks().length, 1);
    await t.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
    await t.sendKeyEvent(LogicalKeyboardKey.keyZ);
    await t.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
    await settle(t);
    expect((l.graph.ui['markers'] as List).length, 2);
  });

  testWidgets(
      'Graph (Handy): ohne Seitenleiste, Fläche schieben, getrennt gesperrt',
      (t) async {
    final l = graphFed();
    await open(t, l, size: const Size(420, 860));
    expect(find.byType(DragField), findsWidgets);
    expect(find.textContaining('Umschalt+A hinzufügen'), findsNothing);
    final tx = st.tx;
    await t.timedDragFrom(
      origin + const Offset(380, 600),
      const Offset(-80, 0),
      const Duration(milliseconds: 300),
    );
    await settle(t);
    expect(st.tx, lessThan(tx));
    // Mausrad zoomt
    final k = st.k;
    final ptr = TestPointer(1, PointerDeviceKind.mouse);
    await t.sendEventToBinding(ptr.hover(origin + const Offset(200, 300)));
    await t.sendEventToBinding(ptr.scroll(const Offset(0, -200)));
    await settle(t);
    expect(st.k, greaterThan(k));
    // ohne Verbindung: nichts lässt sich ändern
    l.status = LinkStatus.idle;
    l.notifyListeners();
    await settle(t);
    st.fit();
    await settle(t);
    l.sent.clear();
    await t.drag(find.byKey(const Key('f:n1:rx')), const Offset(60, 0));
    await settle(t);
    expect(l.sent, isEmpty);
    expect(l.graph.node('n1')!['p']['rx'], 8);
  });

  test('Neue Knoten-Kennung kollidiert nicht mit Verbindungen ohne Knoten', () {
    final g = GraphDoc.parse(jsonEncode({
      'nodes': [],
      'links': [
        {
          'from': ['n1', 'pos'],
          'to': ['obj:a', 'pos']
        }
      ]
    }));
    final n = g.addNode('curve', {});
    expect(n['id'], 'n2');
    g.link('n2', 'val', 'obj:a', 'gain');
    g.unlink('obj:a', 'gain');
    expect(g.node('n2'), isNull, reason: 'Kurve ohne Abnehmer fliegt mit raus');
  });
}
