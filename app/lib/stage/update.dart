// Versionen und Updates: Stand vom Server (server/src/update.rs) und die eigene App.
import 'dart:convert';

import 'package:flutter/foundation.dart';

/// Version dieser App; ohne `--dart-define=STAGESYNC_VERSION=…` gebaut ist sie leer
const appVersion = String.fromEnvironment('STAGESYNC_VERSION');

const releasesUrl = 'https://github.com/LimitlessGreen/StageSync/releases';

final _release = RegExp(r'^\d+\.\d+\.\d+$');

/// Sind beides fertige Fassungen, und zwar verschiedene? Zwischenstände vergleichen sich nicht.
bool versionsDiffer(String a, String b) =>
    a != b && _release.hasMatch(a) && _release.hasMatch(b);

bool versionLess(String a, String b) {
  if (!versionsDiffer(a, b)) return false;
  final x = a.split('.').map(int.parse).toList(),
      y = b.split('.').map(int.parse).toList();
  for (var i = 0; i < 3; i++) {
    if (x[i] != y[i]) return x[i] < y[i];
  }
  return false;
}

/// Backup- oder Bildrechner
class Machine {
  final String name, role, version;

  /// '' | busy | failed
  final String state;
  final bool can;
  const Machine(this.name, this.role, this.version, this.state, this.can);
}

mixin UpdateLink on ChangeNotifier {
  void send(String addr, [List<Object?> args]);

  /// version, latest, phase, mb, err, at, auto, can, why, fallback, previous, machines
  Map<String, dynamic> update = const {};

  String get serverVersion => '${update['version'] ?? ''}';
  String? get latest => update['latest'] as String?;

  List<Machine> get machines => [
        for (final m in (update['machines'] as List?) ?? const [])
          Machine('${m['name'] ?? ''}', '${m['role'] ?? ''}',
              '${m['version'] ?? ''}', '${m['state'] ?? ''}', m['upd'] == true)
      ];

  /// Gibt es zu Versionen etwas zu tun? (Punkt am Menü)
  bool get updateHint =>
      latest != null ||
      '${update['fallback'] ?? ''}'.isNotEmpty ||
      versionsDiffer(appVersion, serverVersion) ||
      machines.any((m) => versionsDiffer(m.version, serverVersion));

  /// null = keine Meldung zu Updates
  bool? updateMsg(String addr, List a) {
    if (addr != '/update/state' || a.isEmpty) return null;
    update = jsonDecode('${a[0]}') as Map<String, dynamic>;
    return true;
  }
}
