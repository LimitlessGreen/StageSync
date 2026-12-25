// Medien der Show (Ton, Filme, Bilder): Liste vom Server (`/show/media`), Hochladen, Löschen, Wellenform.
import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:file_selector/file_selector.dart';
import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;

/// Dateiarten, die der Server annimmt (server/src/media.rs)
const mediaTypes = [
  'wav', 'aif', 'aiff', 'flac', 'mp3', 'm4a', 'aac', 'ogg', 'opus', //
  'oga', 'wma', 'caf', 'w64', ...movieTypes, ...stillTypes
];
const movieTypes = [
  'mp4', 'mov', 'mkv', 'webm', 'm4v', 'avi', 'mpg', 'mpeg', 'ts', 'mts', //
  'm2ts', 'mxf', 'ogv', 'wmv', 'gif'
];
const stillTypes = [
  'png', 'jpg', 'jpeg', 'webp', 'bmp', 'tif', 'tiff', 'tga' //
];

/// Wird aus der Datei ein Bild-Cue (Film oder Standbild)?
bool hasPicture(String name) {
  final e = name.split('.').last.toLowerCase();
  return movieTypes.contains(e) || stillTypes.contains(e);
}

/// Bild einer Datei: Größe in Bildpunkten, Bilder je Sekunde, Standbild?
class MediaPic {
  final double w, h, fps;
  final bool still, alpha;
  const MediaPic(this.w, this.h,
      {this.fps = 25, this.still = false, this.alpha = false});
}

/// Eine Mediendatei auf dem Server
class MediaFile {
  final String name, state, err, stamp;
  final double sec;
  final int ch;

  /// Lautheit nach EBU R128; null = nicht gemessen (zu kurz oder still)
  final double? lufs;

  /// null = nur Ton
  final MediaPic? pic;
  const MediaFile(this.name,
      {this.state = 'ok',
      this.err = '',
      this.stamp = '',
      this.sec = 0,
      this.ch = 2,
      this.lufs,
      this.pic});

  factory MediaFile.of(Map m) => MediaFile('${m['name']}',
      state: '${m['state'] ?? 'ok'}',
      err: '${m['err'] ?? ''}',
      stamp: '${m['stamp'] ?? ''}',
      sec: (m['sec'] as num?)?.toDouble() ?? 0,
      ch: (m['ch'] as num?)?.toInt() ?? 1,
      lufs: (m['lufs'] as num?)?.toDouble(),
      pic: switch (m['pic']) {
        Map p => MediaPic(
            (p['w'] as num).toDouble(), (p['h'] as num).toDouble(),
            fps: (p['fps'] as num?)?.toDouble() ?? 25,
            still: p['still'] == true,
            alpha: p['alpha'] == true),
        _ => null
      });

  /// Kennung im Cue
  String get src => 'file:$name';
  bool get still => pic?.still == true;
  bool get sound => ch > 0;
  bool get failed => state == 'err';

  /// noch nicht spielbereit?
  bool get busy => state == 'work' || state == 'load';
}

/// Dateiname ohne Endung, Unterstriche als Leerzeichen
String mediaTitle(String src) => src
    .replaceFirst('file:', '')
    .replaceFirst(RegExp(r'\.[A-Za-z0-9]{2,4}$'), '')
    .replaceAll('_', ' ');

/// Wellenform: je 1/200 s Tiefst- und Höchstwert (−127 … 127)
class Peaks {
  static const perSec = 200;
  final Int8List data;
  const Peaks(this.data);
  int get length => data.length ~/ 2;

  /// Tiefst- und Höchstwert zwischen zwei Stellen (s), −1 … 1
  (double, double) range(double a, double b) {
    final n = length;
    if (n == 0) return (0, 0);
    final i0 = (a * perSec).floor(), i1 = (b * perSec).ceil();
    if (i0 >= n || i1 <= 0) return (0, 0);
    var lo = 127, hi = -127;
    for (var i = i0.clamp(0, n - 1);
        i < i1.clamp(i0.clamp(0, n - 1) + 1, n);
        i++) {
      if (data[2 * i] < lo) lo = data[2 * i];
      if (data[2 * i + 1] > hi) hi = data[2 * i + 1];
    }
    return (lo / 127, hi / 127);
  }
}

