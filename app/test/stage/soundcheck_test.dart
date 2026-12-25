// Soundcheck einrichten und Ergebnisse vergleichen
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:theatre_companion_app/stage/soundcheck.dart';
import 'package:theatre_companion_app/stage/soundcheck_screen.dart';

import 'stage_shell_test.dart' show FakeLink, fed, settle;

const strip = {
  'on': true,
  'trim': 0.0,
  'lc': 105.0,
  'eqOn': true,
  'ls': [220.0, -3.9],
  'pk': [
    [316.0, 0.0, 1.0],
    [3162.0, 2.5, 1.41],
  ],
  'hs': [7000.0, 0.2],
  'dsOn': false,
  'ds': [6500.0, -40.0, 6.0],
  'gateOn': false,
  'gate': [-60.0, 10.0],
  'compOn': true,
  'comp': [-37.0, 4.0],
  'makeup': 18.5,
};

FakeLink conf({bool open = true, String kind = 'wing', Object? result}) {
  final l = fed();
  l.addrs = ['192.168.1.5'];
  l.handle('/soundcheck/conf', [
    jsonEncode({
      'open': open,
      'key': 'abc123',
      'text': 'Ein Text',
      'desk': {'kind': kind, 'host': '192.168.1.70', 'strip': 'stage'},
      'wing': {'up': true, 'info': ''},
      'people': [
        {
          'id': 'd1',
          'name': 'Anna',
          'mic': 1,
          'ch': 1,
          'desk': 5,
          'result': result,
        },
      ],
    }),
  ]);
  return l;
}

Future<void> pump(WidgetTester t, FakeLink l) async {
  t.view.physicalSize = const Size(900, 2200);
  t.view.devicePixelRatio = 1;
  addTearDown(t.view.reset);
  await t.pumpWidget(MaterialApp(home: SoundcheckScreen(l)));
  await settle(t);
}

Map<String, dynamic> sentConf(FakeLink l) => jsonDecode(
      (jsonDecode(
        l.sent
            .lastWhere((s) => s.startsWith('/soundcheck/set'))
            .substring('/soundcheck/set '.length),
      ) as List)
          .first as String,
    ) as Map<String, dynamic>;

void main() {
  test('Werte in Worten', () {
    final p = stripParts(strip);
    expect(p[0].$3, '220 Hz −3,9 dB · 3,2 kHz +2,5 dB');
    expect(p[3].$3, 'ab −37,0 dB, 4,0 : 1');
  });

  testWidgets('freigeben, Code, Darsteller anlegen', (t) async {
    final l = conf();
    await pump(t, l);
    expect(find.byKey(const Key('checkQr')), findsOneWidget);
    expect(
      find.text('http://192.168.1.5:8080/soundcheck?k=abc123'),
      findsOneWidget,
    );
    l.addrs = ['192.168.1.5', '10.0.0.5'];
    l.setCheck((_) {});
    await settle(t);
    await t.tap(find.text('10.0.0.5'));
    await settle(t);
    expect(
        find.text('http://10.0.0.5:8080/soundcheck?k=abc123'), findsOneWidget);
    await t.tap(find.byKey(const Key('checkOpen')));
    expect(l.sent.last, '/soundcheck/open [0]');
    await t.tap(find.byKey(const Key('checkAdd')));
    await settle(t);
    final p = (sentConf(l)['people'] as List).last as Map;
    expect((p['id'], p['mic'], p['ch'], p['desk']), ('d2', 2, 2, 2));
    await t.enterText(find.byKey(const Key('name:d2')), 'Ben');
    await t.testTextInput.receiveAction(TextInputAction.done);
    await settle(t);
    expect((sentConf(l)['people'] as List).last['name'], 'Ben');
  });

  testWidgets('Ergebnis vergleichen, Teile abschalten, zurücknehmen', (
    t,
  ) async {
    final l = conf(
      result: {
        'at': DateTime.now().millisecondsSinceEpoch,
        'active': true,
        'where': 'stage',
        'strip': strip,
        'gain': [20.0, 32.5],
        'peak': -8.5,
        'snr': 31.8,
        'notes': ['Netzbrummen auf dem Eingang'],
      },
    );
    await pump(t, l);
    expect(find.text('Netzbrummen auf dem Eingang'), findsOneWidget);
    expect(find.textContaining('Vorverstärker 20,0 → 32,5 dB'), findsOneWidget);
    await t.tap(find.byKey(const Key('result:d1')));
    await settle(t);
    await t.tap(find.byKey(const Key('ab:d1')));
    expect(l.sent.last, '/soundcheck/ab ["d1",0]');
    await t.tap(find.byKey(const Key('compOn:d1')));
    final v = jsonDecode(l.sent.last.substring('/soundcheck/tweak '.length));
    expect(jsonDecode(v[1] as String)['compOn'], false);
    expect(jsonDecode(v[1] as String)['eqOn'], true);
    await t.tap(find.byKey(const Key('undo:d1')));
    expect(l.sent.last, '/soundcheck/undo ["d1"]');
  });

  testWidgets('laufender Soundcheck zeigt, wo Hilfe gebraucht wird', (t) async {
    final l = conf();
    await pump(t, l);
    expect(find.byKey(const Key('checkRun')), findsNothing);
    final changed = l.handle('/soundcheck/live', [
      jsonEncode({
        'run': {
          'id': 'd1',
          'step': 'help',
          'say': 'Dein Mikro übersteuert',
          'hint': 'Vorverstärker zurück',
        },
        'lv': [-10],
      }),
    ]);
    expect(changed, false, reason: 'Pegel zeichnen nicht die ganze App neu');
    await settle(t);
    expect(find.textContaining('Anna: Dein Mikro übersteuert'), findsOneWidget);
    await t.tap(find.text('Abbrechen'));
    expect(l.sent.last, startsWith('/soundcheck/cancel'));
  });

  testWidgets('Show-Modus: nichts ändern, aber abschalten geht', (t) async {
    final l = conf(
      open: false,
      result: {'at': 0, 'active': true, 'strip': strip, 'notes': <String>[]},
    );
    l.handle('/show/state', [
      jsonEncode({'locked': true, 'active': []}),
    ]);
    await pump(t, l);
    l.sent.clear();
    await t.tap(find.byKey(const Key('checkOpen')), warnIfMissed: false);
    expect(l.sent, isEmpty);
    await t.tap(find.byKey(const Key('result:d1')));
    await settle(t);
    await t.tap(find.byKey(const Key('ab:d1')));
    expect(l.sent.last, '/soundcheck/ab ["d1",0]');
  });
}
