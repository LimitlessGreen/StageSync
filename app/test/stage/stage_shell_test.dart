import 'dart:convert';
import 'dart:io';

import 'package:flutter/gestures.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:theatre_companion_app/showcontrol/ui/design_system/sc_theme.dart';
import 'package:theatre_companion_app/stage/mixer.dart';
import 'package:theatre_companion_app/stage/pills.dart';
import 'package:theatre_companion_app/stage/stage_link.dart';
import 'package:theatre_companion_app/stage/stage_map.dart';
import 'package:theatre_companion_app/stage/stage_shell.dart';

class FakeLink extends StageLink {
  final sent = <String>[];
  @override
  void send(String addr, [List<Object?> args = const []]) =>
      sent.add('$addr ${jsonEncode(args)}');
  @override
  Future<void>
      loadLayout() async {} // kein Netz im Test; Zonen setzt der Test selbst
  @override
  Future<void> loadCatalog() async {} // den Katalog setzt der Test selbst
  @override
  Future<Map<String, List<String>>> midiPorts() async => {
        'in': ['APC mini'],
        'out': ['APC mini', 'MA onPC']
      };
}

FakeLink fed({bool backup = false, bool standby = false}) {
  final l = FakeLink()..status = LinkStatus.connected;
  l.handle('/show/doc', [
    jsonEncode({
      'name': 'probe',
      'settings': {'patches': []},
      'cues': [
        {
          'id': 'c1',
          'type': 'audio',
          'number': '1',
          'name': 'Hafen',
          'src': 'lib:hafen',
          'gain': 0,
          'cont': 'none',
          'group': '',
          'armed': true
        },
        {
          'id': 'c2',
          'type': 'ma3',
          'number': '2',
          'name': '',
          'cmd': 'Go+ Sequence 1',
          'patch': '',
          'cont': 'none',
          'group': '',
          'armed': true,
          'notes': 'Licht auf'
        },
        {
          'id': 'c3',
          'type': 'memo',
          'number': '3',
          'name': 'Pause',
          'cont': 'none',
          'group': '',
          'armed': false
        },
      ],
    })
  ]);
  l.handle('/show/state', [
    jsonEncode({
      'playhead': 'c2',
      'active': [
        {'id': 'c1', 'state': 'run', 'el': 2.0, 'pre': 0, 'dur': -1}
      ],
      'standby': standby,
      'role': backup ? 'backup' : 'main',
      'peers': backup ? ['http://10.0.0.1:8080'] : [],
      'tc': ''
    })
  ]);
  l.handle('/state/objs', [
    'moewen',
    'src_gulls',
    'atmos',
    1,
    2,
    -4.0,
    0.3,
    0,
    0,
    0,
    1,
    20000,
    20,
    1,
    1,
    'synth',
    1
  ]);
  l.handle('/state/meta', ['hafen', 'open', -3.0, -6, 0, 15, 12.5]);
  return l;
}

bool _font = false;

/// Die echte Schrift laden: Mit der Ersatzschrift ist jedes Zeichen so breit wie hoch, und Zeilen liefen über, die
/// in der App passen.
Future<void> loadFont(WidgetTester t) async {
  if (_font) return;
  _font = true;
  await t.runAsync(() async {
    final f = FontLoader('Geist');
    for (final w in const ['Regular', 'Medium', 'SemiBold', 'Bold']) {
      f.addFont(File('assets/fonts/Geist-$w.ttf')
          .readAsBytes()
          .then(ByteData.sublistView));
    }
    await f.load();
  });
}

Future<void> pump(WidgetTester t, StageLink l,
    {Size size = const Size(420, 860)}) async {
  SharedPreferences.setMockInitialValues({});
  Pins.reset();
  await loadFont(t);
  t.view.physicalSize = size;
  t.view.devicePixelRatio = 1;
  await t.pumpWidget(ProviderScope(
    overrides: [stageLinkProvider.overrideWith((ref) => l)],
    child: Builder(
        builder: (c) =>
            MaterialApp(theme: ScTheme.build(c), home: const StageShell())),
  ));
  await t.pump(const Duration(milliseconds: 300));
}

/// pumpAndSettle geht nicht: die Ansicht zeichnet sich 5-mal je Sekunde neu
Future<void> settle(WidgetTester t) async {
  await t.pump(const Duration(milliseconds: 400));
  await t.pump(const Duration(milliseconds: 400));
}

Map<String, dynamic> lastDocS(FakeLink l) {
  final m = l.sent.lastWhere((s) => s.startsWith('/graph/set '));
  final args = jsonDecode(m.substring('/graph/set '.length)) as List;
  return jsonDecode(args[0] as String) as Map<String, dynamic>;
}

