// Verbinden mit dem Show-Rechner: Adresse (und PIN, wenn der Server im Netz freigegeben ist).
import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../showcontrol/ui/design_system/primitives/sc_button.dart';
import '../showcontrol/ui/design_system/sc_colors.dart';
import 'stage_link.dart';

class ConnectScreen extends ConsumerStatefulWidget {
  const ConnectScreen({super.key});
  @override
  ConsumerState<ConnectScreen> createState() => _ConnectScreenState();
}

class _ConnectScreenState extends ConsumerState<ConnectScreen> {
  final _host = TextEditingController();
  final _pin = TextEditingController();
  bool _filled = false;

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
            child: ListView(
              padding: const EdgeInsets.all(24),
              shrinkWrap: true,
              children: [
                const Icon(Icons.theater_comedy,
                    size: 64, color: ScColors.active),
                const SizedBox(height: 12),
                const Text('StageSync',
                    textAlign: TextAlign.center,
                    style:
                        TextStyle(fontSize: 28, fontWeight: FontWeight.bold)),
                const SizedBox(height: 4),
                const Text('Mit dem Show-Rechner verbinden',
                    textAlign: TextAlign.center,
                    style: TextStyle(color: ScColors.textSecondary)),
                const SizedBox(height: 28),
                TextField(
                  key: const Key('host'),
                  controller: _host,
                  decoration: const InputDecoration(
                      labelText: 'Adresse',
                      hintText: '192.168.1.20 oder localhost:8080',
                      border: OutlineInputBorder()),
                  keyboardType: TextInputType.url,
                  autocorrect: false,
                  onSubmitted: (_) => _go(),
                ),
                const SizedBox(height: 12),
                TextField(
                  key: const Key('pin'),
                  controller: _pin,
                  decoration: const InputDecoration(
                      labelText: 'PIN (falls gesetzt)',
                      border: OutlineInputBorder()),
                  obscureText: true,
                  onSubmitted: (_) => _go(),
                ),
                const SizedBox(height: 20),
                ScButton(
                    label: 'Verbinden',
                    onPressed: busy ? null : _go,
                    isLoading: busy),
                if (l.error != null && l.status != LinkStatus.connected) ...[
                  const SizedBox(height: 16),
                  Text(l.error!,
                      textAlign: TextAlign.center,
                      style: const TextStyle(color: ScColors.error)),
                ],
              ],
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
