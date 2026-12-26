// Was StageSync zum QLab-Ersatz macht: Audio-Dateien, Wellenform, Listen und Carts, Mehrfachauswahl, Tasten.
import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter/gestures.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:theatre_companion_app/stage/cue_clip.dart';
import 'package:theatre_companion_app/stage/cue_text.dart';
import 'package:theatre_companion_app/stage/media.dart';
import 'package:theatre_companion_app/stage/stage_link.dart';

import 'stage_shell_test.dart' show FakeLink, pump, settle;

const desk = Size(1400, 900);

class MediaFake extends FakeLink {
  @override
  Future<Peaks?> fetchPeaks(MediaFile f) async => Peaks(
      Int8List((f.sec * Peaks.perSec).round() * 2)..fillRange(0, 400, 90));
}

Map<String, Object?> cue(String id, String type, String number,
        [Map<String, Object?> more = const {}]) =>
    {
      'id': id,
      'type': type,
      'number': number,
      'name': '',
      'cont': 'none',
      'group': '',
      'armed': true,
      ...more
    };

MediaFake show({Map<String, Object?> state = const {}}) {
  final l = MediaFake()..status = LinkStatus.connected;
  l.handle('/show/doc', [
    jsonEncode({
      'name': 'probe',
      'settings': {'patches': []},
      'lists': [
        {'id': 'k', 'name': 'Geräusche', 'kind': 'cart', 'rows': 2, 'cols': 3},
        {'id': 'u', 'name': 'Umbau', 'kind': 'list'},
      ],
      'cues': [
        cue('g', 'group', '1', {'name': 'Einlass', 'mode': 'playlist'}),
        cue('a', 'audio', '1.1',
            {'src': 'file:a.wav', 'group': 'g', 'gain': -3}),
        cue('b', 'audio', '1.2',
            {'src': 'file:b.wav', 'group': 'g', 'gain': -6}),
        cue('s', 'audio', '2', {
          'src': 'file:a.wav',
          'name': 'Regen',
          'gain': 0,
          'start': 1.0,
          'slices': [
            [4.0, -1],
            [8.0, 1]
          ]
        }),
        cue('m', 'memo', '3', {'name': 'Black', 'key': 'K'}),
        cue('x', 'audio', '', {
          'src': 'file:b.wav',
          'name': 'Donner',
          'inlist': 'k',
          'cell': 4,
          'key': 'D',
          'release': true
        }),
        cue('w', 'wait', '9', {'inlist': 'u', 'time': 2}),
      ],
    })
  ]);
  l.handle('/show/media', [
    jsonEncode([
      {'name': 'a.wav', 'sec': 10.0, 'ch': 2, 'lufs': -18.0, 'state': 'ok'},
      {'name': 'b.wav', 'sec': 20.0, 'ch': 1, 'lufs': -33.0, 'state': 'ok'},
    ])
  ]);
  l.handle('/setup/speakers', ['L', -5, 0, 'main', 'R', 5, 0, 'main']);
  l.handle('/show/state', [
    jsonEncode({'playhead': 's', 'active': [], ...state})
  ]);
  return l;
}

Map<String, dynamic> lastOp(FakeLink l) {
  expect(l.sent.last, startsWith('/show/op '));
  return jsonDecode(jsonDecode(l.sent.last.substring(9))[0]);
}

Future<void> cuesPane(WidgetTester t, FakeLink l, [Size size = desk]) async {
  await pump(t, l, size: size);
  await t.tap(find.text('Cues'));
  await settle(t);
}

Future<void> ctrl(WidgetTester t, LogicalKeyboardKey k,
    {bool shift = false}) async {
  await t.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
  if (shift) await t.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
  await t.sendKeyEvent(k);
  if (shift) await t.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
  await t.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
}

Finder row(String id) => find.byKey(ValueKey('cue:$id'));
Finder key(String k) => find.byKey(Key(k));