void main() {
  testWidgets('GO-Ansicht: nächster Cue, laufender Cue, GO und Alles aus',
      (t) async {
    final l = fed();
    await pump(t, l);
    expect(find.text('2  Go+ Sequence 1'), findsOneWidget);
    expect(find.text('Licht auf'), findsOneWidget);
    expect(find.text('danach: 3  Pause'), findsOneWidget);
    expect(find.text('Hafen'), findsOneWidget); // läuft
    await t.tap(find.byKey(const Key('go')));
    await t.tap(find.byKey(const Key('next')));
    await t.tap(find.byKey(const Key('out:c1')));
    // „Alles aus“ braucht zwei Drücke; ein Doppeltipp aus Versehen zählt nur einmal
    await t.tap(find.text('Alles aus'));
    await t.pump(const Duration(milliseconds: 50));
    await t.tap(find.text('Nochmal'));
    expect(l.sent.length, 3);
    await t.pump(const Duration(milliseconds: 300));
    await t.tap(find.text('Nochmal'));
    await t.pump(const Duration(milliseconds: 300));
    // allein der erste Druck läuft ab
    await t.tap(find.text('Alles aus'));
    await t.pump(const Duration(seconds: 3));
    expect(find.text('Nochmal'), findsNothing);
    expect(l.sent, [
      '/show/go ["c2"]',
      '/show/next []',
      '/show/stop ["c1",0.5]',
      '/show/panic []'
    ]);
    await t.pumpWidget(const SizedBox());
  });

  testWidgets('Menü: Show wechseln fragt bei laufenden Cues nach', (t) async {
    final l = fed();
    l.handle('/show/list', ['probe', 'premiere']);
    await pump(t, l);
    await t.tap(find.byKey(const Key('menu')));
    await settle(t);
    await t.tap(find.text('Shows …'));
    await settle(t);
    expect(find.text('geöffnet'), findsOneWidget);
    await t.tap(find.byKey(const Key('show:premiere')));
    await settle(t);
    expect(find.textContaining('Es laufen noch Cues'), findsOneWidget);
    await t.tap(find.widgetWithText(FilledButton, 'Öffnen'));
    await settle(t);
    expect(l.sent, ['/show/open ["premiere"]']);
    expect(find.text('geöffnet'), findsNothing);
    await t.pumpWidget(const SizedBox());
  });

  testWidgets('Menü: Show neu, Kopie, löschen; Namen werden geprüft',
      (t) async {
    final l = fed();
    l.active = const [];
    l.handle('/show/list', ['probe', 'premiere']);
    await pump(t, l);
    Future<void> open() async {
      await t.tap(find.byKey(const Key('menu')));
      await settle(t);
      await t.tap(find.text('Shows …'));
      await settle(t);
    }

    await open();
    // die geöffnete Show hat keinen Löschknopf
    expect(find.byKey(const Key('del:probe')), findsNothing);
    await t.tap(find.byKey(const Key('showNew')));
    await settle(t);
    expect(find.text('Name fehlt'), findsOneWidget);
    await t.enterText(find.byKey(const Key('showName')), 'Übung 1');
    await t.tap(find.byKey(const Key('showNew')));
    await settle(t);
    expect(find.textContaining('ohne Umlaute'), findsOneWidget);
    await t.enterText(find.byKey(const Key('showName')), 'premiere');
    await t.tap(find.byKey(const Key('showCopy')));
    await settle(t);
    expect(find.text('Diese Show gibt es schon'), findsOneWidget);
    expect(l.sent, isEmpty);
    await t.enterText(find.byKey(const Key('showName')), 'probe-2');
    await t.tap(find.byKey(const Key('showCopy')));
    await settle(t);
    expect(l.sent, ['/show/saveas ["probe-2"]']);
    expect(find.text('geöffnet'), findsNothing); // Dialog zu

    await open();
    await t.enterText(find.byKey(const Key('showName')), 'leer');
    await t.tap(find.byKey(const Key('showNew')));
    await settle(t);
    expect(l.sent.last, '/show/new ["leer"]');

    await open();
    await t.tap(find.byKey(const Key('del:premiere')));
    await settle(t);
    await t.tap(find.text('Abbrechen'));
    await settle(t);
    expect(l.sent.length, 2);
    await t.tap(find.byKey(const Key('del:premiere')));
    await settle(t);
    await t.tap(find.widgetWithText(FilledButton, 'Löschen'));
    await settle(t);
    expect(l.sent.last, '/show/delete ["premiere"]');
    expect(find.text('geöffnet'), findsOneWidget); // Dialog bleibt offen
    await t.pumpWidget(const SizedBox());
  });

  testWidgets('Tastenkürzel: GO, Stopp, Alles aus, Zeiger, Ansicht, Bearbeiten',
      (t) async {
    final l = fed()..undo = 1;
    await pump(t, l, size: const Size(1200, 800));
    await t.sendKeyEvent(LogicalKeyboardKey.space);
    await t.sendKeyEvent(LogicalKeyboardKey.arrowDown);
    await t.sendKeyEvent(LogicalKeyboardKey.arrowUp);
    await t.sendKeyEvent(LogicalKeyboardKey.escape);
    await t.sendKeyEvent(LogicalKeyboardKey.escape);
    expect(l.sent, [
      '/show/go ["c2"]',
      '/show/next []',
      '/show/prev []',
      '/show/stop []',
      '/show/panic []'
    ]);
    l.sent.clear();

    // 3 = Mischer: die Leertaste bleibt GO, die Pfeile gehören den Reglern
    await t.sendKeyEvent(LogicalKeyboardKey.digit3);
    await settle(t);
    expect(find.byKey(const Key('master')), findsOneWidget);
    await t.sendKeyEvent(LogicalKeyboardKey.space);
    await t.sendKeyEvent(LogicalKeyboardKey.arrowDown);
    expect(l.sent, ['/show/go ["c2"]']);
    l.sent.clear();

    // 4 = Cues: wählen, Zeiger setzen, duplizieren, rückgängig, löschen
    await t.sendKeyEvent(LogicalKeyboardKey.digit4);
    await settle(t);
    expect(find.byKey(const Key('undo')), findsOneWidget);
    await t.sendKeyEvent(LogicalKeyboardKey.delete); // nichts gewählt
    expect(l.sent, isEmpty);
    await t.tap(find.byKey(const ValueKey('cue:c3')));
    await settle(t);
    await t.sendKeyEvent(LogicalKeyboardKey.enter);
    expect(l.sent.last, '/show/playhead ["c3"]');
    await t.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
    await t.sendKeyEvent(LogicalKeyboardKey.keyD);
    final dup = jsonDecode(jsonDecode(l.sent.last.substring(9))[0]);
    expect(dup['op'], 'add');
    expect(dup['after'], 'c3');
    expect(dup['cue']['name'], 'Pause Kopie');
    await t.sendKeyEvent(LogicalKeyboardKey.keyZ);
    await t.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
    expect(l.sent.last, '/show/undo []');

    // im Textfeld gehören die Tasten dem Feld
    l.sent.clear();
    await t.tap(find.byKey(const Key('f:name')));
    await settle(t);
    await t.sendKeyEvent(LogicalKeyboardKey.space);
    await t.sendKeyEvent(LogicalKeyboardKey.delete);
    await t.sendKeyEvent(LogicalKeyboardKey.digit1);
    expect(l.sent, isEmpty);
    expect(find.byKey(const Key('f:name')),
        findsOneWidget); // Ansicht nicht gewechselt
    FocusManager.instance.primaryFocus?.unfocus();
    await settle(t);
    l.sent.clear();

    await t.sendKeyEvent(LogicalKeyboardKey.delete);
    expect(jsonDecode(jsonDecode(l.sent.last.substring(9))[0]), {
      'op': 'del',
      'ids': ['c3']
    });
    await t.pumpWidget(const SizedBox());
  });

  testWidgets('Tastenkürzel: im Mitlauf kein GO, Dialog sperrt die Tasten',
      (t) async {
    final l = fed(backup: true, standby: true);
    await pump(t, l);
    await t.sendKeyEvent(LogicalKeyboardKey.space);
    expect(l.sent, isEmpty);
    await t.pumpWidget(const SizedBox());
    final m = fed();
    await pump(t, m);
    await t.tap(find.byKey(const Key('menu')));
    await settle(t);
    await t.tap(find.text('Shows …'));
    await settle(t);
    await t.sendKeyEvent(LogicalKeyboardKey.space);
    await t.sendKeyEvent(LogicalKeyboardKey.digit3);
    await settle(t);
    expect(m.sent, isEmpty);
    expect(
        find.text('geöffnet').evaluate().isNotEmpty ||
            find.text('Shows').evaluate().isNotEmpty,
        isTrue);
    await t.pumpWidget(const SizedBox());
  });

  testWidgets('Menü: Handy verbinden zeigt QR-Code oder den Hinweis',
      (t) async {
    final l = fed();
    await pump(t, l);
    await t.tap(find.byKey(const Key('menu')));
    await settle(t);
    await t.tap(find.text('Handy verbinden …'));
    await settle(t);
    expect(find.textContaining('nur auf dem Show-Rechner'), findsOneWidget);
    await t.tap(find.text('Schließen'));
    await settle(t);

    l
      ..addrs = ['10.0.0.5', '192.168.1.7']
      ..httpPort = 8080
      ..serverName = 'pult'
      ..pin = '4711';
    expect(l.phoneLinks.first, 'stagesync://10.0.0.5:8080?pin=4711');
    await t.tap(find.byKey(const Key('menu')));
    await settle(t);
    await t.tap(find.text('Handy verbinden …'));
    await settle(t);
    expect(find.byKey(const Key('qr')), findsOneWidget);
    expect(find.text('pult · 10.0.0.5:8080'), findsOneWidget);
    await t.tap(find.widgetWithText(ChoiceChip, '192.168.1.7'));
    await settle(t);
    expect(find.text('pult · 192.168.1.7:8080'), findsOneWidget);
    await t.pumpWidget(const SizedBox());
  });

  testWidgets('Backup im Mitlauf sperrt GO und zeigt den Hinweis', (t) async {
    final l = fed(backup: true, standby: true);
    await pump(t, l);
    expect(find.textContaining('BACKUP im Mitlauf'), findsOneWidget);
    await t.tap(find.byKey(const Key('go')));
    expect(l.sent, isEmpty);
    await t.pumpWidget(const SizedBox());
  });

  testWidgets('Einstellungen: Ziel anlegen, ändern, Probe, MIDI', (t) async {
    final l = fed();
    await pump(t, l);
    await t.tap(find.byKey(const Key('menu')));
    await settle(t);
    await t.tap(find.text('Einstellungen …'));
    await settle(t);
    expect(find.textContaining('Noch kein Ziel'), findsOneWidget);
    await t.tap(find.byKey(const Key('addPatch')));
    expect(jsonDecode(jsonDecode(l.sent.single.substring(9))[0]), {
      'op': 'settings',
      'patch': {
        'patches': [
          {
            'id': 'p1',
            'name': 'grandMA3',
            'host': '192.168.1.10',
            'port': 8000,
            'prefix': ''
          }
        ]
      }
    });
    l.sent.clear();

    // der Server schickt die Show mit dem Ziel zurück
    final doc = Map<String, dynamic>.of(l.doc!);
    doc['settings'] = {
      'patches': [
        {
          'id': 'p1',
          'name': 'grandMA3',
          'host': '192.168.1.10',
          'port': 8000,
          'prefix': ''
        }
      ],
      'midiOut': 'Weg',
      'midiIn': '',
      'midiMap': {'go': 'note 1 60'},
      'mscIn': true,
      'mtcIn': false,
      'oscIn': 53000,
      'panicTime': 3.0
    };
    (doc['cues'] as List)[1]['patch'] = 'p1';
    l.handle('/show/doc', [jsonEncode(doc)]);
    l.notifyListeners();
    await settle(t);
    expect(find.text('Weg (nicht da)'), findsOneWidget);
    expect(find.text('note 1 60'), findsOneWidget);

    await t.enterText(find.byKey(const Key('prefix:p1')), 'gma3');
    await t.testTextInput.receiveAction(TextInputAction.done);
    await t.pump();
    final op = jsonDecode(jsonDecode(l.sent.single.substring(9))[0]);
    expect(op['patch']['patches'][0]['prefix'], 'gma3');
    expect(op['patch']['patches'][0]['host'], '192.168.1.10');
    l.sent.clear();

    await t.enterText(find.byKey(const Key('cmd:p1')), 'Go+ Sequence 1');
    await t.tap(find.byKey(const Key('test:p1')));
    expect(l.sent, ['/show/patchtest ["p1","Go+ Sequence 1"]']);
    l.sent.clear();

    // Ziel in Gebrauch: Nachfrage vor dem Entfernen
    await t.tap(find.byKey(const Key('del:p1')));
    await settle(t);
    expect(find.textContaining('Ein Cue nutzt dieses Ziel'), findsOneWidget);
    await t.tap(find.text('Abbrechen'));
    await settle(t);
    expect(l.sent, isEmpty);
    await t.pumpWidget(const SizedBox());
  });

  testWidgets('Einstellungen im Backup-Mitlauf gesperrt', (t) async {
    final l = fed(backup: true, standby: true);
    await pump(t, l);
    await t.tap(find.byKey(const Key('menu')));
    await settle(t);
    await t.tap(find.text('Einstellungen …'));
    await settle(t);
    expect(find.textContaining('kommen vom Hauptrechner'), findsOneWidget);
    await t.tap(find.byKey(const Key('addPatch')), warnIfMissed: false);
    expect(l.sent, isEmpty);
    await t.pumpWidget(const SizedBox());
  });

  Map<String, dynamic> lastOp(FakeLink l) {
    expect(l.sent.last, startsWith('/show/op '));
    return jsonDecode(jsonDecode(l.sent.last.substring(9))[0]);
  }

  testWidgets('Cues (breit): wählen, Felder ändern, anlegen, löschen',
      (t) async {
    final l = fed();
    l.handle('/setup/scenes', ['hafen', 'salon']);
    l.handle('/setup/sources', ['lib:hafen', 'Hafen', 'loop']);
    await pump(t, l, size: const Size(1200, 800));
    await t.tap(find.text('Cues'));
    await settle(t);
    expect(find.textContaining('Einen Cue wählen'), findsOneWidget);
    expect(find.byKey(const Key('undo')), findsOneWidget);

    // MA3-Cue wählen: Befehl ändern
    await t.tap(find.byKey(const ValueKey('cue:c2')));
    await settle(t);
    expect(find.text('MA3-Cue'), findsOneWidget);
    await t.enterText(find.byKey(const Key('f:cmd')), 'Off Sequence 2');
    await t.testTextInput.receiveAction(TextInputAction.done);
    await t.pump();
    expect(lastOp(l), {
      'op': 'set',
      'id': 'c2',
      'patch': {'cmd': 'Off Sequence 2'}
    });
    expect(l.sent.length, 1);

    // Zahl mit Komma, Zeiger setzen, Starten
    await t.enterText(find.byKey(const Key('f:pre')), '1,5');
    await t.testTextInput.receiveAction(TextInputAction.done);
    await t.pump();
    expect(lastOp(l)['patch'], {'pre': 1.5});
    await t.tap(find.byKey(const Key('ph:c3')));
    expect(l.sent.last, '/show/playhead ["c3"]');
    await t.tap(find.byKey(const Key('fire')));
    expect(l.sent.last, '/show/fire ["c2"]');

    // neuer Fade zielt auf den gewählten Cue und kommt dahinter
    l.sent.clear();
    await t.tap(find.byKey(const Key('addCue')));
    await settle(t);
    await t.tap(find.byKey(const Key('new:fade')));
    await settle(t);
    final add = lastOp(l);
    expect(add['op'], 'add');
    expect(add['after'], 'c2');
    expect(add['tag'], l.tag);
    expect(add['cue'], {
      'type': 'fade',
      'target': 'c2',
      'curve': 's',
      'name': 'Fade Go+ Sequence 1'
    });

    // der Server meldet den neuen Cue: er wird gewählt
    final doc = Map<String, dynamic>.of(l.doc!);
    doc['cues'] = [
      ...(doc['cues'] as List),
      {
        'id': 'c4',
        'type': 'scene',
        'number': '4',
        'name': '',
        'scene': 'salon',
        'fade': 3.0,
        'cont': 'none',
        'group': '',
        'armed': true
      }
    ];
    l.handle('/show/doc', [jsonEncode(doc)]);
    l.handle('/show/added', ['c4', l.tag]);
    l.notifyListeners();
    await settle(t);
    expect(find.text('Szene-Cue'), findsOneWidget);
    await t.tap(find.byKey(const Key('f:scene')));
    await settle(t);
    await t.tap(find.text('hafen').last);
    await settle(t);
    expect(lastOp(l)['patch'], {'scene': 'hafen'});

    await t.ensureVisible(find.byKey(const Key('del')));
    await t.tap(find.byKey(const Key('del')));
    await settle(t);
    expect(lastOp(l), {
      'op': 'del',
      'ids': ['c4']
    });
    expect(find.text('Notiz-Cue'), findsOneWidget); // Nachbar c3 gewählt
    await t.pumpWidget(const SizedBox());
  });

  testWidgets('Cues (Handy): Inspektor als eigene Seite; Mitlauf sperrt',
      (t) async {
    final l = fed();
    await pump(t, l);
    await t.tap(find.text('Cues'));
    await settle(t);
    await t.tap(find.byKey(const ValueKey('cue:c1')));
    await settle(t);
    expect(find.text('Audio-Cue'), findsOneWidget);
    expect(find.text('1  Hafen'), findsOneWidget);
    await t.ensureVisible(find.byKey(const Key('dup')));
    await t.tap(find.byKey(const Key('dup')));
    final cue = lastOp(l)['cue'] as Map;
    expect(cue.containsKey('id'), isFalse);
    expect(cue['name'], 'Hafen Kopie');
    expect(cue['src'], 'lib:hafen');
    l.sent.clear();

    l.handle('/show/state', [
      jsonEncode({
        'playhead': 'c2',
        'active': [],
        'standby': true,
        'role': 'backup',
        'peers': [],
        'tc': ''
      })
    ]);
    l.notifyListeners();
    await settle(t);
    expect(find.textContaining('Bearbeiten am Hauptrechner'), findsOneWidget);
    await t.tap(find.byKey(const Key('dup')), warnIfMissed: false);
    expect(l.sent, isEmpty);
    await t.pumpWidget(const SizedBox());
  });

  /// Stand für die Bühne: Gelände, zwei Lautsprecher, Möwen (frei) und Wellen (vom Graphen bewegt)
  FakeLink stageFed() {
    final l = fed();
    l.setLayout({
      'listener': [0, 24],
      'zones': [
        {
          'kind': 'area',
          'name': 'Gelände',
          'x': -20,
          'y': -10,
          'w': 40,
          'h': 40
        }
      ]
    });
    l.handle('/setup/speakers', ['L', -10, 0, 'main', 'SUB', 10, 0, 'sub']);
    l.handle('/state/spk', [0, -3, 0, 1, 0, 0]);
    l.handle('/setup/sources', ['lib:hafen', 'Hafen', 'loop']);
    l.handle('/state/objs', [
      ...['moewen', 'src_gulls', 'atmos', 1, 2, -4.0, 0.3, 0, 1],
      ...[5, 1, 20000, 20, 1, 0, 'synth', 0],
      ...['wellen', 'src_waves', 'atmos', -8, 20, -6.0, 0.5, 1, 0],
      ...[0, 1, 8000, 20, 1, 0, 'textur', 0],
    ]);
    l.handle('/graph/state', [
      jsonEncode({
        'links': [
          {
            'from': ['n1', 'pos'],
            'to': ['obj:wellen', 'pos']
          },
          {
            'from': ['n2', 'val'],
            'to': ['obj:moewen', 'gain']
          }
        ]
      }),
      ''
    ]);
    return l;
  }

  /// Bildpunkt eines Orts (Meter) auf der Karte
  Offset at(WidgetTester t, double x, double y) {
    final st = t.state<StagePaneState>(find.byType(StagePane));
    final r = t.getRect(find.byKey(const Key('stageMap')));
    return r.topLeft + st.view.toPx(x, y, r.size);
  }

  testWidgets('Bühne: Big-Ben- und Lok-Karte im Inspektor', (t) async {
    final l = stageFed();
    l.handle('/state/objs', [
      ...['ben', 'src_bigben', 'prop', 1, 2, -4.0, 0.3, 0, 1],
      ...[0, 1, 20000, 20, 1, 0, 'sampler', 0],
      ...['lok', 'src_loco', 'prop', -8, 20, -6.0, 0.5, 0, 0],
      ...[0, 1, 8000, 20, 1, 0, 'synth', 0],
    ]);
    l.handle('/state/bigben', [
      'ben',
      'jetzt',
      12,
      0,
      0.0,
      1.0,
      1,
      '20:45',
      'sampler',
      10,
      0,
      0,
      8,
      20
    ]);
    l.handle(
        '/state/loco', ['lok', 5.0, 0.4, 0.5, 0, 0, 0, 0, 1, 0, 1, 10.0, 0, 0]);
    await pump(t, l, size: const Size(1200, 800));
    await t.tap(find.text('Bühne'));
    await settle(t);

    await t.tapAt(at(t, 1, 2));
    await settle(t);
    expect(find.byKey(const Key('bigbenCard')), findsOneWidget);
    expect(find.byKey(const Key('bbRunning')), findsOneWidget); // läutet: 20:45
    // Anlass wählen, Stunde einstellen, läuten
    await t.tap(find.byKey(const Key('seg:voll')));
    await settle(t);
    await t.tap(find.byKey(const Key('bbUp')));
    await settle(t);
    expect(find.text('1 Uhr'), findsOneWidget); // Start 12 Uhr vom Server
    await t.tap(find.byKey(const Key('bbBell4')));
    await t.ensureVisible(find.byKey(const Key('bbGo')));
    await settle(t);
    await t.tap(find.byKey(const Key('bbGo')));
    await t.tap(find.byKey(const Key('bbDamp')));
    expect(l.sent, [
      '/obj/ben/bigben ["strike",4]',
      '/obj/ben/bigben ["play","voll",1,0]',
      '/obj/ben/bigben ["damp"]',
    ]);
    l.sent.clear();
    // Engine schlägt an: Glocke leuchtet, danach wieder aus
    l.handle('/bigben/strike', ['ben', 2]);
    await t.pump();
    await t.pump(const Duration(seconds: 1));

    // Lok: Tacho, Schalter, Regler
    await t.tapAt(at(t, -8, 20));
    await settle(t);
    expect(find.byKey(const Key('locoCard')), findsOneWidget);
    expect(find.text('18'), findsOneWidget); // 5 m/s
    expect(find.byKey(const Key('loco:sampleMix')), findsNothing);
    await t.tap(find.byKey(const Key('loco:cocks')));
    await t.drag(find.byKey(const Key('loco:reg')), const Offset(30, 0));
    await settle(t);
    expect(l.sent.first, '/obj/lok/loco ["cocks",1]');
    expect(l.sent.last, startsWith('/obj/lok/loco ["reg",'));
  });

  testWidgets('Bühne (breit): wählen, ziehen, Regler, Lautsprecher, neu',
      (t) async {
    final l = stageFed();
    expect(l.driven, {'wellen'});
    await pump(t, l, size: const Size(1200, 800));
    await t.tap(find.text('Bühne'));
    await settle(t);
    final st = t.state<StagePaneState>(find.byType(StagePane));
    expect(st.view.cx, 0); // auf das Gelände eingepasst
    expect(st.view.cy, 10);
    expect(find.byKey(const Key('sceneInspector')), findsOneWidget);

    // Objekt antippen → Inspektor
    await t.tapAt(at(t, 1, 2));
    await settle(t);
    expect(find.byKey(const Key('objName')), findsOneWidget);
    expect(find.text('moewen'), findsOneWidget);
    expect(find.text('gulls · Synthese'), findsOneWidget);
    // Synthese mit Auslöser: keine Dichte, keine Tonhöhe
    expect(find.byKey(const Key('p:density')), findsNothing);
    expect(find.byKey(const Key('p:pitch')), findsNothing);
    expect(find.byKey(const Key('p:width')), findsOneWidget);
    await t.tap(find.byKey(const Key('objTrig')));
    await t.tap(find.byKey(const Key('objMute')));
    expect(l.sent, ['/obj/moewen/trigger []', '/obj/moewen/mute [1]']);
    l.sent.clear();

    // Position eintippen
    await t.enterText(find.byKey(const Key('objX')), '3,5');
    await t.testTextInput.receiveAction(TextInputAction.done);
    await settle(t);
    expect(l.sent, ['/obj/moewen/pos [3.5,2.0]']);
    l.sent.clear();
    FocusManager.instance.primaryFocus?.unfocus();
    await settle(t);

    // Objekt ziehen: Position geht mit, am Ende der genaue Ort
    await t.timedDragFrom(at(t, 1, 2), at(t, 6, 8) - at(t, 1, 2),
        const Duration(milliseconds: 400));
    await settle(t);
    expect(l.sent, isNotEmpty);
    expect(l.sent.every((m) => m.startsWith('/obj/moewen/pos ')), isTrue);
    final end = jsonDecode(l.sent.last.substring('/obj/moewen/pos '.length));
    expect(end[0], closeTo(6, 0.2));
    expect(end[1], closeTo(8, 0.2));
    l.sent.clear();

    // schnelles Ziehen (erster Schritt weit neben dem Objekt) bewegt das Objekt, nicht die Karte
    l.handle('/state/objs', [
      ...['moewen', 'src_gulls', 'atmos', 1, 2, -4.0, 0.3, 0, 1],
      ...[5, 1, 20000, 20, 1, 0, 'synth', 0],
      ...['wellen', 'src_waves', 'atmos', -8, 20, -6.0, 0.5, 1, 0],
      ...[0, 1, 8000, 20, 1, 0, 'textur', 0],
    ]);
    await settle(t);
    final g = await t.startGesture(at(t, 1, 2), kind: PointerDeviceKind.mouse);
    await g.moveBy(const Offset(60, 40));
    await g.moveBy(const Offset(20, 10));
    await g.up();
    await settle(t);
    expect(st.view.cx, 0);
    expect(l.sent.last, startsWith('/obj/moewen/pos ['));
    l.sent.clear();

    // Pegel-Regler
    await t.drag(find.byKey(const Key('p:gain')), const Offset(40, 0));
    await settle(t);
    expect(l.sent.last, startsWith('/obj/moewen/gain ['));
    l.sent.clear();

    // vom Graphen bewegt: Ziehen wählt nur, schickt keine Position
    await t.timedDragFrom(
        at(t, -8, 20), const Offset(60, 0), const Duration(milliseconds: 300));
    await settle(t);
    expect(find.text('wellen'), findsOneWidget);
    expect(find.textContaining('folgt der Bewegung'), findsOneWidget);
    expect(find.byKey(const Key('objX')), findsNothing);
    expect(l.sent, isEmpty);

    // Tasten: M stumm, Entf fragt nach, Esc hebt die Auswahl auf
    await t.sendKeyEvent(LogicalKeyboardKey.keyM);
    expect(l.sent, ['/obj/wellen/mute [0]']);
    await t.sendKeyEvent(LogicalKeyboardKey.delete);
    await settle(t);
    await t.tap(find.widgetWithText(FilledButton, 'Entfernen'));
    await settle(t);
    expect(l.sent.last, '/obj/wellen/remove [2]');
    await t.sendKeyEvent(LogicalKeyboardKey.escape);
    await settle(t);
    expect(find.byKey(const Key('objName')), findsNothing);
    l.sent.clear();

    // Lautsprecher
    await t.tapAt(at(t, -10, 0));
    await settle(t);
    expect(find.text('Lautsprecher L'), findsOneWidget);
    expect(find.text('Ausgang 1 · Front'), findsOneWidget);
    await t.tap(find.byKey(const Key('spkTest')));
    await t.tap(find.byKey(const Key('spkMute')));
    await t.drag(find.byKey(const Key('spkTrim')), const Offset(-30, 0));
    await settle(t);
    expect(l.sent.take(2), ['/spk/L/test [1]', '/spk/L/mute [1]']);
    expect(l.sent.last, startsWith('/spk/L/trim ['));
    l.sent.clear();

    // leere Stelle = Auswahl aufheben; neues Objekt in die Kartenmitte
    await t.tapAt(at(t, 15, 25));
    await settle(t);
    expect(find.byKey(const Key('spkName')), findsNothing);
    await t.tap(find.byKey(const Key('addObj')));
    await settle(t);
    await t.tap(find.byKey(const Key('src:lib:hafen')));
    await settle(t);
    expect(l.sent, ['/add ["lib:hafen",0.0,10.0,0]']);
    await t.pumpWidget(const SizedBox());
  });

  testWidgets('Bühne: Bewegungen wählen, formen, verschieben; Abhörplatz',
      (t) async {
    final l = stageFed();
    l.handle('/graph/state', [
      jsonEncode({
        'len': 60,
        'nodes': [
          {
            'id': 'n1',
            'type': 'orbit',
            'p': {'cx': -8, 'cy': 20, 'rx': 8, 'ry': 8, 'period': 20},
            'ux': 40
          },
          {'id': 'n2', 'type': 'lfo', 'p': {}}
        ],
        'links': [
          {
            'from': ['n1', 'pos'],
            'to': ['obj:wellen', 'pos']
          },
          {
            'from': ['n2', 'val'],
            'to': ['obj:moewen', 'gain']
          }
        ],
        'ui': {
          'obj:wellen': [1, 2]
        }
      }),
      'anderer:1'
    ]);
    l.monitor = (5, 5);
    await pump(t, l, size: const Size(1200, 900));
    await t.tap(find.text('Bühne'));
    await settle(t);
    Map<String, dynamic> lastGraph() {
      final m = l.sent.lastWhere((m) => m.startsWith('/graph/set '));
      final a = jsonDecode(m.substring('/graph/set '.length)) as List;
      expect(a[1], startsWith('${l.tag}:'));
      return jsonDecode(a[0] as String) as Map<String, dynamic>;
    }

    Map<String, dynamic> nodeOf(Map<String, dynamic> g, String obj) {
      final k = (g['links'] as List)
          .firstWhere((k) => k['to'][0] == 'obj:$obj' && k['to'][1] == 'pos');
      return (g['nodes'] as List).firstWhere((n) => n['id'] == k['from'][0]);
    }

    // Kreisen: Inspektor zeigt die Bewegung, Radius im Feld ändern
    await t.tapAt(at(t, -8, 20));
    await settle(t);
    expect(find.text('Kreisen'), findsOneWidget);
    await t.enterText(find.byKey(const Key('m:rx')), '12');
    await t.testTextInput.receiveAction(TextInputAction.done);
    await settle(t);
    var g = lastGraph();
    expect(nodeOf(g, 'wellen')['p']['rx'], 12);
    expect(nodeOf(g, 'wellen')['ux'], 40); // unbekannte Felder bleiben
    expect(g['ui'], {
      'obj:wellen': [1, 2]
    });
    // Griff „Radius quer“ ziehen
    l.sent.clear();
    await t.timedDragFrom(at(t, 4, 20), at(t, 10, 20) - at(t, 4, 20),
        const Duration(milliseconds: 300));
    await settle(t);
    expect(nodeOf(lastGraph(), 'wellen')['p']['rx'], closeTo(18, 0.6));
    expect(l.graphBusy, isFalse);
    // Objekt ziehen = ganze Bewegung verschieben (hier liegt es auf dem Mittelpunkt)
    await t.timedDragFrom(at(t, -8, 20), at(t, -8, 25) - at(t, -8, 20),
        const Duration(milliseconds: 300));
    await settle(t);
    expect(nodeOf(lastGraph(), 'wellen')['p']['cy'], closeTo(25, 0.6));
    expect(l.sent.where((m) => m.startsWith('/obj/wellen/pos')), isEmpty);

    // Pfad: zwei Punkte, anhängen, zweimal auf die Linie tippen, Punkt löschen
    await t.tap(find.byKey(const Key('motion')));
    await settle(t);
    await t.tap(find.text('Pfad abfahren').last);
    await settle(t);
    g = lastGraph();
    var n = nodeOf(g, 'wellen');
    expect(n['type'], 'path');
    expect((g['nodes'] as List).any((q) => q['type'] == 'orbit'), isFalse);
    expect(n['p']['pts'], [
      [-8, 20],
      [2, 20]
    ]);
    await t.tap(find.byKey(const Key('addPoint')));
    await settle(t);
    expect(nodeOf(lastGraph(), 'wellen')['p']['pts'].length, 3);
    await t.tapAt(at(t, -3, 20));
    await t.pump(const Duration(milliseconds: 100));
    await t.tapAt(at(t, -3, 20));
    await settle(t);
    n = nodeOf(lastGraph(), 'wellen');
    expect(n['p']['pts'].length, 4);
    expect(n['p']['pts'][1], [-3, 20]);
    expect(find.text('wellen'), findsOneWidget); // Auswahl bleibt
    final st = t.state<StagePaneState>(find.byType(StagePane));
    final r = t.getRect(find.byKey(const Key('stageMap')));
    await t.tapAt(r.topLeft + st.view.toPx(-3, 20, r.size),
        buttons: kSecondaryButton);
    await settle(t);
    expect(nodeOf(lastGraph(), 'wellen')['p']['pts'].length, 3);

    // fest: Bewegung weg, Objekt wieder frei
    await t.tap(find.byKey(const Key('motion')));
    await settle(t);
    await t.tap(find.text('fest (von Hand)').last);
    await settle(t);
    g = lastGraph();
    expect(
        (g['links'] as List).where((k) => k['to'][0] == 'obj:wellen'), isEmpty);
    expect(l.driven, isEmpty);
    expect(find.byKey(const Key('objX')), findsOneWidget);

    // Zufallspositionen schalten den Doppler ab
    l.sent.clear();
    await t.tap(find.byKey(const Key('motion')));
    await settle(t);
    await t.tap(find.text('Zufallspositionen').last);
    await settle(t);
    expect(l.sent, contains('/obj/wellen/doppler [0]'));
    expect(nodeOf(lastGraph(), 'wellen')['type'], 'randpos');

    // Abhörplatz ziehen
    await t.sendKeyEvent(LogicalKeyboardKey.escape);
    await settle(t);
    l.sent.clear();
    await t.timedDragFrom(at(t, 5, 5), at(t, 10, 8) - at(t, 5, 5),
        const Duration(milliseconds: 300));
    await settle(t);
    expect(l.sent.length, 1);
    final mp = jsonDecode(l.sent.single.substring('/monitor/pos '.length));
    expect(l.sent.single, startsWith('/monitor/pos '));
    expect(mp[0], closeTo(10, 0.6));
    expect(mp[1], closeTo(8, 0.6));
    await t.pump(const Duration(milliseconds: 500));
    await t.pumpWidget(const SizedBox());
  });

  testWidgets('Bühne (Handy): Inspektor unter der Karte, Karte verschieben',
      (t) async {
    final l = stageFed();
    await pump(t, l);
    await t.tap(find.text('Bühne'));
    await settle(t);
    expect(find.byKey(const Key('objName')), findsNothing);
    final st = t.state<StagePaneState>(find.byType(StagePane));
    // leere Stelle ziehen = Karte verschieben
    final cx = st.view.cx;
    await t.timedDragFrom(
        at(t, 12, 25), const Offset(-80, 0), const Duration(milliseconds: 300));
    await settle(t);
    expect(st.view.cx, greaterThan(cx));
    expect(l.sent, isEmpty);
    await t.tap(find.byKey(const Key('fit')));
    await settle(t);
    expect(st.view.cx, 0);
    await t.tapAt(at(t, 1, 2));
    await settle(t);
    expect(find.byKey(const Key('objName')), findsOneWidget);
    // Mikroport: nur Pegel, kein Entfernen, Befehle unter /mic/<n>
    l.handle('/state/objs', [
      ...['mic1', 'in:1', 'mic', 1, 2, 0.0, 0, 0, 0],
      ...[0, 1, 20000, 20, 1, 0, 'input', 0],
    ]);
    await settle(t);
    expect(find.byKey(const Key('objName')), findsNothing); // moewen ist weg
    await t.tapAt(at(t, 1, 2));
    await settle(t);
    expect(find.text('Mikroport'), findsOneWidget);
    expect(find.byKey(const Key('objDel')), findsNothing);
    expect(find.byKey(const Key('p:width')), findsNothing);
    await t.tap(find.byKey(const Key('objMute')));
    expect(l.sent, ['/mic/1/mute [1]']);
    await t.pumpWidget(const SizedBox());
  });

  testWidgets('Inspizienz und Mischer', (t) async {
    final l = fed();
    await pump(t, l);
    // am Handy unter „Mehr“
    await t.tap(find.byKey(const Key('menu')));
    await settle(t);
    await t.tap(find.text('Inspizienz'));
    await settle(t);
    // in der Liste und in der GO-Leiste darunter
    expect(find.textContaining('Go+ Sequence 1'), findsNWidgets(2));
    expect(find.textContaining('Pause'), findsOneWidget);
    await t.tap(find.text('Mischer'));
    await t.pump(const Duration(milliseconds: 300));
    // griffbereit ist ohne eigene Wahl die Summe; die Möwen stehen in der Szene
    expect(find.text('−3,0'), findsOneWidget);
    expect(find.text('−4,0'), findsNothing);
    await t.tap(find.byKey(const Key('mix:Szene')));
    await settle(t);
    expect(find.text('−4,0'), findsOneWidget);
    await t.tap(find.text('Stumm'));
    await t.tap(find.byKey(const Key('pin:obj:moewen')));
    await t.tap(find.byKey(const Key('mix:')));
    await settle(t);
    expect(find.text('−4,0'), findsOneWidget); // jetzt griffbereit
    final s = find.descendant(
        of: find.byKey(const Key('master')), matching: find.byType(VFader));
    // Antippen verstellt nichts, Ziehen schon – von dort aus, wo der Fader steht
    await t.tapAt(t.getRect(s).bottomCenter - const Offset(0, 20));
    await settle(t);
    expect(l.sent.length, 1);
    await t.drag(s, const Offset(0, 60));
    expect(l.sent.first, '/obj/moewen/mute [1]');
    expect(l.sent.skip(1).every((m) => m.startsWith('/master/gain')), isTrue);
    expect(jsonDecode(l.sent.last.substring(13))[0], inInclusiveRange(-15, -4));
    expect(l.sent.length, greaterThan(1));
    await t.pumpWidget(const SizedBox());
  });

  testWidgets('Bühne: Szene laden/speichern, Raumhall, Hall-Plugins',
      (t) async {
    final l = stageFed();
    l.handle('/setup/scenes', ['hafen', 'markt']);
    l.handle('/setup/rooms', ['salon', 'kirche']);
    l.handle('/state/meta', ['hafen']);
    l.handle('/state/room', [
      jsonEncode({
        'name': 'salon',
        'p': {'t60': 1.2, 'size': 1, 'damp': 6000, 'pre': 0.02, 'amp': 1}
      })
    ]);
    l.handle('/setup/plugins', [
      jsonEncode([
        {
          'key': 'Dragonfly Hall.vst3',
          'name': 'Dragonfly Hall',
          'vendor': 'Michael Willis',
          'category': 'Fx|Reverb',
          'editor': true
        },
        {
          'key': 'LSP Limiter.vst3',
          'name': 'LSP Limiter',
          'vendor': 'LSP',
          'category': 'Fx|Dynamics'
        },
      ])
    ]);
    l.handle('/state/fx', [
      jsonEncode({
        'room': [
          {
            'fid': 'a',
            'key': 'Dragonfly Hall.vst3',
            'name': 'Dragonfly Hall',
            'mix': 0.5,
            'bypass': 0,
            'ready': true,
            'editor': true,
            'nparams': 3,
            'params': [
              ['Decay', 0.4],
              ['Size', 0.3]
            ]
          }
        ]
      })
    ]);
    await pump(t, l, size: const Size(1200, 900));
    await t.tap(find.text('Bühne'));
    await settle(t);
    // nichts gewählt (breit): rechts steht die Szene
    expect(find.byKey(const Key('sceneInspector')), findsOneWidget);
    expect(find.textContaining('hafen'), findsWidgets);
    l.sent.clear();

    // Szene laden mit Überblendzeit
    await t.tap(find.byKey(const Key('scene:markt')));
    expect(l.sent.last, '/scene/load ["markt",3.0]');
    // speichern unter vorhandenem Namen fragt nach; Name wird wie im Pult bereinigt
    await t.enterText(find.byKey(const Key('sceneName')), 'Markt am Abend');
    await t.tap(find.byKey(const Key('sceneSave')));
    await settle(t);
    expect(l.sent.last, '/scene/save ["markt_am_abend"]');
    await t.enterText(find.byKey(const Key('sceneName')), 'hafen');
    await t.tap(find.byKey(const Key('sceneSave')));
    await settle(t);
    expect(find.text('Szene „hafen“ überschreiben?'), findsOneWidget);
    await t.tap(find.text('Überschreiben'));
    await settle(t);
    expect(l.sent.last, '/scene/save ["hafen"]');

    // Raum: Preset, Regler, speichern
    await t.tap(find.byKey(const Key('room:kirche')));
    expect(l.sent.last, '/room/preset ["kirche"]');
    await t.drag(
        find.descendant(
            of: find.byKey(const Key('rp:t60')), matching: find.byType(Slider)),
        const Offset(60, 0));
    await settle(t);
    expect(l.sent.last, startsWith('/room/set ["t60",'));
    await t.enterText(find.byKey(const Key('roomName')), 'Park');
    await t.tap(find.byKey(const Key('roomSave')));
    await settle(t);
    expect(l.sent.last, '/room/save ["park"]');
    await t.pump(const Duration(seconds: 3)); // Meldung „gespeichert“ abwarten
    await settle(t);

    // Hall-Plugin: aus, aufklappen, Anteil, Regler, entfernen, neues wählen
    await t.ensureVisible(find.byKey(const Key('fx:a')));
    await settle(t);
    await t.tap(find.byKey(const Key('fxByp:a')));
    expect(l.sent.last, '/room/fx ["bypass","a",1]');
    await t.tap(find.descendant(
        of: find.byKey(const Key('fx:a')),
        matching: find.byTooltip('Regler zeigen')));
    await settle(t);
    expect(find.text('Decay'), findsOneWidget);
    expect(find.text('1 weitere Regler im Plugin-Fenster.'), findsOneWidget);
    await t.ensureVisible(find.byKey(const Key('fxMix:a')));
    await t.drag(
        find.descendant(
            of: find.byKey(const Key('fxMix:a')),
            matching: find.byType(Slider)),
        const Offset(30, 0));
    await settle(t);
    expect(l.sent.last, startsWith('/room/fx ["mix","a",'));
    await t.tap(find.byKey(const Key('fxDel:a')));
    expect(l.sent.last, '/room/fx ["remove","a"]');
    await t.ensureVisible(find.byKey(const Key('fxAdd:room')));
    await t.tap(find.byKey(const Key('fxAdd:room')));
    await settle(t);
    await t.enterText(find.byKey(const Key('pluginSearch')), 'limit');
    await settle(t);
    final pick = find.byType(AlertDialog);
    expect(find.descendant(of: pick, matching: find.text('Dragonfly Hall')),
        findsNothing);
    await t.tap(find.descendant(of: pick, matching: find.text('LSP Limiter')));
    await settle(t);
    expect(l.sent.last, '/room/fx ["add","LSP Limiter.vst3"]');

    // Objekt gewählt → Objekt-Inspektor statt Szene
    await t.tapAt(at(t, 1, 2));
    await settle(t);
    expect(find.byKey(const Key('sceneInspector')), findsNothing);
    await t.pumpWidget(const SizedBox());
  });

  testWidgets('Bühne (Handy): Szene über den Knopf auf der Karte', (t) async {
    final l = stageFed();
    l.handle('/setup/rooms', ['salon']);
    await pump(t, l, size: const Size(400, 800));
    await t.tap(find.text('Bühne'));
    await settle(t);
    expect(find.byKey(const Key('sceneInspector')), findsNothing);
    await t.tap(find.byKey(const Key('sceneBtn')));
    await settle(t);
    expect(find.byKey(const Key('sceneInspector')), findsOneWidget);
    await t.tap(find.descendant(
        of: find.byKey(const Key('sceneInspector')),
        matching: find.byTooltip('Schließen')));
    await settle(t);
    expect(find.byKey(const Key('sceneInspector')), findsNothing);
    await t.pumpWidget(const SizedBox());
  });

  testWidgets('Bühne: Effekte im Objekt-Inspektor – Kette, nach vorn, Kurve',
      (t) async {
    final l = stageFed();
    l.handle('/setup/plugins', [
      jsonEncode([
        {
          'key': 'LSP Limiter.vst3',
          'name': 'LSP Limiter',
          'vendor': 'LSP',
          'category': 'Fx|Dynamics'
        },
      ])
    ]);
    l.handle('/state/fx', [
      jsonEncode({
        'obj:moewen': [
          {
            'fid': 'a',
            'key': 'X.vst3',
            'name': 'Erstes',
            'mix': 1,
            'bypass': 0,
            'ready': true,
            'nparams': 1,
            'params': [
              ['Gain', 0.5]
            ]
          },
          {
            'fid': 'b',
            'key': 'Y.vst3',
            'name': 'Zweites',
            'mix': 1,
            'bypass': 1,
            'ready': true,
            'nparams': 2,
            'params': [
              ['Drive', 0.25],
              ['Tone', 0.7]
            ]
          },
        ]
      })
    ]);
    await pump(t, l, size: const Size(1200, 1400));
    await t.tap(find.text('Bühne'));
    await settle(t);
    await t.tapAt(at(t, 1, 2));
    await settle(t);
    final sec = find.byKey(const Key('fxsec:moewen'));
    await t.ensureVisible(sec);
    await settle(t);
    expect(find.descendant(of: sec, matching: find.text('Erstes')),
        findsOneWidget);
    expect(find.byKey(const Key('fxUp:a')), findsNothing,
        reason: 'erstes Glied kann nicht nach vorn');
    l.sent.clear();
    await t.tap(find.byKey(const Key('fxUp:b')));
    await t.tap(find.byKey(const Key('fxByp:b')));
    expect(l.sent,
        ['/obj/moewen/fx ["up","b"]', '/obj/moewen/fx ["bypass","b",0]']);

    // Regler aufklappen, ◆ legt eine Kurve auf den Regler, nochmal ◆ löst sie (die Kurve fliegt mit raus)
    await t.tap(find.descendant(
        of: find.byKey(const Key('fx:b')),
        matching: find.byTooltip('Regler zeigen')));
    await settle(t);
    await t.ensureVisible(find.byKey(const Key('fxCurve:b:1')));
    await t.tap(find.byKey(const Key('fxCurve:b:1')));
    await settle(t);
    final k = l.graph.linkInto('obj:moewen', 'fx.b.1')!;
    final curve = l.graph.node('${k['from'][0]}')!;
    expect(curve['type'], 'curve');
    expect(curve['p']['keys'], [
      [0, 0.7, 'smooth']
    ]);
    expect(lastDocS(l)['links'].any((x) => x['to'][1] == 'fx.b.1'), isTrue);
    // verbundener Regler ist gesperrt
    expect(
        t
            .widget<Slider>(find.descendant(
                of: find.byKey(const Key('fxP:b:1')),
                matching: find.byType(Slider)))
            .onChanged,
        isNull);
    await t.ensureVisible(find.byKey(const Key('fxCurve:b:1')));
    await settle(t);
    await t.tap(find.byKey(const Key('fxCurve:b:1')));
    await settle(t);
    expect(l.graph.linkInto('obj:moewen', 'fx.b.1'), isNull);
    expect(find.byTooltip('Kurve lösen'), findsNothing);
    expect(l.graphUndo.length, 2,
        reason: 'beide Schritte im gemeinsamen Rückgängig');

    // Plugin hinzufügen
    await t.ensureVisible(find.byKey(const Key('fxAdd:obj:moewen')));
    await t.tap(find.byKey(const Key('fxAdd:obj:moewen')));
    await settle(t);
    await t.tap(find.descendant(
        of: find.byType(AlertDialog), matching: find.text('LSP Limiter')));
    await settle(t);
    expect(l.sent.last, '/obj/moewen/fx ["add","LSP Limiter.vst3"]');
    await t.pumpWidget(const SizedBox());
  });
}
