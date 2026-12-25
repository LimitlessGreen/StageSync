// Soundcheck der Darsteller: Einrichtung und Ergebnisse vom Server (server/src/soundcheck.rs).
import 'dart:convert';

import 'package:flutter/foundation.dart';

mixin CheckLink on ChangeNotifier {
  void send(String addr, [List<Object?> args]);

  /// open, key, text, target, desk {kind, host, strip}, people [{id, name, mic, ch, desk, sings, result}], wing {up, info}
  Map<String, dynamic> check = const {};

  /// {run: {id, step, say, hint} | null, lv: [dB je Eingang]} – ändert sich ständig, darum ein eigener Horcher
  final checkLive = ValueNotifier<Map<String, dynamic>>(const {});

  List<Map<String, dynamic>> get checkPeople =>
      ((check['people'] as List?) ?? const []).cast<Map<String, dynamic>>();

  /// Einrichtung ändern: Kopie bearbeiten, sofort zeigen, an den Server schicken
  void setCheck(void Function(Map<String, dynamic> c) edit) {
    final c = jsonDecode(jsonEncode(check)) as Map<String, dynamic>;
    c['people'] ??= <Object>[];
    c['desk'] ??= <String, dynamic>{};
    edit(c);
    check = c;
    notifyListeners();
    send('/soundcheck/set', [jsonEncode(c)]);
  }

  /// null = keine Meldung zum Soundcheck
  bool? checkMsg(String addr, List a) {
    if (!addr.startsWith('/soundcheck/') || a.isEmpty) return null;
    final v = jsonDecode('${a[0]}') as Map<String, dynamic>;
    if (addr == '/soundcheck/conf') {
      check = v;
      return true;
    }
    if (addr == '/soundcheck/live') checkLive.value = v;
    return false;
  }
}

String stripJson(Map<String, dynamic> s) => jsonEncode(s);

/// Was der Soundcheck eingestellt hat, in einer Zeile je Baustein: Schalter im Kanalzug, Name, Werte
List<(String, String, String)> stripParts(Map<String, dynamic> s) {
  String n(Object? v, [int d = 1]) =>
      ((v as num?) ?? 0).toStringAsFixed(d).replaceFirst('.', ',');
  String db(Object? v) =>
      '${((v as num?) ?? 0) > 0 ? '+' : ''}${n(v).replaceFirst('-', '−')} dB';
  String hz(Object? v) {
    final f = ((v as num?) ?? 0).toDouble();
    return f >= 1000 ? '${n(f / 1000)} kHz' : '${f.round()} Hz';
  }

  final bands = [
    s['ls'],
    ...(s['pk'] as List? ?? const []),
    s['hs'],
  ].whereType<List>().where((b) => (b[1] as num).abs() >= 0.5);
  final ds = s['ds'] as List? ?? const [0, 0, 0];
  final gate = s['gate'] as List? ?? const [0, 0];
  final comp = s['comp'] as List? ?? const [0, 1];
  return [
    (
      'eqOn',
      'Klang',
      bands.isEmpty
          ? 'nichts zu ändern'
          : bands.map((b) => '${hz(b[0])} ${db(b[1])}').join(' · '),
    ),
    ('dsOn', 'S-Laute', 'ab ${hz(ds[0])} höchstens ${n(ds[2])} dB leiser'),
    ('gateOn', 'Pausen', 'unter ${db(gate[0])} bis ${n(gate[1])} dB leiser'),
    (
      'compOn',
      'Laut und leise angleichen',
      'ab ${db(comp[0])}, ${n(comp[1])} : 1',
    ),
  ];
}
