import 'dart:convert';

import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:theatre_companion_app/stage/stage_link.dart';
import 'package:theatre_companion_app/stage/stage_shell.dart';

class FakeLink extends StageLink {
  final sent = <String>[];
  @override
  void send(String addr, [List<Object?> args = const []]) =>
      sent.add('$addr ${jsonEncode(args)}');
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

Future<void> pump(WidgetTester t, StageLink l) async {
  SharedPreferences.setMockInitialValues({});
  t.view.physicalSize = const Size(420, 860);
  t.view.devicePixelRatio = 1;
  await t.pumpWidget(ProviderScope(
    overrides: [stageLinkProvider.overrideWith((ref) => l)],
    child: const MaterialApp(home: StageShell()),
  ));
  await t.pump(const Duration(milliseconds: 300));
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
    await t.tap(find.byIcon(Icons.close));
    await t.tap(find.text('Alles aus'));
    await t.pump(const Duration(milliseconds: 500));
    await t.tap(find.widgetWithText(FilledButton, 'Alles aus'));
    await t.pump(const Duration(milliseconds: 300));
    expect(l.sent, [
      '/show/go []',
      '/show/next []',
      '/show/stop ["c1",0.5]',
      '/show/panic []'
    ]);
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

  testWidgets('Inspizienz und Mischer', (t) async {
    final l = fed();
    await pump(t, l);
    await t.tap(find.text('Inspizienz'));
    await t.pump(const Duration(milliseconds: 500));
    expect(find.textContaining('Go+ Sequence 1'), findsOneWidget);
    expect(find.textContaining('Pause'), findsOneWidget);
    await t.tap(find.text('Mischer'));
    await t.pump(const Duration(milliseconds: 300));
    expect(find.text('-3.0 dB'), findsOneWidget);
    expect(find.text('-4.0 dB'), findsOneWidget);
    await t.tap(find.text('M'));
    final s = find.descendant(
        of: find.byKey(const Key('master')), matching: find.byType(Slider));
    await t.drag(s, const Offset(-60, 0));
    expect(l.sent.first, '/obj/moewen/mute [1]');
    expect(l.sent.skip(1).every((m) => m.startsWith('/master/gain')), isTrue);
    expect(l.sent.length, greaterThan(1));
    await t.pumpWidget(const SizedBox());
  });
}
