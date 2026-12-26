// Verbinden mit dem Show-Rechner: im Netz gefundene Server, QR-Code vom Bedienplatz oder Adresse von Hand
// (dazu die PIN, wenn der Server im Netz freigegeben ist).
import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../showcontrol/ui/design_system/sc_colors.dart';
import 'discovery.dart';
import 'qr_scan_screen.dart';
import 'stage_link.dart';

class ConnectScreen extends ConsumerStatefulWidget {
  const ConnectScreen({super.key});
  @override
  ConsumerState<ConnectScreen> createState() => _ConnectScreenState();
}

class _ConnectScreenState extends ConsumerState<ConnectScreen> {
  final _host = TextEditingController();
  final _pin = TextEditingController();
  final _pinFocus = FocusNode();
  bool _filled = false;
  List<FoundServer> _found = const [];
  Timer? _scan;

  /// Kamera-Scanner gibt es nur auf dem Handy
  bool get _canScan =>
      !kIsWeb &&
      (defaultTargetPlatform == TargetPlatform.android ||
          defaultTargetPlatform == TargetPlatform.iOS);

  @override
  void initState() {
    super.initState();
    _search();
    _scan = Timer.periodic(const Duration(seconds: 4), (_) => _search());
  }

  @override
  void dispose() {
    _scan?.cancel();
    _host.dispose();
    _pin.dispose();
    _pinFocus.dispose();
    super.dispose();
  }

  Future<void> _search() async {
    final f = await ref.read(discoverProvider)();
    if (mounted) setState(() => _found = f);
  }

  void _pick(FoundServer s) {
    _host.text = s.host;
    // gleiche Adresse wie zuletzt: die gemerkte PIN gilt weiter
    if (s.pin && _pin.text.isEmpty) {
      _pinFocus.requestFocus();
    } else {
      _go();
    }
  }

  Future<void> _scanQr() async {
    final link = await Navigator.of(context).push<(String, String)>(
        MaterialPageRoute(builder: (_) => const QrScanScreen()));
    if (link == null || !mounted) return;
    _host.text = link.$1;
    _pin.text = link.$2;
    _go();
  }

  static final _big = ButtonStyle(
      minimumSize: WidgetStateProperty.all(const Size.fromHeight(48)));
  static const _pad = EdgeInsets.symmetric(horizontal: 14, vertical: 15);

  @override
  Widget build(BuildContext context) {
    final l = ref.watch(stageLinkProvider);
    if (!_filled && l.host.isNotEmpty) {
      _filled = true;
      _host.text = l.host;
      _pin.text = l.pin;
    }
    final busy = l.status == LinkStatus.connecting;
    return Scaffold(
      body: SafeArea(
        child: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 420),
            child: SingleChildScrollView(
              padding: const EdgeInsets.all(24),
              child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    const Icon(Icons.theater_comedy,
                        size: 56, color: ScColors.textPrimary),
                    const SizedBox(height: 12),
                    const Text('StageSync',
                        textAlign: TextAlign.center,
                        style: TextStyle(
                            fontSize: 28, fontWeight: FontWeight.bold)),
                    const SizedBox(height: 4),
                    const Text('Mit dem Show-Rechner verbinden',
                        textAlign: TextAlign.center,
                        style: TextStyle(color: ScColors.textSecondary)),
                    const SizedBox(height: 28),
                    if (_found.isNotEmpty) ...[
                      const Text('Im Netz gefunden',
                          style: TextStyle(
                              fontSize: 13, fontWeight: FontWeight.w600)),
                      const SizedBox(height: 6),
                      for (final s in _found)
                        Card(
                          margin: const EdgeInsets.only(bottom: 6),
                          child: ListTile(
                            key: Key('found:${s.host}'),
                            leading: Icon(s.backup ? Icons.backup : Icons.dns,
                                color: ScColors.textSecondary),
                            title:
                                Text(s.backup ? '${s.name} (Backup)' : s.name),
                            subtitle: Text(s.host),
                            trailing: s.pin
                                ? const Icon(Icons.lock_outline,
                                    size: 18, color: ScColors.textSecondary)
                                : null,
                            onTap: busy ? null : () => _pick(s),
                          ),
                        ),
                      const SizedBox(height: 14),
                    ],
                    if (_canScan) ...[
                      OutlinedButton(
                          key: const Key('scan'),
                          style: _big,
                          onPressed: busy ? null : _scanQr,
                          child: const Text('QR-Code scannen')),
                      const SizedBox(height: 14),
                    ],
                    TextField(
                      key: const Key('host'),
                      controller: _host,
                      decoration: const InputDecoration(
                          labelText: 'Adresse',
                          hintText: '192.168.1.20 oder localhost:8080',
                          contentPadding: _pad),
                      keyboardType: TextInputType.url,
                      autocorrect: false,
                      onSubmitted: (_) => _go(),
                    ),
                    const SizedBox(height: 12),
                    TextField(
                      key: const Key('pin'),
                      controller: _pin,
                      focusNode: _pinFocus,
                      decoration: const InputDecoration(
                          labelText: 'PIN (falls gesetzt)',
                          contentPadding: _pad),
                      obscureText: true,
                      onSubmitted: (_) => _go(),
                    ),
                    const SizedBox(height: 20),
                    FilledButton(
                        style: _big,
                        onPressed: busy ? null : _go,
                        child: busy
                            ? const SizedBox.square(
                                dimension: 20,
                                child:
                                    CircularProgressIndicator(strokeWidth: 2))
                            : const Text('Verbinden')),
                    if (l.error != null &&
                        l.status != LinkStatus.connected) ...[
                      const SizedBox(height: 16),
                      Text(l.error!,
                          textAlign: TextAlign.center,
                          style: const TextStyle(color: ScColors.error)),
                    ],
                  ]),
            ),
          ),
        ),
      ),
    );
  }

  void _go() {
    if (_host.text.trim().isEmpty) return;
    ref.read(stageLinkProvider).connect(_host.text, _pin.text);
  }
}
