// ignore_for_file: avoid_print
// Prüfung gegen einen laufenden stageserver. Läuft nur mit STAGE_TEST_HOST (z. B. localhost:18080),
// sonst übersprungen. Startet ein GO, fährt Master und einen Objekt-Fader und prüft, was zurückkommt.
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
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

    // Verbindung bricht ab → Wiederverbinden nach Neustart wird im zweiten Lauf geprüft
    l.disconnect();
    l.dispose();
  },
      skip: host == null ? 'STAGE_TEST_HOST nicht gesetzt' : false,
      timeout: const Timeout(Duration(seconds: 60)));
}
