// StageSync am Rust-Server (stageserver). Der alte Einstieg mit Go-Server liegt in main_legacy.dart,
// bis dessen Teile entfernt sind.
import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'showcontrol/ui/design_system/sc_theme.dart';
import 'stage/connect_screen.dart';
import 'stage/stage_link.dart';
import 'stage/stage_shell.dart';

void main() => runApp(const ProviderScope(child: StageApp()));

class StageApp extends StatelessWidget {
  const StageApp({super.key});
  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'StageSync',
      debugShowCheckedModeBanner: false,
      theme: ScTheme.build(context),
      home: const _Root(),
    );
  }
}

/// Verbindungsseite, bis der Server die Show geschickt hat; danach die Rollen-Ansichten
/// (bei Verbindungsverlust bleiben sie stehen und zeigen den Hinweis).
class _Root extends ConsumerWidget {
  const _Root();
  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l = ref.watch(stageLinkProvider);
    final inShow = l.status != LinkStatus.idle && l.doc != null;
    return inShow ? const StageShell() : const ConnectScreen();
  }
}
