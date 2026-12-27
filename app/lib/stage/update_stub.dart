// Browser: kein eigenes Programm, das sich aktualisieren ließe
const bool canInstall = false;
String installedVersion() => '';
bool isThisMachine(String name) => false;
Future<String?> installApp(String host) async => 'Geht hier nicht';
Future<void> restartApp() async {}
