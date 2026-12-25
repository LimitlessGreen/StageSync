// Bild-Cues, Bildausgabe und Ausrichten: Rechnung und Bedienung.
import 'dart:convert';

import 'package:flutter/gestures.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:theatre_companion_app/stage/stage_link.dart';
import 'package:theatre_companion_app/stage/video.dart';
import 'package:theatre_companion_app/stage/video_screen.dart';
import 'package:theatre_companion_app/stage/warp_editor.dart';

import 'qlab_test.dart' show MediaFake, cue, cuesPane, key, lastOp, row;
import 'stage_shell_test.dart' show settle;

MediaFake show({Map<String, Object?> state = const {}}) {
  final l = MediaFake()..status = LinkStatus.connected;
  l.handle('/show/doc', [
    jsonEncode({
      'name': 'probe',
      'settings': {'patches': []},
      'cues': [
        cue('f', 'video', '1', {'src': 'file:sturm.mp4'}),
        cue('p', 'video', '2', {
          'src': 'file:logo.png',
          'fit': 'orig',
          'layer': 2,
          'pic': {'x': 0.2}
        }),
        cue('t', 'video', '3', {'src': 'text', 'text': 'Pause\n10 min'}),
        cue('b', 'fade', '4', {
          'target': 'p',
          'time': 2,
          'only': 'pic',
          'pic': {'opacity': 0.5}
        }),
        cue('a', 'audio', '5', {'src': 'file:a.wav'}),
      ],
    })
  ]);
  l.handle('/show/media', [
    jsonEncode([
      {
        'name': 'sturm.mp4',
        'sec': 12.0,
        'ch': 2,
        'state': 'ok',
        'pic': {'w': 1920, 'h': 1080, 'fps': 25, 'still': false}
      },
      {
        'name': 'logo.png',
        'sec': 0,
        'ch': 0,
        'state': 'ok',
        'pic': {'w': 400, 'h': 200, 'still': true, 'alpha': true}
      },
      {'name': 'a.wav', 'sec': 10.0, 'ch': 2, 'state': 'ok'},
    ])
  ]);
  l.handle('/show/state', [
    jsonEncode({'playhead': 'f', 'active': [], ...state})
  ]);
  l.handle('/video/rig', [
    jsonEncode({
      'local': false,
      'delay': 0,
      'hw': false,
      'stages': [
        {'id': 'main', 'name': 'Leinwand', 'w': 1280, 'h': 720}
      ],
      'outputs': [
        {'id': 'o1', 'name': 'Beamer', 'host': 'b1', 'stage': 'main'}
      ],
    })
  ]);
  l.handle('/video/players', [
    jsonEncode([
      {
        'name': 'b1',
        'gpu': 'Karte',
        'screens': [
          {'id': 'HDMI-1', 'w': 1280, 'h': 720},
          {'id': 'DP-2', 'w': 1920, 'h': 1080}
        ],
        'cams': [],
        'status': {
          'fps': 60,
          'outputs': {'o1': 'ok'}
        }
      }
    ])
  ]);
  return l;
}

/// zuletzt geschickter Aufbau der Bildausgabe
Map<String, dynamic> rig(MediaFake l) {
  final m = l.sent.lastWhere((m) => m.startsWith('/video/set '));
  return jsonDecode(jsonDecode(m.substring(11))[0]);
}

Future<void> open(WidgetTester t, Widget w) async {
  t.view.physicalSize = const Size(1500, 950);
  t.view.devicePixelRatio = 1;
  addTearDown(t.view.reset);
  await t.pumpWidget(MaterialApp(home: w));
  await settle(t);
}

Future<void> drag(WidgetTester t, Offset a, Offset b,
    {void Function()? held}) async {
  final g = await t.startGesture(a, kind: PointerDeviceKind.mouse);
  for (var i = 1; i <= 10; i++) {
    await g.moveTo(Offset.lerp(a, b, i / 10)!);
    await t.pump(const Duration(milliseconds: 16));
  }
  held?.call();
  await g.up();
  await t.pump();
}