mixin MediaLink on ChangeNotifier {
  String get host;
  String get pin;

  Map<String, MediaFile> media = const {};
  MediaFile? mediaOf(String src) =>
      src.startsWith('file:') ? media[src.substring(5)] : null;

  /// laufende Übertragungen: Dateiname → Anteil 0 … 1
  final Map<String, double> uploads = {};

  void setMedia(List list) {
    media = {
      for (final m in list)
        if (m is Map) '${m['name']}': MediaFile.of(m)
    };
  }

  Uri _uri(String path, [Map<String, String> q = const {}]) =>
      Uri.parse('http://$host$path')
          .replace(queryParameters: {...q, if (pin.isNotEmpty) 'pin': pin});

  /// kleines Bild einer Datei, bei Filmen von der Stelle [t] (s)
  Uri thumbUri(MediaFile f, [double? t]) => _uri('/media/thumb',
      {'name': f.name, 'v': f.stamp, if (t != null) 't': t.toStringAsFixed(1)});

  /// Kontrollbild eines Ausgangs; [n] zählt weiter, damit jedes Mal ein neues kommt
  Uri previewUri(String id, int n) =>
      _uri('/video/preview', {'id': id, 'n': '$n'});

  static String _why(int code, List<int> body) {
    try {
      return '${(jsonDecode(utf8.decode(body)) as Map)['error']}';
    } catch (_) {
      return 'Fehler $code';
    }
  }

  /// Eine Datei übertragen. Rückgabe: Kennung `file:…`; wirft einen Satz für den Bildschirm. Gibt es den Namen schon
  /// mit anderem Inhalt, wählt der Server einen neuen. [replace]: diese vorhandene Datei ersetzen
  Future<String> uploadMedia(XFile f, {String? replace}) async {
    final ext = f.name.split('.').last.toLowerCase();
    if (!mediaTypes.contains(ext)) {
      throw '„${f.name}“ ist keine Datei, die StageSync lesen kann.';
    }
    uploads[f.name] = 0;
    notifyListeners();
    final client = http.Client();
    try {
      final len = await f.length();
      final r = http.StreamedRequest(
          'POST',
          _uri('/media',
              {'name': replace ?? f.name, if (replace != null) 'replace': '1'}))
        ..contentLength = len;
      var sent = 0, shown = DateTime.now();
      // in Stücken lesen: eine Stunde WAV soll nicht im Speicher des Handys liegen
      final feed = r.sink
          .addStream(f.openRead().map((b) {
            sent += b.length;
            final now = DateTime.now();
            if (now.difference(shown).inMilliseconds > 200) {
              shown = now;
              uploads[f.name] = len == 0 ? 1 : sent / len;
              notifyListeners();
            }
            return b;
          }))
          .whenComplete(r.sink.close);
      final res = await client.send(r).timeout(const Duration(minutes: 30));
      await feed;
      final body = await res.stream.toBytes();
      if (res.statusCode != 200) throw _why(res.statusCode, body);
      return '${(jsonDecode(utf8.decode(body)) as Map)['src']}';
    } on String {
      rethrow;
    } catch (_) {
      throw '„${f.name}“ kam nicht an: Verbindung zum Server verloren.';
    } finally {
      client.close();
      uploads.remove(f.name);
      notifyListeners();
    }
  }

  /// Mehrere Dateien nacheinander; Rückgabe: was ankam und der erste Fehler
  Future<(List<String>, String?)> uploadAll(List<XFile> files) async {
    final ok = <String>[];
    String? bad;
    for (final f in files) {
      try {
        ok.add(await uploadMedia(f));
      } catch (e) {
        bad ??= '$e';
      }
    }
    return (ok, bad);
  }

  /// Datei auf dem Server in den Papierkorb legen; Rückgabe: Fehler oder null
  Future<String?> deleteMedia(String name) async {
    try {
      final r = await http
          .post(_uri('/mediadel', {'name': name}))
          .timeout(const Duration(seconds: 10));
      return r.statusCode == 200 ? null : _why(r.statusCode, r.bodyBytes);
    } catch (_) {
      return 'Verbindung zum Server verloren.';
    }
  }

  final _peaks = <String, Peaks>{};
  final _asked = <String, Future<Peaks?>>{};

  /// Wellenform einer Datei; die letzten bleiben gemerkt
  Peaks? peaksNow(MediaFile f) => _peaks['${f.name} ${f.stamp}'];

  Future<Peaks?> loadPeaks(MediaFile f) {
    final key = '${f.name} ${f.stamp}';
    final have = _peaks[key];
    if (have != null) return SynchronousFuture(have);
    return _asked[key] ??= fetchPeaks(f).then((p) {
      _asked.remove(key);
      if (p != null) {
        _peaks[key] = p;
        while (_peaks.length > 12) {
          _peaks.remove(_peaks.keys.first);
        }
      }
      return p;
    });
  }

  Future<Peaks?> fetchPeaks(MediaFile f) async {
    try {
      final r = await http
          .get(_uri('/media/peaks', {'name': f.name}))
          .timeout(const Duration(seconds: 15));
      return r.statusCode == 200
          ? Peaks(Int8List.sublistView(r.bodyBytes))
          : null;
    } catch (_) {
      return null;
    }
  }
}

/// Dateien vom Gerät wählen; null, wenn abgebrochen
Future<List<XFile>?> pickMedia() async {
  final f = await openFiles(acceptedTypeGroups: const [
    XTypeGroup(label: 'Ton, Filme, Bilder', extensions: mediaTypes, mimeTypes: [
      'audio/*',
      'video/*',
      'image/*'
    ], uniformTypeIdentifiers: [
      'public.audio',
      'public.movie',
      'public.image'
    ])
  ]);
  return f.isEmpty ? null : f;
}
