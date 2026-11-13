import 'dart:async';
import 'dart:io';

import 'package:multicast_dns/multicast_dns.dart';

import 'discovery.dart';

const _service = '_stagesync._tcp.local';

Future<List<FoundServer>> discoverServers(
    {Duration timeout = const Duration(milliseconds: 1500)}) async {
  // Android kennt SO_REUSEPORT nicht; unter Linux braucht es ihn neben dem Avahi-Dienst
  final client = MDnsClient(
      rawDatagramSocketFactory: (dynamic host, int port,
              {bool reuseAddress = true, bool reusePort = true, int ttl = 1}) =>
          RawDatagramSocket.bind(host, port,
              reuseAddress: true, reusePort: !Platform.isAndroid, ttl: ttl));
  final out = <String, FoundServer>{};
  try {
    await client.start();
    final ptrs = await client
        .lookup<PtrResourceRecord>(ResourceRecordQuery.serverPointer(_service),
            timeout: timeout)
        .toList();
    for (final ptr in ptrs) {
      final inst = ptr.domainName;
      if (out.containsKey(inst)) continue;
      const short = Duration(milliseconds: 600);
      final srv = await client
          .lookup<SrvResourceRecord>(ResourceRecordQuery.service(inst),
              timeout: short)
          .toList();
      if (srv.isEmpty) continue;
      final ips = await client
          .lookup<IPAddressResourceRecord>(
              ResourceRecordQuery.addressIPv4(srv.first.target),
              timeout: short)
          .toList();
      if (ips.isEmpty) continue;
      final txt = await client
          .lookup<TxtResourceRecord>(ResourceRecordQuery.text(inst),
              timeout: short)
          .toList();
      final props = txt.map((t) => t.text).join('\n');
      out[inst] = FoundServer(inst.replaceFirst('.$_service', ''),
          '${ips.first.address.address}:${srv.first.port}',
          pin: props.contains('pin=1'), backup: props.contains('role=backup'));
    }
  } catch (_) {
    // kein Netz, Port gesperrt: dann eben ohne Liste
  } finally {
    client.stop();
  }
  return out.values.toList()..sort((a, b) => a.name.compareTo(b.name));
}
