// Fahren im Betrieb: Show-Modus, Pause, Prüfung und Protokoll, frühere Stände, Bedienplatz, Klangwahl.
import 'dart:convert';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:theatre_companion_app/stage/stage_link.dart';

import 'stage_shell_test.dart' show FakeLink, fed, pump, settle;

const desk = Size(1400, 900);

void state(FakeLink l,
    {bool locked = false,
    bool standby = false,
    bool hold = false,
    String playhead = 'c2',
    double t = 0}) {
  l.handle('/show/state', [
    jsonEncode({
      'playhead': playhead,
      'active': [
        {
          'id': 'c1',
          'state': 'run',
          'el': 2.0,
          'pre': 0,
          'dur': 60,
          'hold': hold
        }
      ],
      'locked': locked,
      'standby': standby,
      't': t
    })
  ]);
  l.notifyListeners();
}

void main() {
  testWidgets(
      'Bedienplatz: Liste, als Nächstes, laufender Cue; GO in jeder Ansicht',
      (t) async {
    final l = fed();
    state(l, t: 12.5);
    await pump(t, l, size: desk);
    expect(find.textContaining('Als Nächstes'), findsOneWidget);
    expect(find.byKey(const ValueKey('row:c3')), findsOneWidget);
    expect(find.byKey(const Key('hold:c1')), findsOneWidget);
    // GO nennt den erwarteten Cue und die Uhr des Servers
    await t.tap(find.byKey(const Key('go')));
    expect(l.sent.last, '/show/go ["c2",12.5]');
    await t.tap(find.text('Mischer'));
    await settle(t);
    await t.tap(find.byKey(const Key('go')));
    expect(l.sent.length, 2);
    await t.pumpWidget(const SizedBox());
  });

  testWidgets('Pause: alles und einzeln', (t) async {
    final l = fed();
    await pump(t, l, size: desk);
    await t.tap(find.byKey(const Key('pause')));
    await t.tap(find.byKey(const Key('hold:c1')));
    expect(l.sent, ['/show/pause []', '/show/pause ["c1"]']);
    state(l, hold: true);
    expect(l.allHeld, isTrue);
    await settle(t);
    expect(find.text('Weiter'), findsOneWidget);
    await t.pumpWidget(const SizedBox());
  });

  testWidgets(
      'Show-Modus: Sperren sofort, Entsperren mit Nachfrage, Bearbeiten zu',
      (t) async {
    final l = fed()..undo = 1;
    await pump(t, l, size: desk);
    await t.tap(find.byKey(const Key('lock')));
    expect(l.sent, ['/show/lock [1]']);
    state(l, locked: true);
    l.undo = 1;
    await settle(t);
    l.sent.clear();

    await t.tap(find.text('Cues'));
    await settle(t);
    await t.tap(find.byKey(const ValueKey('cue:c3')));
    await settle(t);
    expect(find.textContaining('Bearbeiten ist gesperrt'), findsOneWidget);
    await t.sendKeyEvent(LogicalKeyboardKey.delete);
    await t.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
    await t.sendKeyEvent(LogicalKeyboardKey.keyZ);
    await t.sendKeyEvent(LogicalKeyboardKey.keyD);
    await t.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
    await t.tap(find.byKey(const Key('undo')), warnIfMissed: false);
    expect(l.sent, isEmpty);
    // Fahren geht weiter: Zeiger, einzelner Cue, GO
    await t.sendKeyEvent(LogicalKeyboardKey.enter);
    await t.tap(find.byKey(const Key('fire')));
    await t.sendKeyEvent(LogicalKeyboardKey.space);
    expect(l.sent,
        ['/show/playhead ["c3"]', '/show/fire ["c3"]', '/show/go ["c2"]']);
    l.sent.clear();

    await t.tap(find.byKey(const Key('lock')));
    await settle(t);
    await t.tap(find.text('Abbrechen'));
    await settle(t);
    expect(l.sent, isEmpty);
    await t.tap(find.byKey(const Key('lock')));
    await settle(t);
    await t.tap(find.widgetWithText(FilledButton, 'Bearbeiten'));
    await settle(t);
    expect(l.sent, ['/show/lock [0]']);
    await t.pumpWidget(const SizedBox());
  });

  testWidgets(
      'Prüfung: Zahl an der Glocke, Sprung zum Cue; Protokoll und Meldung oben',
      (t) async {
    final l = fed();
    l.handle('/show/check', [
      jsonEncode([
        {'id': 'c3', 'level': 'info', 'text': 'nur ein Hinweis'},
        {'id': 'c2', 'level': 'err', 'text': 'kein Ziel gewählt'},
      ])
    ]);
    l.handle('/show/entries', [
      jsonEncode([
        [1766600000000, 'cue', 'GO 1 Hafen']
      ])
    ]);
    await pump(t, l, size: desk);
    // Befund steht schon beim nächsten Cue, nicht erst im Fenster
    expect(find.text('kein Ziel gewählt'), findsWidgets);
    await t.tap(find.byKey(const Key('alerts')));
    await settle(t);
    await t.tap(find.widgetWithText(ListTile, 'kein Ziel gewählt'));
    await settle(t);
    expect(find.text('MA3-Cue'), findsOneWidget); // Cue-Ansicht, c2 gewählt
    expect(l.reveal.value, '');

    l.handle('/show/check', ['[]']);
    l.handle(
        '/show/entry', [1766600005000, 'warn', 'OSC-Ziel antwortet nicht']);
    l.handle('/show/log', ['warn', 'OSC-Ziel antwortet nicht']);
    expect(l.unread, 1);
    await settle(t);
    expect(find.text('OSC-Ziel antwortet nicht'), findsOneWidget); // oben
    await t.pump(const Duration(seconds: 6));
    await t.pump(const Duration(milliseconds: 300));
    expect(find.text('OSC-Ziel antwortet nicht'), findsNothing);
    await t.tap(find.byKey(const Key('alerts')));
    await settle(t);
    expect(find.text('OSC-Ziel antwortet nicht'), findsOneWidget); // Protokoll
    expect(find.text('GO 1 Hafen'), findsOneWidget);
    expect(l.unread, 0);
    await t.pumpWidget(const SizedBox());
  });

  testWidgets('Frühere Stände: laden, nachfragen, zurückholen', (t) async {
    final l = fed();
    l.handle('/show/list', ['probe']);
    await pump(t, l, size: desk);
    await t.tap(find.byKey(const Key('openShows')));
    await settle(t);
    await t.tap(find.byKey(const Key('versions')));
    await settle(t);
    expect(l.sent, ['/show/versions []']);
    l.handle('/show/versions', [
      jsonEncode([
        {'file': '2026-12-24_10-00-00', 'at': 1766570400000, 'cues': 7}
      ])
    ]);
    l.notifyListeners();
    await settle(t);
    await t.tap(find.byKey(const Key('version:2026-12-24_10-00-00')));
    await settle(t);
    await t.tap(find.widgetWithText(FilledButton, 'Öffnen'));
    await settle(t);
    expect(l.sent.last, '/show/restore ["2026-12-24_10-00-00"]');
    await t.pumpWidget(const SizedBox());
  });

  testWidgets('Cues: suchen; Klang über die Auswahl mit Suche', (t) async {
    final l = fed();
    l.handle('/setup/sources', [
      ...['lib:hafen', 'Hafen', 'loop', 'lib:glocke', 'Glocke', 'oneshot'],
      ...['lib:regen', 'Regen', 'textur'],
    ]);
    await pump(t, l, size: desk);
    await t.sendKeyEvent(LogicalKeyboardKey.digit4);
    await settle(t);
    await t.enterText(find.byKey(const Key('cueQuery')), 'licht');
    await settle(t);
    expect(find.byKey(const ValueKey('cue:c2')), findsOneWidget); // Notiz
    expect(find.byKey(const ValueKey('cue:c1')), findsNothing);
    await t.sendKeyEvent(LogicalKeyboardKey.escape);
    await settle(t);
    expect(find.byKey(const ValueKey('cue:c1')), findsOneWidget);
    expect(l.sent, isEmpty, reason: 'Esc in der Suche stoppt nicht die Show');

    await t.tap(find.byKey(const ValueKey('cue:c1')));
    await settle(t);
    await t.tap(find.byKey(const Key('f:src')));
    await settle(t);
    expect(find.byKey(const Key('pick:lib:regen')), findsOneWidget);
    await t.enterText(find.byKey(const Key('soundQuery')), 'glo');
    await settle(t);
    expect(find.byKey(const Key('pick:lib:regen')), findsNothing);
    await t.tap(find.byKey(const Key('pick:lib:glocke')));
    await settle(t);
    expect(jsonDecode(jsonDecode(l.sent.single.substring(9))[0]), {
      'op': 'set',
      'id': 'c1',
      'patch': {'src': 'lib:glocke'}
    });
    await t.pumpWidget(const SizedBox());
  });

  testWidgets('Ohne Verbindung: deutlicher Hinweis, kein GO', (t) async {
    final l = fed();
    await pump(t, l, size: desk);
    l.status = LinkStatus.lost;
    l.notifyListeners();
    await settle(t);
    expect(find.textContaining('KEINE VERBINDUNG'), findsOneWidget);
    await t.sendKeyEvent(LogicalKeyboardKey.space);
    await t.tap(find.byKey(const Key('go')));
    expect(l.sent, isEmpty);
    await t.pumpWidget(const SizedBox());
  });
}