void main() {
  test('Zeiten: lesen, schreiben, Spieldauer mit Abschnitten', () {
    expect(parseTime('1:02,5'), 62.5);
    expect(parseTime('-10'), -10);
    expect(parseTime('1:00:01'), 3601);
    expect(parseTime('abc'), isNull);
    expect(timeField(62.5), '1:02,5');
    expect(timeField(605), '10:05');
    expect(timeField(-3.25), '-3,25');
    expect(fmtLen(3.6), '0:03,6');
    expect(fmtLen(59.96), '1:00');
    expect(fmtLen(3725), '1:02:05');
    final l = show();
    expect(playTime(l, l.cue('a')!), 10);
    expect(playTime(l, l.cue('s')!), -1);
    expect(
        playTime(l, {
          ...l.cue('s')!,
          'slices': [
            [4.0, 3],
            [8.0, 0]
          ],
          'loops': 2,
          'rate': 2.0
        }),
        (3 + 12) * 2 / 2);
    // Zeiger: was die Playlist selbst startet, wird übersprungen
    expect(cueAfter(l, l.cue('g')!)?['id'], 's');
    expect(cueAfter(l, l.cue('m')!), isNull); // die andere Liste zählt nicht
  });

  testWidgets('Listen und Cart: wechseln, auslösen, eigene Tasten', (t) async {
    final l = show();
    await pump(t, l, size: desk);
    expect(find.byKey(const ValueKey('row:w')), findsNothing);
    expect(find.byKey(const ValueKey('row:x')), findsNothing);
    await t.tap(key('list:u'));
    expect(l.sent, ['/show/cuelist ["u"]']);
    l.sent.clear();
    // der Cart ist nur hier offen: GO bleibt bei der Liste
    await t.tap(key('list:k'));
    await settle(t);
    expect(l.sent, isEmpty);
    await t.tap(key('cart:x'));
    expect(l.sent, ['/show/fire ["x"]']);
    await t.tap(key('go'));
    expect(l.sent.last, '/show/go ["s"]');
    l.sent.clear();
    // Taste am Bedienplatz, Loslassen wird gemeldet
    await t.sendKeyDownEvent(LogicalKeyboardKey.keyD);
    await t.sendKeyRepeatEvent(LogicalKeyboardKey.keyD);
    await t.sendKeyUpEvent(LogicalKeyboardKey.keyD);
    await t.sendKeyEvent(LogicalKeyboardKey.keyE); // gehört niemandem
    expect(l.sent, ['/show/key ["D",1]', '/show/key ["D",0]']);
    await t.pumpWidget(const SizedBox());
  });

  testWidgets('Läuft: Playlist weiterschalten, springen, Schleife verlassen',
      (t) async {
    final l = show(state: {
      'active': [
        {
          'id': 'g',
          'state': 'run',
          'el': 1.0,
          'pre': 0,
          'dur': -1,
          'track': [1, 2]
        },
        {
          'id': 's',
          'state': 'run',
          'el': 1.0,
          'pre': 0,
          'dur': -1,
          'pos': 5.0,
          'rate': 1.0
        },
      ],
      'post': [
        {'id': 'm', 'el': 0.5, 'of': 3.0}
      ]
    });
    await pump(t, l, size: desk);
    expect(find.text('Einlass · 1 von 2'), findsOneWidget);
    expect(find.text('nach 3  Black'), findsOneWidget);
    await t.tap(key('trackNext:g'));
    await t.tap(key('devamp:s'));
    await t.tap(key('seek:s')); // Mitte = 5 s
    expect(l.sent.take(2), ['/show/track ["g",1]', '/show/devamp ["s"]']);
    expect(l.sent.last, '/show/seek ["s",5.0]');
    await t.pumpWidget(const SizedBox());
  });

  testWidgets('Mehrere Cues: wählen, zusammen ändern, gruppieren, löschen',
      (t) async {
    final l = show();
    await cuesPane(t, l);
    await t.tap(row('a'));
    await settle(t);
    await t.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
    await t.tap(row('b'));
    await t.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
    await settle(t);
    expect(find.text('2 Audio-Cues'), findsOneWidget);
    expect(find.text('verschieden'), findsWidgets); // Pegel
    await t.enterText(key('f:fadeIn'), '1,5');
    await t.testTextInput.receiveAction(TextInputAction.done);
    expect(lastOp(l), {
      'op': 'set',
      'ids': ['a', 'b'],
      'patch': {'fadeIn': 1.5}
    });
    FocusManager.instance.primaryFocus?.unfocus();
    await settle(t);
    await ctrl(t, LogicalKeyboardKey.keyG);
    expect(lastOp(l)['ids'], ['a', 'b']);
    expect(lastOp(l)['op'], 'group');
    // Umschalt: bis hierher
    await t.tap(row('a'));
    await t.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
    await t.tap(row('m'));
    await t.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
    await settle(t);
    await t.sendKeyEvent(LogicalKeyboardKey.delete);
    expect(lastOp(l), {
      'op': 'del',
      'ids': ['a', 'b', 's', 'm']
    });
    await t.pumpWidget(const SizedBox());
  });

  testWidgets('Zwischenablage: Gruppe samt Inhalt, Eigenschaften übertragen',
      (t) async {
    String? clip;
    t.binding.defaultBinaryMessenger
        .setMockMethodCallHandler(SystemChannels.platform, (c) async {
      if (c.method == 'Clipboard.setData') clip = c.arguments['text'];
      if (c.method == 'Clipboard.getData') return {'text': clip};
      return null;
    });
    final l = show();
    await cuesPane(t, l);
    await t.tap(row('g'));
    await settle(t);
    await ctrl(t, LogicalKeyboardKey.keyC);
    await t.tap(row('m'));
    await ctrl(t, LogicalKeyboardKey.keyV);
    await settle(t);
    final op = lastOp(l);
    expect(op['op'], 'paste');
    expect(op['after'], 'm');
    expect([for (final c in op['cues']) c['id']], ['g', 'a', 'b']);

    // Pegel von 1.1 auf Cue 2; die Zeiten von Cue 2 bleiben
    await t.tap(row('a'));
    await settle(t);
    await ctrl(t, LogicalKeyboardKey.keyC);
    await t.tap(row('s'));
    await settle(t);
    await ctrl(t, LogicalKeyboardKey.keyV, shift: true);
    await settle(t);
    await t.tap(key('partsOk'));
    await settle(t);
    final p = lastOp(l);
    expect(p['id'], 's');
    expect(p['patch']['gain'], -3);
    expect(p['patch'].containsKey('start'), isFalse);
    expect(partPatch({'type': 'audio'}, {'time'})['loops'], 1);
    await t.pump(const Duration(seconds: 3)); // Hinweis läuft ab
    await t.pumpWidget(const SizedBox());
  });

  testWidgets('Wellenform: Anfang ziehen, teilen, endlos, Kurve', (t) async {
    final l = show();
    await cuesPane(t, l);
    await t.tap(row('s'));
    await settle(t);
    final wave = t.getRect(key('wave'));
    double x(double s) => wave.left + s / 10 * wave.width;
    final y = wave.center.dy;
    Future<void> drag(Offset a, Offset b) async {
      final g = await t.startGesture(a, kind: PointerDeviceKind.mouse);
      for (var i = 1; i <= 5; i++) {
        await g.moveTo(Offset.lerp(a, b, i / 5)!);
        await t.pump();
      }
      await g.up();
      await t.pump();
    }

    await drag(Offset(x(1), y), Offset(x(2), y));
    expect(lastOp(l)['patch']['start'], closeTo(2, 0.02));
    // Marke bei 4 s auf 5 s, die Zahl der Durchgänge bleibt
    await drag(Offset(x(4), y), Offset(x(5), y));
    final s = lastOp(l)['patch']['slices'] as List;
    expect(s[0][0], closeTo(5, 0.02));
    expect(s[0][1], -1);
    expect(s[1], [8.0, 1]);
    l.handle('/show/doc', [jsonEncode(l.doc)]); // Server lehnt ab: alter Stand
    l.notifyListeners();
    await settle(t);

    // Strich setzen und dort teilen
    await t.tapAt(Offset(x(6), y));
    await settle(t);
    expect(l.sent.where((m) => m.startsWith('/show/seek')), isEmpty);
    await t.tap(key('waveMark'));
    final cut = lastOp(l)['patch']['slices'] as List;
    expect(cut.length, 3);
    expect(cut[1][0], closeTo(6, 0.02));
    l.handle('/show/doc', [jsonEncode(l.doc)]);
    l.notifyListeners();
    await settle(t);
    // Schild des ersten Abschnitts: zweimal
    await t.tap(key('seg:0'));
    await settle(t);
    await t.tap(find.text('2-mal').last);
    await settle(t);
    expect((lastOp(l)['patch']['slices'] as List).first, [0.0, 2]);

    // Kurve: ein Punkt dort, wo getippt wird
    await t.tap(key('waveEnv'));
    await settle(t);
    await t.tapAt(Offset(x(3), wave.top + 60));
    await t.pump(const Duration(milliseconds: 400));
    final env = lastOp(l)['patch']['env'] as List;
    expect(env.length, 1);
    expect(env[0][0], closeTo(3, 0.02));
    await t.pumpWidget(const SizedBox());
  });

  testWidgets('Pegel: feste Lautsprecher, Lautheit angleichen', (t) async {
    final l = show();
    final doc = jsonDecode(jsonEncode(l.doc)) as Map<String, dynamic>;
    (doc['cues'] as List).firstWhere((c) => c['id'] == 's')['route'] = 'direct';
    l.handle('/show/doc', [jsonEncode(doc)]);
    await cuesPane(t, l);
    await t.tap(row('s'));
    await settle(t);
    await t.tap(key('tab:level'));
    await settle(t);
    // Doppelklick auf Kanal 1 → rechts: 0 dB, der Rest bleibt, wie er ohne Angaben klang
    await t.tap(key('lv:R:0'));
    await t.pump(const Duration(milliseconds: 80));
    await t.tap(key('lv:R:0'));
    await t.pump(const Duration(milliseconds: 400));
    expect(lastOp(l)['patch']['levels'], {
      'L': [0, -60],
      'R': [0, 0]
    });
    await t.tap(key('match'));
    await settle(t);
    await t.enterText(key('lufs'), '-20');
    await t.tap(key('lufsOk'));
    await settle(t);
    expect(lastOp(l)['ops'], [
      {
        'op': 'settings',
        'patch': {'lufs': -20.0}
      },
      {
        'op': 'set',
        'id': 's',
        'patch': {'gain': -2.0}
      }
    ]);
    await t.tap(key('tab:cue'));
    await t.pumpWidget(const SizedBox());
  });

  testWidgets('Auslöser: Taste aufnehmen, Wochentage', (t) async {
    final l = show();
    await cuesPane(t, l);
    await t.tap(row('m'));
    await settle(t);
    await t.tap(key('tab:trig'));
    await settle(t);
    await t.tap(key('f:key'));
    await t.pump();
    l.sent.clear();
    await t.sendKeyEvent(LogicalKeyboardKey.space); // geht nicht als Auslöser
    await t.sendKeyEvent(LogicalKeyboardKey.f5);
    await settle(t);
    expect(l.sent.length, 1);
    expect(lastOp(l)['patch'], {'key': 'F5'});
    // danach gelten die Kürzel wieder
    await t.sendKeyEvent(LogicalKeyboardKey.space);
    expect(l.sent.last, startsWith('/show/go'));
    await t.enterText(key('f:wall'), '19:30');
    await t.testTextInput.receiveAction(TextInputAction.done);
    expect(lastOp(l)['patch'], {'wall': '19:30'});
    await t.tap(key('tab:cue'));
    await t.pumpWidget(const SizedBox());
  });

  testWidgets('Cart bearbeiten: neue Dateien-Cues bekommen freie Plätze',
      (t) async {
    final l = show();
    await cuesPane(t, l);
    await t.tap(key('list:k'));
    await settle(t);
    expect(key('cell:0'), findsOneWidget);
    expect(key('cell:4'), findsNothing); // belegt
    await t.tap(key('cart:x')); // wählt, löst nicht aus
    await settle(t);
    expect(l.sent, isEmpty);
    expect(find.text('Audio-Cue'), findsOneWidget);
    await t.tap(key('addCue'));
    await settle(t);
    await t.tap(key('new:audio'));
    await settle(t);
    expect(lastOp(l)['cue'], {'type': 'audio', 'inlist': 'k', 'cell': 0});
    l.addFileCues(['file:neu_1.wav'], cart: 'k', cells: [2]);
    final p = lastOp(l);
    expect(p['list'], 'k');
    expect(p['cues'][0]['cell'], 2);
    expect(p['cues'][0]['name'], 'neu 1');
    // zurück zur Liste: Liste anlegen
    await t.tap(key('listAdd'));
    await settle(t);
    await t.tap(key('listAdd:cart'));
    await settle(t);
    await t.tap(key('rows+'));
    await t.tap(key('listOk'));
    await settle(t);
    expect(lastOp(l)['patch'],
        {'name': 'Cart', 'kind': 'cart', 'rows': 5, 'cols': 4});
    await t.pumpWidget(const SizedBox());
  });

  testWidgets('Handy: Cue öffnet Inspektor mit Wellenform; Sammeln per Druck',
      (t) async {
    final l = show();
    await cuesPane(t, l, const Size(400, 820));
    await t.longPress(row('s'));
    await settle(t);
    await t.tap(row('m'));
    await settle(t);
    expect(find.text('2 gewählt'), findsOneWidget);
    await t.tap(find.byTooltip('Auswahl aufheben'));
    await settle(t);
    await t.tap(row('s'));
    await settle(t);
    await t.tap(key('tab:time'));
    await settle(t);
    expect(key('wave'), findsOneWidget);
    // das Blatt nimmt erst die halbe Höhe, GO bleibt zu sehen
    expect(key('go'), findsOneWidget);
    await t.ensureVisible(key('loopOn'));
    await settle(t);
    await t.tap(key('loopOn'));
    expect(lastOp(l)['patch'], {'loops': 0});
    await t.tap(key('tab:cue'));
    await t.pumpWidget(const SizedBox());
  });
}
