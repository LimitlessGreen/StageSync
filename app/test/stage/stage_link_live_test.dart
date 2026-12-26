// ignore_for_file: avoid_print
// Prüfung gegen einen laufenden stageserver. Läuft nur mit STAGE_TEST_HOST (z. B. localhost:18080),
// sonst übersprungen. Startet ein GO, fährt Master und einen Objekt-Fader und prüft, was zurückkommt.
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:theatre_companion_app/stage/discovery_io.dart';
import 'package:theatre_companion_app/stage/stage_link.dart';

Future<void> until(bool Function() ok, String what, {int ms = 5000}) async {
  final end = DateTime.now().add(Duration(milliseconds: ms));
  while (!ok()) {
    if (DateTime.now().isAfter(end)) fail('Zeitüberschreitung: $what');
    await Future<void>.delayed(const Duration(milliseconds: 50));
  }
}

void main() {
  final host = Platform.environment['STAGE_TEST_HOST'];
  test('App-Verbindung am stageserver', () async {
    SharedPreferences.setMockInitialValues({});
    final l = StageLink();
    await l.connect(host!, Platform.environment['STAGE_TEST_PIN'] ?? '');
    await until(() => l.connected, 'verbunden');
    l.setLocked(false); // im Show-Modus weist der Server Änderungen ab
    await until(() => l.doc != null && l.objs.isNotEmpty, 'Show und Objekte');
    print(
        'Show ${l.doc!['name']}: ${l.cues.length} Cues, ${l.objs.length} Objekte, Zeiger ${l.playhead}');

    // GO: Zeiger rückt weiter, der erste Cue läuft
    final first = l.playhead;
    l.send('/show/go');
    await until(() => l.playhead != first, 'Zeiger nach GO');
    print(
        'nach GO: Zeiger ${l.playhead}, aktiv ${l.active.map((a) => '${a.id}/${a.state}').join(',')}');
    expect(
        l.active.any((a) => a.id == first) || l.cue(first)!['type'] == 'memo',
        isTrue);

    // Master
    l.send('/master/gain', [-12.5]);
    await until(() => l.master == -12.5, 'Master -12.5');
    l.send('/master/gain', [0.0]);

    // Objekt-Fader und Stumm
    final o = l.objs.first;
    l.send('${o.path}/gain', [o.gain - 3, 0.1]);
    await until(
        () =>
            (l.objs.firstWhere((x) => x.id == o.id).gain - (o.gain - 3)).abs() <
            0.01,
        'Objektpegel');
    l.send('${o.path}/mute', [1]);
    await until(
        () => l.objs.firstWhere((x) => x.id == o.id).mute, 'Objekt stumm');
    l.send('${o.path}/mute', [0]);
    l.send('${o.path}/gain', [o.gain, 0.1]);

    // Stopp beendet alles
    l.send('/show/stop');
    await until(() => l.active.isEmpty, 'alles gestoppt', ms: 8000);

    // Server im Netz finden (nur wenn er freigegeben ist) und Verweis für das Handy
    if (l.addrs.isNotEmpty) {
      print('Verweise: ${l.phoneLinks}');
      final found = await discoverServers();
      print(
          'gefunden: ${found.map((f) => '${f.name} ${f.host} pin=${f.pin}').join(', ')}');
      final port = host.split(':').last;
      expect(found.any((f) => f.host.endsWith(':$port')), isTrue);
      final link = StageLink.parseLink(l.phoneLinks.first)!;
      final l2 = StageLink();
      await l2.connect(link.$1, link.$2);
      await until(
          () => l2.connected && l2.doc != null, 'über Verweis verbunden');
      l2.disconnect();
      l2.dispose();
    }

    // Einstellungen: Ziel auf einen Mitleser (STAGE_TEST_OSC = Port), MA3-Probe und MA3-Cue per GO
    final oscPort = int.tryParse(Platform.environment['STAGE_TEST_OSC'] ?? '');
    if (oscPort != null) {
      final rx =
          await RawDatagramSocket.bind(InternetAddress.loopbackIPv4, oscPort);
      final got = <String>[];
      rx.listen((_) {
        final d = rx.receive();
        if (d != null) {
          got.add(String.fromCharCodes(d.data.where((b) => b >= 32)));
        }
      });
      final before = l.patches;
      l.setSettings({
        'patches': [
          ...before,
          {
            'id': 'apptest',
            'name': 'Mitleser',
            'host': '127.0.0.1',
            'port': oscPort,
            'prefix': '/gma3/'
          }
        ]
      });
      await until(
          () => l.patches.any((p) => p['id'] == 'apptest'), 'Ziel angelegt');
      expect(l.patches.last['prefix'],
          'gma3'); // Schrägstriche schneidet der Kern ab
      l.testPatch('apptest', 'Go+ Sequence 7');
      await until(() => got.isNotEmpty, 'Probe beim Mitleser');
      print('Mitleser: ${got.last}');
      expect(got.last, contains('/gma3/cmd'));
      expect(got.last, contains('Go+ Sequence 7'));
      // MA3-Cue anlegen, auslösen, wieder löschen
      got.clear();
      final n = l.cues.length;
      l.send('/show/op', [
        '{"op":"add","cue":{"type":"ma3","name":"App-Probe","patch":"apptest","cmd":"Goto Cue 3 Sequence 1"}}'
      ]);
      await until(() => l.cues.length == n + 1, 'MA3-Cue angelegt');
      final cue = l.cues.firstWhere((c) => c['name'] == 'App-Probe');
      l.send('/show/fire', [cue['id']]);
      await until(() => got.isNotEmpty, 'MA3-Cue beim Mitleser');
      print('Mitleser: ${got.last}');
      expect(got.last, contains('Goto Cue 3 Sequence 1'));
      l.send('/show/op', ['{"op":"del","ids":["${cue['id']}"]}']);
      await until(() => l.cues.length == n, 'MA3-Cue gelöscht');
      l.setSettings({'patches': before});
      await until(() => l.patches.length == before.length, 'Ziel entfernt');
      final ports = await l.midiPorts();
      print('MIDI-Anschlüsse: $ports');
      rx.close();
    }

    // Editor: Cue anlegen (kommt über die eigene Marke zurück), ändern, verschieben, rückgängig, löschen
    {
      final n = l.cues.length;
      final ids = <String>[];
      final sub = l.added.listen(ids.add);
      await until(() => l.scenes.isNotEmpty && l.sources.isNotEmpty,
          'Szenen und Klänge');
      print(
          'Szenen ${l.scenes}, ${l.sources.length} Klänge, Abläufe ${l.seqs}');
      l.addCue({'type': 'wait'}, after: l.cues.first['id'] as String);
      await until(() => ids.isNotEmpty, 'eigener Cue gemeldet');
      final id = ids.first;
      expect(l.cues[1]['id'], id); // hinter dem ersten
      l.setCue(id, {'time': 2.5, 'name': 'App-Pause', 'color': '#5cc46a'});
      await until(() => l.cue(id)?['name'] == 'App-Pause', 'Cue geändert');
      expect(l.cue(id)!['time'], 2.5);
      l.op({
        'op': 'move',
        'ids': [id],
        'before': '',
        'group': ''
      });
      await until(() => l.cues.last['id'] == id, 'Cue ans Ende');
      await until(() => l.undo > 0, 'rücknehmbar');
      l.send('/show/undo');
      await until(() => l.cues[1]['id'] == id, 'Verschieben zurückgenommen');
      l.op({
        'op': 'del',
        'ids': [id]
      });
      await until(() => l.cues.length == n, 'Cue gelöscht');
      await sub.cancel();
    }

    // Show wechseln und zurück
    await until(() => l.shows.isNotEmpty, 'Show-Liste');
    final here = l.doc!['name'] as String;
    final other = l.shows.where((n) => n != here).firstOrNull;
    print('Shows: ${l.shows}, geöffnet: $here');
    if (other != null) {
      l.openShow(other);
      await until(() => l.doc!['name'] == other, 'Show $other geöffnet');
      l.openShow(here);
      await until(() => l.doc!['name'] == here, 'zurück zu $here');
    }

    // Show-Verwaltung: Kopie, neu, vorhandener Name wird abgelehnt, löschen
    {
      final errs = <String>[];
      final sub = l.log.listen((e) {
        if (e.$1 == 'err') errs.add(e.$2);
      });
      const copy = 'livetest-kopie', empty = 'livetest-neu';
      final n = l.cues.length;
      l.copyShow(copy);
      await until(() => l.doc!['name'] == copy, 'Kopie geöffnet');
      expect(l.cues.length, n);
      await until(() => l.shows.contains(copy), 'Kopie in der Liste');
      l.newShow(empty);
      await until(() => l.doc!['name'] == empty, 'neue Show geöffnet');
      expect(l.cues, isEmpty);
      l.copyShow(copy); // gibt es schon
      await until(() => errs.isNotEmpty, 'Ablehnung');
      expect(errs.last, contains('gibt es schon'));
      expect(l.doc!['name'], empty);
      l.deleteShow(empty); // die geöffnete bleibt
      await until(() => errs.length == 2, 'Ablehnung beim Löschen');
      l.openShow(here);
      await until(() => l.doc!['name'] == here, 'zurück zu $here');
      expect(l.cues.length, n);
      l.deleteShow(copy);
      l.deleteShow(empty);
      await until(() => !l.shows.contains(copy) && !l.shows.contains(empty),
          'gelöscht');
      await sub.cancel();
    }

    // Bewegung: Kreisen setzen, das Objekt wandert; fest = steht; Abhörplatz
    {
      final o = l.objs.firstWhere((x) => !x.isMic && !l.driven.contains(x.id));
      final (x0, y0) = (o.x, o.y);
      l.graph.setMotion(objId: o.id, x: x0, y: y0, kind: 'orbit');
      l.commitGraph(now: true);
      await until(() {
        final q = l.obj(o.id)!;
        return (q.x - x0).abs() + (q.y - y0).abs() > 1;
      }, 'Objekt kreist');
      final q = l.obj(o.id)!;
      print(
          '${o.id} kreist: ${q.x.toStringAsFixed(1)} / ${q.y.toStringAsFixed(1)}');
      l.graph.setMotion(objId: o.id, x: x0, y: y0, kind: '');
      l.commitGraph(now: true);
      expect(l.driven.contains(o.id), isFalse);
      await Future<void>.delayed(const Duration(milliseconds: 400));
      final a = (l.obj(o.id)!.x, l.obj(o.id)!.y);
      await Future<void>.delayed(const Duration(milliseconds: 600));
      expect(l.obj(o.id)!.x, a.$1, reason: 'steht nach „fest“');
      expect(l.obj(o.id)!.y, a.$2);
      l.send('${o.path}/pos', [x0, y0]);
      l.send('/monitor/pos', [3.5, 7.0]);
      await until(() => l.monitor == (3.5, 7.0), 'Abhörplatz');
    }

    // Verbindung bricht ab → Wiederverbinden nach Neustart wird im zweiten Lauf geprüft
    l.disconnect();
    l.dispose();
  },
      skip: host == null ? 'STAGE_TEST_HOST nicht gesetzt' : false,
      timeout: const Timeout(Duration(seconds: 60)));

  // Szene und Raumhall wie im Szenen-Inspektor der App. Speichert Szene und Raum – deshalb nur gegen einen
  // Testserver mit eigener Wurzel/Datenordner laufen lassen.
  test('Szene und Raumhall am stageserver', () async {
    SharedPreferences.setMockInitialValues({});
    final l = StageLink();
    await l.connect(host!, Platform.environment['STAGE_TEST_PIN'] ?? '');
    await until(() => l.connected, 'verbunden');
    l.setLocked(false); // im Show-Modus weist der Server Änderungen ab
    await until(
        () => l.rooms.isNotEmpty && l.roomP.isNotEmpty, 'Räume und Hallwerte');
    print(
        'Räume ${l.rooms}, aktuell ${l.roomName} ${l.roomP}, Szenen ${l.scenes}');

    final other = l.rooms.firstWhere((r) => r != l.roomName);
    l.send('/room/preset', [other]);
    await until(() => l.roomName == other, 'Preset $other');
    l.send('/room/set', ['t60', 3.3]);
    await until(() => (l.roomP['t60']! - 3.3).abs() < 1e-6, 'Nachhall 3,3 s');
    l.send('/room/save', ['apptest']);
    await until(() => l.rooms.contains('apptest'), 'Raum gespeichert');

    l.send('/scene/save', ['apptest']);
    await until(() => l.scenes.contains('apptest') && l.scene == 'apptest',
        'Szene gespeichert');
    final first = l.scenes.firstWhere((s) => s != 'apptest');
    l.send('/scene/load', [first, 0.5]);
    await until(() => l.scene == first, 'Szene $first geladen');
    l.send('/scene/load', ['apptest', 0.5]);
    await until(
        () => l.scene == 'apptest' && (l.roomP['t60']! - 3.3).abs() < 1e-6,
        'eigene Szene bringt den Hall zurück');
    print('Szene apptest: ${l.roomName} ${l.roomP}');

    // Hall-Plugin: hinzufügen, ausschalten, Anteil, entfernen
    await until(() => l.plugins.isNotEmpty, 'Plugin-Liste');
    final dragon = l.plugins
        .where((p) => '${p['key']}'.startsWith('Dragonfly Hall'))
        .firstOrNull;
    if (dragon != null) {
      List<Map> room() =>
          [for (final f in (l.fx['room'] as List?) ?? const []) f as Map];
      final before = room().length;
      l.send('/room/fx', ['add', dragon['key']]);
      await until(
          () => room().length == before + 1 && room().last['ready'] == true,
          'Hall-Plugin geladen',
          ms: 15000);
      final fid = '${room().last['fid']}';
      l.send('/room/fx', ['bypass', fid, 1]);
      await until(
          () => room().last['bypass'] == true || room().last['bypass'] == 1,
          'ausgeschaltet');
      l.send('/room/fx', ['mix', fid, 0.25]);
      await until(() => (room().last['mix'] as num) == 0.25, 'Anteil');
      print(
          'Hall-Plugin: ${room().last['name']}, ${(room().last['params'] as List).length} Regler');
      l.send('/room/fx', ['remove', fid]);
      await until(() => room().length == before, 'entfernt');
    }
    l.disconnect();
    l.dispose();
  },
      skip: host == null ? 'STAGE_TEST_HOST nicht gesetzt' : false,
      timeout: const Timeout(Duration(seconds: 60)));

  // Effekte am Objekt wie im Objekt-Inspektor: Plugin anhängen, Kurve auf einen Regler (◆), Plugin folgt der Kurve.
  test('Objekt-Effekte und Kurve am stageserver', () async {
    SharedPreferences.setMockInitialValues({});
    final l = StageLink();
    await l.connect(host!, Platform.environment['STAGE_TEST_PIN'] ?? '');
    await until(
        () => l.connected && l.plugins.isNotEmpty && l.scenes.isNotEmpty,
        'Plugins und Szenen');
    if (l.objs.isEmpty) l.send('/scene/load', ['hafen', 0.1]);
    await until(() => l.objs.any((o) => !o.isMic), 'Objekte');
    final o = l.objs.firstWhere((o) => !o.isMic);
    final key = l.plugins
        .firstWhere((p) => '${p['key']}'.startsWith('Dragonfly Hall'))['key'];
    List<Map> chain() =>
        [for (final f in (l.fx['obj:${o.id}'] as List?) ?? const []) f as Map];
    l.send('/obj/${o.id}/fx', ['add', key]);
    await until(() => chain().isNotEmpty && chain().last['ready'] == true,
        'Plugin am Objekt',
        ms: 15000);
    final fid = '${chain().last['fid']}';
    double param(int i) =>
        ((chain().last['params'] as List)[i] as List)[1] as double;
    print('${o.id}: ${chain().last['name']}, Regler 1 = ${param(1)}');

    // Kurve 0,2 → 0,9 über die Schleife; die App setzt sie wie ◆, dann läuft die Timeline
    l.snapGraph();
    final n = l.graph.addNode('curve', {
      'keys': [
        [0, 0.2, 'linear'],
        [4, 0.9, 'linear']
      ],
      'lo': 0,
      'hi': 1
    });
    l.graph.link('${n['id']}', 'val', 'obj:${o.id}', 'fx.$fid.1');
    l.commitGraph(now: true);
    l.send('/tl/play', [1]);
    final seen = <double>{};
    final end = DateTime.now().add(const Duration(seconds: 6));
    while (DateTime.now().isBefore(end)) {
      seen.add((param(1) * 100).roundToDouble() / 100);
      await Future<void>.delayed(const Duration(milliseconds: 200));
    }
    print('Regler 1 folgt der Kurve: ${seen.toList()..sort()}');
    expect(seen.where((v) => v >= 0.19 && v <= 0.91).length, greaterThan(4));
    // Kurve lösen, Plugin entfernen
    l.graph.unlink('obj:${o.id}', 'fx.$fid.1');
    l.commitGraph(now: true);
    l.send('/obj/${o.id}/fx', ['remove', fid]);
    await until(() => chain().isEmpty, 'Plugin entfernt');
    l.disconnect();
    l.dispose();
  },
      skip: host == null ? 'STAGE_TEST_HOST nicht gesetzt' : false,
      timeout: const Timeout(Duration(seconds: 60)));
}
