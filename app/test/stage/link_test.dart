// Verbindung gegen einen kleinen echten WebSocket-Server: Ausfall erkennen, PIN.
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:theatre_companion_app/stage/stage_link.dart';

void main() {
  late HttpServer srv;
  late List<WebSocket> socks;
  var pin = false;
  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    socks = [];
    srv = await HttpServer.bind('127.0.0.1', 0);
    srv.listen((r) async {
      if (WebSocketTransformer.isUpgradeRequest(r)) {
        socks.add(await WebSocketTransformer.upgrade(r));
      } else {
        r.response.write(jsonEncode({'ws': srv.port, 'pin': pin}));
        await r.response.close();
      }
    });
  });
  tearDown(() async {
    for (final s in socks) {
      await s.close();
    }
    await srv.close(force: true);
  });

  test('stummer Server gilt nach 2,5 s als verloren', () async {
    final l = StageLink();
    await l.connect('127.0.0.1:${srv.port}', '');
    expect(l.connected, isTrue);
    await Future<void>.delayed(const Duration(milliseconds: 200));
    socks.last.add(jsonEncode({
      'addr': '/show/list',
      'args': ['a']
    }));
    await Future<void>.delayed(const Duration(milliseconds: 1500));
    expect(l.connected, isTrue);
    await Future<void>.delayed(const Duration(milliseconds: 1700));
    expect(l.connected, isFalse);
    l.dispose();
  });

  test('fehlende oder falsche PIN: zurück zur Anmeldung, keine Endlosversuche',
      () async {
    pin = true;
    final l = StageLink();
    await l.connect('127.0.0.1:${srv.port}', '');
    expect(l.status, LinkStatus.idle);
    expect(l.error, contains('PIN'));
    await l.connect('127.0.0.1:${srv.port}', '99');
    await Future<void>.delayed(const Duration(milliseconds: 200));
    socks.last.add(jsonEncode({'addr': '/auth/fail', 'args': []}));
    await Future<void>.delayed(const Duration(milliseconds: 300));
    expect((l.status, l.error), (LinkStatus.idle, 'Die PIN ist falsch.'));
    l.dispose();
    pin = false;
  });

  test('nach Neustart der App von selbst verbinden, nach „Trennen“ nicht',
      () async {
    Future<StageLink> start() async {
      final l = StageLink();
      await l.loadSaved();
      await Future<void>.delayed(const Duration(milliseconds: 50));
      return l;
    }

    final a = StageLink();
    await a.connect('127.0.0.1:${srv.port}', '');
    await Future<void>.delayed(const Duration(milliseconds: 50));
    a.dispose(); // App weg, ohne zu trennen
    final b = await start();
    expect(b.connected, isTrue);
    b.disconnect();
    await Future<void>.delayed(const Duration(milliseconds: 50));
    b.dispose();
    final c = await start();
    expect(c.status, LinkStatus.idle);
    c.dispose();
  });

  test('gleicher Stand zeichnet nicht neu', () async {
    final l = StageLink();
    await l.connect('127.0.0.1:${srv.port}', '');
    await Future<void>.delayed(const Duration(milliseconds: 100));
    var n = 0;
    l.addListener(() => n++);
    for (var i = 0; i < 5; i++) {
      socks.last.add(jsonEncode({
        'addr': '/state/spk',
        'args': [0, 0, 0]
      }));
      socks.last.add(jsonEncode({
        'addr': '/meters',
        'args': [0.1 * i]
      }));
      await Future<void>.delayed(const Duration(milliseconds: 60));
    }
    expect(n, 1);
    expect(l.meters, [0.4]);
    l.dispose();
  });
}