void main() {
  test('Größe auf der Leinwand je nach Anpassung und Beschnitt', () {
    const s = PicStage('m', 'M', 1280, 720);
    const no = [0.0, 0.0, 0.0, 0.0];
    expect(picSize(400, 200, '', no, s), (1280, 640));
    expect(picSize(400, 200, 'cover', no, s), (1440, 720));
    expect(picSize(400, 200, 'stretch', no, s), (1280, 720));
    expect(picSize(400, 200, 'orig', no, s), (400, 200));
    expect(picSize(400, 200, 'orig', [0.25, 0, 0.25, 0.5], s), (200, 100));
  });

  test('Werte wie die Vorgabe werden nicht gespeichert', () {
    expect(picWith({'x': 0.2, 'opacity': 0.5}, {'x': 0, 'scale': 2}),
        {'opacity': 0.5, 'scale': 2.0});
    expect(picWith(null, {'scale': 1}), isEmpty);
  });

  test('Gitter behält beim Verfeinern seine Form', () {
    expect(
        flatGrid(3, 2), [(0, 0), (0.5, 0), (1, 0), (0, 1), (0.5, 1), (1, 1)]);
    const ecken = <Pt>[(0.1, 0), (0.9, 0.1), (0, 1), (1, 1)];
    final fein = regrid(ecken, 2, 2, 5, 5);
    expect(fein.length, 25);
    expect(fein[2].$1, closeTo(0.5, 1e-9)); // Mitte der Oberkante
    expect(fein[2].$2, closeTo(0.05, 1e-9));
    expect(regrid(fein, 5, 5, 2, 2), ecken);
  });

  test('Dateien werden zu Bild- oder Audio-Cues', () {
    final l = show();
    l.addFileCues(['file:sturm.mp4', 'file:logo.png', 'file:a.wav'],
        after: 'a');
    expect([for (final c in lastOp(l)['cues']) c['type']],
        ['video', 'video', 'audio']);
  });

  testWidgets('Reiter Bild: Zahl, laufendes Bild ziehen, Mitte rastet ein',
      (t) async {
    final l = show(state: {
      'active': [
        {'id': 'p', 'pos': 1.0, 'len': 0}
      ]
    });
    await cuesPane(t, l);
    expect(find.text('„Pause 10 min“'), findsOneWidget);
    await t.tap(row('p'));
    await settle(t);
    await t.tap(key('tab:pic'));
    await settle(t);
    await t.enterText(key('f:pic.y'), '-12,5');
    await t.testTextInput.receiveAction(TextInputAction.done);
    expect(lastOp(l)['patch'], {
      'pic': {'x': 0.2, 'y': -0.125}
    });
    l.handle('/show/doc', [jsonEncode(l.doc)]);
    l.notifyListeners();
    await settle(t);

    final area = t.getRect(key('picArea'));
    final w = area.width - 44, mid = area.center;
    l.sent.clear();
    await drag(t, mid + Offset(0.2 * w, 0), mid + Offset(3, 0.1 * w), held: () {
      // unterwegs: nur das laufende Bild, nicht die Show
      expect(l.sent.any((m) => m.startsWith('/show/pic ["p"')), isTrue);
      expect(l.sent.any((m) => m.startsWith('/show/op')), isFalse);
    });
    final p = lastOp(l)['patch']['pic'] as Map;
    expect(p.containsKey('x'), isFalse, reason: 'rastet auf der Mitte ein');
    expect(p['y'], closeTo(0.1 * 16 / 9, 0.02));
    await t.pump(const Duration(seconds: 1));
    await t.tap(key('tab:cue'));
    await t.pumpWidget(const SizedBox());
  });

  testWidgets('Bild-Cue: Quelle wechseln, Textgröße, Bild-Fade', (t) async {
    final l = show();
    await cuesPane(t, l);
    await t.tap(row('t'));
    await settle(t);
    await t.tap(key('tab:cue')); // der Inspektor merkt sich den Reiter
    await settle(t);
    await t.enterText(key('f:style.size'), '20');
    await t.testTextInput.receiveAction(TextInputAction.done);
    expect(lastOp(l)['patch'], {
      'style': {'size': 0.2}
    });
    await t.tap(key('f:kind'));
    await settle(t);
    await t.tap(find.text('Farbfläche').last);
    await settle(t);
    expect(lastOp(l)['patch'], {'src': 'color:#000000'});

    await t.tap(row('b'));
    await settle(t);
    expect(find.textContaining('Deckkraft 50 %'), findsOneWidget);
    await t.ensureVisible(key('f:pic.x'));
    await t.enterText(key('f:pic.x'), '30');
    await t.testTextInput.receiveAction(TextInputAction.done);
    expect(lastOp(l)['patch'], {
      'pic': {'opacity': 0.5, 'x': 0.3}
    });
    // leer = dieser Wert bleibt, wie er ist
    await t.ensureVisible(key('f:pic.opacity'));
    await t.enterText(key('f:pic.opacity'), '');
    await t.testTextInput.receiveAction(TextInputAction.done);
    expect((lastOp(l)['patch']['pic'] as Map).containsKey('opacity'), isFalse);
    await t.pumpWidget(const SizedBox());
  });

  testWidgets('Bildausgabe: Bildschirm, neuer Ausgang, Testbild', (t) async {
    final l = show();
    await open(t, VideoScreen(l));
    expect(find.text('läuft'), findsOneWidget);
    await t.tap(key('out:o1:screen'));
    await settle(t);
    await t.tap(find.textContaining('DP-2').last);
    await settle(t);
    expect(rig(l)['outputs'][0]['screen'], 'DP-2');
    await t.ensureVisible(key('outAdd'));
    await t.tap(key('outAdd'));
    await settle(t);
    expect(rig(l)['outputs'], hasLength(2));

    // Testbild bleibt an, wenn man vom Ausrichten zurückkommt, und geht mit der Seite aus
    await t.tap(key('test'));
    await settle(t);
    expect(l.sent.last, '/video/test [1,""]');
    await t.ensureVisible(key('out:o1:warp'));
    await t.tap(key('out:o1:warp'));
    await settle(t);
    await t.pump(const Duration(seconds: 1));
    expect(l.sent.last, '/video/test [1,"main"]');
    await t.pageBack();
    await t.pumpAndSettle(const Duration(milliseconds: 100),
        EnginePhase.sendSemanticsUpdate, const Duration(seconds: 5));
    expect(l.sent.last, '/video/test [1,""]');
    await t.pumpWidget(const SizedBox());
    expect(l.sent.last, '/video/test [0,""]');
  });

  testWidgets('Ausrichten: Ecke ziehen, Pfeiltasten, Maske', (t) async {
    final l = show();
    await open(t, WarpScreen(l, 'o1'));
    final a = t.getRect(find.byType(OutputPreview));
    await drag(t, a.topLeft, a.topLeft + Offset(a.width / 10, a.height / 5));
    List grid() => rig(l)['outputs'][0]['grid'] as List;
    expect(grid()[0][0], closeTo(0.1, 0.02));
    expect(grid()[0][1], closeTo(0.2, 0.02));
    expect(grid().skip(1), [
      [1.0, 0.0],
      [0.0, 1.0],
      [1.0, 1.0]
    ]);
    final x = grid()[0][0] as num;
    await t.sendKeyEvent(LogicalKeyboardKey.arrowRight);
    await t.pump(const Duration(milliseconds: 120));
    expect(grid()[0][0] - x, closeTo(1 / 1280, 2e-5));
    await t.pump(const Duration(seconds: 1));
    await t.ensureVisible(key('maskAdd'));
    await t.tap(key('maskAdd'));
    await settle(t);
    expect(rig(l)['outputs'][0]['masks'], hasLength(1));
    await t.pump(const Duration(seconds: 1));
    await t.pumpWidget(const SizedBox());
    expect(l.sent.last, '/video/test [0,""]');
  });

  testWidgets('Showmodus: Ausrichten ist gesperrt', (t) async {
    final l = show()..locked = true;
    await open(t, WarpScreen(l, 'o1'));
    final a = t.getRect(find.byType(OutputPreview));
    await drag(t, a.topLeft, a.topLeft + const Offset(50, 50));
    await t.sendKeyEvent(LogicalKeyboardKey.arrowRight);
    await t.pump(const Duration(seconds: 1));
    expect(l.sent.where((m) => m.startsWith('/video/set')), isEmpty);
    await t.pumpWidget(const SizedBox());
  });
}
