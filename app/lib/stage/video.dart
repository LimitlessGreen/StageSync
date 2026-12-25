// Bild: Leinwände, Ausgänge und Bildrechner vom Server, Lage eines Bildes auf der Leinwand, Quellen eines Bild-Cues.
import 'dart:convert';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';

import 'cue_text.dart';
import 'media.dart';

/// Leinwand: worauf Bild-Cues zählen (Größe in Bildpunkten)
class PicStage {
  final String id, name;
  final double w, h;
  const PicStage(this.id, this.name, this.w, this.h);
}

/// Aufbau der Bildausgabe und angemeldete Bildrechner
mixin VideoLink on ChangeNotifier {
  void send(String addr, [List<Object?> args]);

  /// wie `<data>/video.json` auf dem Server: local, delay, hw, stages, outputs
  Map<String, dynamic> rig = const {};
  List<Map<String, dynamic>> players = const [];

  /// Schriften, die mindestens ein Bildrechner hat
  List<String> fonts = const [];

  List<PicStage> get stages {
    final v = [
      for (final s in (rig['stages'] as List?) ?? const [])
        PicStage('${s['id']}', '${s['name'] ?? ''}', num0(s['w'], 1920),
            num0(s['h'], 1080))
    ];
    return v.isEmpty ? const [PicStage('main', 'Leinwand', 1920, 1080)] : v;
  }

  /// Leinwand eines Cues; unbekannte laufen auf der ersten
  PicStage stageOf(Map<String, dynamic> c) =>
      stages.firstWhere((s) => s.id == c['stage'], orElse: () => stages.first);

  List<Map<String, dynamic>> get outputs =>
      ((rig['outputs'] as List?) ?? const []).cast<Map<String, dynamic>>();

  void setRig(Map<String, dynamic> r) => send('/video/set', [jsonEncode(r)]);

  /// Bild eines laufenden Cues sofort verstellen, ohne die Show zu ändern
  void picLive(String id, Map<String, double> v) => send('/show/pic', [
        id,
        for (final e in v.entries) ...[e.key, e.value]
      ]);

  /// null = keine Meldung zum Bild
  bool? videoMsg(String addr, List a) {
    if (!addr.startsWith('/video/') || a.isEmpty) return null;
    switch (addr) {
      case '/video/rig':
        rig = jsonDecode('${a[0]}') as Map<String, dynamic>;
        return true;
      case '/video/players':
        players = (jsonDecode('${a[0]}') as List).cast<Map<String, dynamic>>();
        return true;
      case '/video/fonts':
        fonts = (jsonDecode('${a[0]}') as List).cast<String>();
        return true;
    }
    return false;
  }
}

/// Was sich an einem Bild einstellen und blenden lässt (wie `PIC` im Kern): Name, Vorgabe, Faktor zur Anzeige, Einheit
const picKeys = <String, (String, double, double, String)>{
  'x': ('quer', 0, 100, '%'),
  'y': ('hoch', 0, 100, '%'),
  'scale': ('Größe', 1, 100, '%'),
  'rot': ('Drehung', 0, 1, '°'),
  'opacity': ('Deckkraft', 1, 100, '%'),
  'bright': ('Helligkeit', 1, 100, '%'),
  'contrast': ('Kontrast', 1, 100, '%'),
  'sat': ('Sättigung', 1, 100, '%'),
  'hue': ('Farbton', 0, 1, '°'),
};

double picOf(Map<String, dynamic> c, String k) =>
    num0((c['pic'] as Map?)?[k], picKeys[k]!.$2);

/// Werte eintragen; was der Vorgabe entspricht, fällt weg
Map<String, Object?> picWith(Map? old, Map<String, double> v) => {
      for (final e in {...?old, ...v}.entries)
        if (num0(e.value, picKeys['${e.key}']!.$2) != picKeys['${e.key}']!.$2)
          '${e.key}': e.value
    };

/// Art der Quelle eines Bild-Cues
String picKind(Object? src) {
  final s = '${src ?? ''}';
  for (final k in const ['cam', 'url', 'color']) {
    if (s.startsWith('$k:')) return k;
  }
  return s == 'text' ? 'text' : 'file';
}

const picKinds = [
  ('file', 'Film oder Standbild'),
  ('text', 'Text'),
  ('cam', 'Kamera'),
  ('url', 'Netzstrom'),
  ('color', 'Farbfläche'),
];

const picFits = [
  ('', 'ganz zu sehen'),
  ('cover', 'füllt die Leinwand'),
  ('stretch', 'verzerrt auf die Leinwand'),
  ('orig', 'Bildpunkt für Bildpunkt'),
];

/// Ist die Quelle ein Film, also mit Zeitverlauf?
bool isMovie(MediaFile? m) => m?.pic != null && !m!.pic!.still;

/// Beschnitt links, oben, rechts, unten
List<double> cropOf(Map<String, dynamic> c) {
  final v = (c['crop'] as List?) ?? const [];
  return [for (var i = 0; i < 4; i++) i < v.length ? num0(v[i]) : 0];
}

/// Größe auf der Leinwand in Bildpunkten, ohne `scale` und Drehung. Dieselbe Regel wie `Look::uniform` in stagevideo.
(double, double) picSize(
    double w, double h, String fit, List<double> crop, PicStage s) {
  final cw = math.max(1.0, w * (1 - crop[0] - crop[2]));
  final ch = math.max(1.0, h * (1 - crop[1] - crop[3]));
  return switch (fit) {
    'stretch' => (s.w, s.h),
    'orig' => (cw, ch),
    'cover' => (
        cw * math.max(s.w / cw, s.h / ch),
        ch * math.max(s.w / cw, s.h / ch)
      ),
    _ => (cw * math.min(s.w / cw, s.h / ch), ch * math.min(s.w / cw, s.h / ch)),
  };
}

/// Name der Quelle für Listen: „Sturm.mp4“, „Text: Pause“, „Kamera HD Webcam“
String picName(VideoLink l, Map<String, dynamic> c) {
  final src = '${c['src'] ?? ''}';
  final rest = src.contains(':') ? src.substring(src.indexOf(':') + 1) : '';
  switch (picKind(src)) {
    case 'text':
      final t = '${c['text'] ?? ''}'.trim().replaceAll(RegExp(r'\s+'), ' ');
      return t.isEmpty ? 'Text' : '„$t“';
    case 'cam':
      final id = rest.split('?').first;
      for (final p in l.players) {
        for (final x in (p['cams'] as List?) ?? const []) {
          if (x['id'] == id) return 'Kamera ${x['name']}';
        }
      }
      return id.isEmpty ? 'keine Kamera gewählt' : 'Kamera $id';
    case 'url':
      return rest.isEmpty ? 'keine Adresse' : rest;
    case 'color':
      return 'Farbe $rest';
  }
  return rest.isEmpty ? 'kein Bild gewählt' : rest;
}

/// 1920 × 1080
String picSizeText(MediaPic p) => '${p.w.toInt()} × ${p.h.toInt()}';
