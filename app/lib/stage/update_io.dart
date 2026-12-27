// Bedienplatz aus dem Paket (Linux, Windows): aktualisiert sich über `stagectl` im Ordner der Installation.
import 'dart:io';

/// Ordner der Installation; die App liegt darin unter `versionen/0.2.0/app/`
final Directory? _home = () {
  if (!Platform.isLinux && !Platform.isWindows) return null;
  final versions =
      File(Platform.resolvedExecutable).parent.parent.parent.absolute;
  final home = versions.parent;
  return File('${home.path}/aktuell').existsSync() ? home : null;
}();

String get _ctl =>
    '${_home!.path}${Platform.pathSeparator}stagectl${Platform.isWindows ? '.exe' : ''}';

final bool canInstall = _home != null;

/// Version, die beim nächsten Start läuft
String installedVersion() {
  try {
    return File('${_home!.path}/aktuell').readAsStringSync().trim();
  } catch (_) {
    return '';
  }
}

/// Ist der Server mit diesem Namen dieser Rechner?
bool isThisMachine(String name) {
  final me = Platform.localHostname
      .split('.')
      .first
      .replaceAll(RegExp('[^A-Za-z0-9-]'), '');
  return name.isNotEmpty && name.toLowerCase() == me.toLowerCase();
}

/// Paket beim Server holen, sonst aus dem Internet. Rückgabe: Fehler oder null.
Future<String?> installApp(String host) async {
  final before = installedVersion();
  var why = 'Es gibt keine neuere Version';
  for (final from in ['http://$host', 'web']) {
    try {
      final r = await Process.run(
          _ctl, ['install', '--rolle', 'app', '--von', from],
          stdoutEncoding: systemEncoding, stderrEncoding: systemEncoding);
      if (r.exitCode != 0) {
        why = '${r.stderr}'.trim().replaceFirst('stagectl: ', '');
      } else if (installedVersion() != before) {
        return null;
      }
    } catch (e) {
      why = '$e';
    }
  }
  return why;
}

Future<void> restartApp() async {
  await Process.start(_ctl, ['app'], mode: ProcessStartMode.detached);
  exit(0);
}
