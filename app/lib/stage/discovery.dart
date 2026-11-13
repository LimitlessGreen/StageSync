// Show-Rechner im Netz finden: der stageserver kündigt sich als mDNS-Dienst `_stagesync._tcp` an.
// Im Browser gibt es kein mDNS – dort bleibt die Liste leer (Adresse von Hand oder über den Verweis).
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'discovery_stub.dart' if (dart.library.io) 'discovery_io.dart' as impl;

class FoundServer {
  final String name, host; // host = Adresse:HTTP-Port
  final bool pin, backup;
  const FoundServer(this.name, this.host,
      {this.pin = false, this.backup = false});
}

typedef Discover = Future<List<FoundServer>> Function();

/// Eine Suchrunde (rund 1,5 s). Über den Provider austauschbar für Tests.
final discoverProvider = Provider<Discover>((ref) => impl.discoverServers);
