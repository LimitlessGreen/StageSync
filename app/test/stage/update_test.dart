import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:theatre_companion_app/showcontrol/ui/design_system/sc_theme.dart';
import 'package:theatre_companion_app/stage/update.dart';
import 'package:theatre_companion_app/stage/update_screen.dart';

import 'stage_shell_test.dart' show FakeLink, fed, loadFont, pump;

void state(FakeLink l, Map<String, Object?> v) => l.handle('/update/state', [
      jsonEncode({
        'version': '0.2.0',
        'latest': null,
        'phase': '',
        'mb': 0,
        'err': '',
        'at': 0,
        'auto': true,
        'can': true,
        'why': '',
        'fallback': '',
        'previous': null,
        'machines': <Object>[],
        ...v
      })
    ]);

void still(FakeLink l) => l.handle('/show/state', [
      jsonEncode({'playhead': 'c2', 'active': <Object>[], 'role': 'main'})
    ]);

Future<void> page(WidgetTester t, FakeLink l,
    {Size size = const Size(420, 900)}) async {
  await loadFont(t);
  t.view.physicalSize = size;
  t.view.devicePixelRatio = 1;
  addTearDown(t.view.reset);
  await t.pumpWidget(Builder(
      builder: (c) =>
          MaterialApp(theme: ScTheme.build(c), home: UpdateScreen(l))));
  await t.pump();
}

bool on(WidgetTester t, String key) =>
    t.widget<ButtonStyleButton>(find.byKey(Key(key))).enabled;

void main() {
  test('Versionen zählen als Zahlen, Zwischenstände vergleichen sich nicht',
      () {
    expect(versionLess('0.9.9', '0.10.0'), true);
    expect(versionLess('1.0.0', '0.10.0'), false);
    expect(versionLess('0.2.0', '0.2.0'), false);
    expect(versionsDiffer('', '0.2.0'), false);
    expect(versionsDiffer('0.2.0-3-gabc', '0.2.0'), false);
  });

  testWidgets('installiert erst nach Rückfrage', (t) async {
    final l = fed();
    still(l);
    state(l, {'latest': '0.3.0', 'previous': '0.1.9'});
    await page(t, l);
    expect(find.text('Zurück zu 0.1.9'), findsOneWidget);
    await t.tap(find.byKey(const Key('updateInstall')));
    await t.pumpAndSettle();
    expect(l.sent, isEmpty);
    await t.tap(find.byKey(const Key('updateYes')));
    await t.pumpAndSettle();
    expect(l.sent, ['/update/install []']);
  });

  testWidgets('gesperrt, solange Cues laufen oder der Show-Modus an ist',
      (t) async {
    final l = fed(); // c1 läuft
    state(l, {'latest': '0.3.0', 'previous': '0.1.9'});
    await page(t, l);
    expect(on(t, 'updateInstall'), false);
    expect(on(t, 'updateBack'), false);
    expect(find.textContaining('Es laufen Cues'), findsOneWidget);
    still(l);
    l.locked = true;
    l.notifyListeners();
    await t.pump();
    expect(on(t, 'updateInstall'), false);
    expect(find.textContaining('Im Show-Modus'), findsOneWidget);
  });

  testWidgets('weitere Rechner: nur ältere lassen sich nachziehen', (t) async {
    final l = fed();
    still(l);
    Map<String, Object?> m(String n, String v, {String? s, bool upd = true}) =>
        {'name': n, 'role': 'bild', 'version': v, 'upd': upd, 'state': s};
    state(l, {
      'machines': [
        m('alt', '0.1.0'),
        m('gleich', '0.2.0'),
        m('neu', '0.3.0'),
        m('hand', '0.1.0', upd: false),
        m('faul', '0.1.0', s: 'failed'),
      ]
    });
    for (final size in const [Size(360, 1100), Size(1300, 900)]) {
      await page(t, l, size: size);
      expect(t.takeException(), null);
    }
    expect(find.byKey(const Key('machine:gleich')), findsNothing);
    expect(find.byKey(const Key('machine:neu')), findsNothing);
    expect(find.byKey(const Key('machine:hand')), findsNothing);
    expect(find.textContaining('hat nicht gewechselt'), findsOneWidget);
    await t.tap(find.byKey(const Key('machine:alt')));
    expect(l.sent, ['/update/machine ["alt"]']);
  });

  testWidgets('Meldung nach einem Rückfall und Grund, wenn es nicht geht',
      (t) async {
    final l = fed();
    still(l);
    state(l, {
      'can': false,
      'why': 'Diese Fassung stammt nicht aus einem Paket',
      'fallback':
          'Version 0.3.0 startete nicht (abgestürzt), deshalb läuft wieder 0.2.0.'
    });
    await page(t, l);
    expect(find.textContaining('startete nicht'), findsOneWidget);
    expect(find.textContaining('nicht aus einem Paket'), findsOneWidget);
    expect(find.byKey(const Key('updateCheck')), findsNothing);
  });

  testWidgets('Punkt am Menü, aber nicht im Show-Modus', (t) async {
    final l = fed();
    state(l, {'latest': '0.3.0'});
    await pump(t, l, size: const Size(1400, 900));
    final badge = find.descendant(
        of: find.byKey(const Key('menu')), matching: find.byType(Badge));
    expect(t.widget<Badge>(badge).isLabelVisible, true);
    l.locked = true;
    l.notifyListeners();
    await t.pump();
    expect(t.widget<Badge>(badge).isLabelVisible, false);
  });
}
