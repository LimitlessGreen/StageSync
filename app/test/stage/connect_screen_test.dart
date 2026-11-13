import 'package:flutter/foundation.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:theatre_companion_app/stage/connect_screen.dart';
import 'package:theatre_companion_app/stage/discovery.dart';
import 'package:theatre_companion_app/stage/stage_link.dart';

class FakeLink extends StageLink {
  final calls = <String>[];
  @override
  Future<void> connect(String h, String p) async => calls.add('$h|$p');
}

Future<FakeLink> pump(WidgetTester t, List<FoundServer> found) async {
  SharedPreferences.setMockInitialValues({});
  final l = FakeLink();
  await t.pumpWidget(ProviderScope(
    overrides: [
      stageLinkProvider.overrideWith((ref) => l),
      discoverProvider.overrideWithValue(() async => found),
    ],
    child: const MaterialApp(home: ConnectScreen()),
  ));
  await t.pump();
  return l;
}

void main() {
  test('Verweis aus dem QR-Code', () {
    expect(StageLink.parseLink('stagesync://10.0.0.5:18080?pin=47%2011'),
        ('10.0.0.5:18080', '47 11'));
    expect(
        StageLink.parseLink('stagesync://pult.local'), ('pult.local:8080', ''));
    expect(StageLink.parseLink('http://10.0.0.5:8080/remote.html?pin=1'),
        ('10.0.0.5:8080', '1'));
    expect(StageLink.parseLink('https://example.org'), isNull);
    expect(StageLink.parseLink('WIFI:S:netz;;'), isNull);
    expect(StageLink.parseLink(StageLink.linkUri('192.168.1.7', 'a&b=c')),
        ('192.168.1.7:8080', 'a&b=c'));
  });

  testWidgets('gefundener Server ohne PIN verbindet sofort', (t) async {
    final l = await pump(t, const [FoundServer('pult', '10.0.0.5:8080')]);
    expect(find.text('IM NETZ GEFUNDEN'), findsOneWidget);
    await t.tap(find.byKey(const Key('found:10.0.0.5:8080')));
    await t.pump();
    expect(l.calls, ['10.0.0.5:8080|']);
    await t.pumpWidget(const SizedBox());
  });

  testWidgets('gefundener Server mit PIN wartet auf die PIN', (t) async {
    final l = await pump(t, const [
      FoundServer('pult', '10.0.0.5:8080', pin: true),
      FoundServer('reserve', '10.0.0.6:8080', pin: true, backup: true),
    ]);
    expect(find.text('reserve (Backup)'), findsOneWidget);
    await t.tap(find.byKey(const Key('found:10.0.0.5:8080')));
    await t.pump();
    expect(l.calls, isEmpty);
    await t.enterText(find.byKey(const Key('pin')), '4711');
    await t.ensureVisible(find.text('Verbinden'));
    await t.tap(find.text('Verbinden'));
    await t.pump();
    expect(l.calls, ['10.0.0.5:8080|4711']);
    await t.pumpWidget(const SizedBox());
  });

  testWidgets('ohne Fund keine Liste; Scanner nur auf dem Handy', (t) async {
    await pump(t, const []);
    expect(find.text('IM NETZ GEFUNDEN'), findsNothing);
    expect(find.byKey(const Key('scan')),
        findsOneWidget); // Tests laufen als Android
    await t.pumpWidget(const SizedBox());
    debugDefaultTargetPlatformOverride = TargetPlatform.linux;
    await pump(t, const []);
    expect(find.byKey(const Key('scan')), findsNothing);
    await t.pumpWidget(const SizedBox());
    debugDefaultTargetPlatformOverride = null;
  });
}
