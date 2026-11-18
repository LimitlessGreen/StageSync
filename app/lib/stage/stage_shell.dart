// Rollen-Ansichten am Rust-Server: GO-Fernbedienung · Inspizienz (nur lesen) · Mischer · Cues bearbeiten · Bühne · Graph.
// Gegenstück zu ui/remote.html; die Timeline bearbeitet man vorerst am Browser-Pult.
import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../showcontrol/ui/design_system/primitives/sc_button.dart';
import '../showcontrol/ui/design_system/sc_colors.dart';
import '../showcontrol/ui/design_system/sc_typography.dart';
import 'cue_editor.dart';
import 'cue_text.dart';
import 'fields.dart';
import 'graph_editor.dart';
import 'motion.dart';
import 'stage_link.dart';
import 'stage_map.dart';
import 'stage_menu.dart';

enum Pane { go, sm, mix, cues, stage, graph }

const _paneNames = {
  Pane.go: 'GO',
  Pane.sm: 'Inspizienz',
  Pane.mix: 'Mischer',
  Pane.cues: 'Cues',
  Pane.stage: 'Bühne',
  Pane.graph: 'Graph'
};

class StageShell extends ConsumerStatefulWidget {
  const StageShell({super.key});
  @override
  ConsumerState<StageShell> createState() => _StageShellState();
}

class _StageShellState extends ConsumerState<StageShell> {
  Pane pane = Pane.go;
  Timer? _tick;
  StreamSubscription? _logSub;
  DateTime _escAt = DateTime(0);

  @override
  void initState() {
    super.initState();
    // Zeiten laufender Cues und Uhr 5-mal je Sekunde neu zeichnen
    _tick = Timer.periodic(
        const Duration(milliseconds: 200), (_) => setState(() {}));
    SharedPreferences.getInstance().then((p) {
      final i = p.getInt('stage_pane');
      if (i != null && i < Pane.values.length && mounted) {
        setState(() => pane = Pane.values[i]);
      }
    });
    _logSub = ref.read(stageLinkProvider).log.listen((e) {
      if (e.$1 == 'info' || !mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(
        content: Text(e.$2),
        backgroundColor: e.$1 == 'err' ? ScColors.error : ScColors.surface2,
      ));
    });
    FocusManager.instance.addEarlyKeyEventHandler(_onKey);
  }

  /// Tastenkürzel am Bedienplatz wie im Browser-Pult: Leertaste GO · Esc Stopp, zweimal kurz
  /// hintereinander = Alles aus · ↑↓ Zeiger (in GO und Cues) · 1–6 Ansicht.
  /// Die Tasten zum Bearbeiten (Entf, Enter, Strg+Z/D) behandelt die Cue-Ansicht selbst.
  /// Abgefangen vor dem Fokusbaum: sonst drückte die Leertaste zusätzlich den Knopf mit Fokus.
  KeyEventResult _onKey(KeyEvent e) {
    if (e is KeyUpEvent || !mounted || !keysFree(context)) {
      return KeyEventResult.ignored;
    }
    final hw = HardwareKeyboard.instance;
    if (hw.isControlPressed || hw.isMetaPressed || hw.isAltPressed) {
      return KeyEventResult.ignored;
    }
    final l = ref.read(stageLinkProvider);
    final k = e.logicalKey;
    final first =
        e is KeyDownEvent; // gehaltene Taste löst GO und Stopp nicht erneut aus
    final list = pane == Pane.go || pane == Pane.cues;
    if (k == LogicalKeyboardKey.space && list) {
      if (first && !l.standby && l.cue(l.playhead) != null) l.send('/show/go');
      return KeyEventResult
          .handled; // auch geschluckt, damit die Leertaste keinen Knopf mit Fokus drückt
    }
    if (k == LogicalKeyboardKey.escape && list) {
      if (!first) return KeyEventResult.handled;
      final now = DateTime.now();
      final twice = now.difference(_escAt) < const Duration(milliseconds: 600);
      l.send(twice ? '/show/panic' : '/show/stop');
      _escAt = twice ? DateTime(0) : now;
      return KeyEventResult.handled;
    }
    if (k == LogicalKeyboardKey.arrowDown && list) {
      l.send('/show/next');
      return KeyEventResult.handled;
    }
    if (k == LogicalKeyboardKey.arrowUp && list) {
      l.send('/show/prev');
      return KeyEventResult.handled;
    }
    final i = const [
      LogicalKeyboardKey.digit1,
      LogicalKeyboardKey.digit2,
      LogicalKeyboardKey.digit3,
      LogicalKeyboardKey.digit4,
      LogicalKeyboardKey.digit5,
      LogicalKeyboardKey.digit6
    ].indexOf(k);
    if (i >= 0 && first) {
      _setPane(Pane.values[i]);
      return KeyEventResult.handled;
    }
    return KeyEventResult.ignored;
  }

  @override
  void dispose() {
    FocusManager.instance.removeEarlyKeyEventHandler(_onKey);
    _tick?.cancel();
    _logSub?.cancel();
    super.dispose();
  }

  void _setPane(Pane p) {
    setState(() => pane = p);
    SharedPreferences.getInstance()
        .then((s) => s.setInt('stage_pane', p.index));
  }

  @override
  Widget build(BuildContext context) {
    final l = ref.watch(stageLinkProvider);
    final now = TimeOfDay.now();
    return Scaffold(
      appBar: AppBar(
        backgroundColor: ScColors.surface,
        titleSpacing: 12,
        title: Row(children: [
          Container(
            width: 10,
            height: 10,
            decoration: BoxDecoration(
                shape: BoxShape.circle,
                color: l.connected ? ScColors.active : ScColors.error),
          ),
          const SizedBox(width: 10),
          Expanded(
              child: Text(l.doc?['name']?.toString() ?? 'Show',
                  overflow: TextOverflow.ellipsis)),
          Text(
              '${now.hour.toString().padLeft(2, '0')}:${now.minute.toString().padLeft(2, '0')}',
              style: const TextStyle(
                  color: ScColors.textSecondary,
                  fontFeatures: [FontFeature.tabularFigures()])),
        ]),
        actions: [
          StageMenu(l),
        ],
      ),
      body: Column(children: [
        _RoleBanner(l),
        Expanded(
          child: switch (pane) {
            Pane.go => _GoPane(l),
            Pane.sm => _SmPane(l),
            Pane.mix => _MixPane(l),
            Pane.cues => CuePane(l),
            Pane.stage => StagePane(l),
            Pane.graph => GraphPane(l),
          },
        ),
      ]),
      bottomNavigationBar: NavigationBar(
        selectedIndex: pane.index,
        onDestinationSelected: (i) => _setPane(Pane.values[i]),
        destinations: [
          for (final p in Pane.values)
            NavigationDestination(
              icon: Icon(switch (p) {
                Pane.go => Icons.play_arrow,
                Pane.sm => Icons.list_alt,
                Pane.mix => Icons.tune,
                Pane.cues => Icons.edit_note,
                Pane.stage => Icons.map_outlined,
                Pane.graph => Icons.account_tree_outlined
              }),
              label: _paneNames[p]!,
            ),
        ],
      ),
    );
  }
}

// ------------------------------------------------------------------ Haupt/Backup
class _RoleBanner extends StatelessWidget {
  final StageLink l;
  const _RoleBanner(this.l);
  @override
  Widget build(BuildContext context) {
    if (l.connected && l.role != 'backup') return const SizedBox.shrink();
    final (bg, fg, text) = !l.connected
        ? (
            const Color(0xFF4A3A14),
            const Color(0xFFFFD27A),
            'Verbindung verloren – suche den Rechner …'
          )
        : l.standby
            ? (
                const Color(0xFF243044),
                const Color(0xFFCFE0FF),
                'BACKUP im Mitlauf – tippen für den Hauptrechner'
              )
            : (
                ScColors.error,
                Colors.white,
                'BACKUP AKTIV – dieser Rechner fährt die Show'
              );
    return Material(
      color: bg,
      child: InkWell(
        onTap: l.connected && l.standby ? l.hopToPeer : null,
        child: Padding(
          padding: const EdgeInsets.symmetric(vertical: 6, horizontal: 12),
          child: Center(
              child: Text(text,
                  style: TextStyle(color: fg, fontWeight: FontWeight.w600))),
        ),
      ),
    );
  }
}

// ------------------------------------------------------------------ GO
class _GoPane extends StatelessWidget {
  final StageLink l;
  const _GoPane(this.l);

  @override
  Widget build(BuildContext context) {
    final n = l.cue(l.playhead);
    final list = l.cues;
    final i = n == null ? -1 : list.indexOf(n);
    Map<String, dynamic>? after;
    if (i >= 0) {
      for (final c in list.skip(i + 1)) {
        if ((c['group'] ?? '') == '') {
          after = c;
          break;
        }
      }
    }
    final notes = n == null ? '' : (n['notes']?.toString() ?? '');
    final running = l.active.where((a) => l.cue(a.id) != null).toList();
    final canGo = n != null && !l.standby && l.connected;

    final info =
        Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      Padding(
        padding: const EdgeInsets.fromLTRB(16, 14, 16, 10),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          const Text('ALS NÄCHSTES',
              style: TextStyle(
                  color: ScColors.textSecondary,
                  fontSize: 11,
                  letterSpacing: 1)),
          const SizedBox(height: 2),
          Text(n == null ? 'Ende der Liste' : '${n['number']}  ${cueName(n)}',
              key: const Key('nextName'),
              style:
                  const TextStyle(fontSize: 26, fontWeight: FontWeight.w600)),
          if (n != null) ...[
            const SizedBox(height: 4),
            Text(notes.isNotEmpty ? notes : cueInfo(l, n),
                style: const TextStyle(color: ScColors.textSecondary)),
          ],
          if (after != null) ...[
            const SizedBox(height: 10),
            Text('danach: ${after['number']}  ${cueName(after)}',
                style: const TextStyle(color: ScColors.textDim)),
          ],
        ]),
      ),
      Expanded(
        child: ListView(
          padding: const EdgeInsets.symmetric(horizontal: 12),
          children: [for (final a in running) _RunRow(l, a)],
        ),
      ),
    ]);

    final controls = Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(12, 10, 12, 0),
            child: Row(children: [
              IconButton.outlined(
                  key: const Key('prev'),
                  tooltip: 'Zeiger zurück',
                  icon: const Icon(Icons.keyboard_arrow_up),
                  onPressed: () => l.send('/show/prev')),
              const SizedBox(width: 4),
              IconButton.outlined(
                  key: const Key('next'),
                  tooltip: 'Zeiger vor',
                  icon: const Icon(Icons.keyboard_arrow_down),
                  onPressed: () => l.send('/show/next')),
              const SizedBox(width: 8),
              Expanded(
                  flex: 4,
                  child: ScButton(
                      label: 'Stopp',
                      variant: ScButtonVariant.secondary,
                      onPressed: () => l.send('/show/stop'))),
              const SizedBox(width: 8),
              Expanded(
                  flex: 4,
                  child: ScButton(
                      label: 'Alles aus',
                      variant: ScButtonVariant.danger,
                      onPressed: () => _panic(context))),
            ]),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(12, 10, 12, 14),
            child: ScButton(
              key: const Key('go'),
              label: 'GO',
              size: ScButtonSize.large,
              onPressed: canGo
                  ? () {
                      l.send('/show/go');
                      HapticFeedback.mediumImpact();
                    }
                  : null,
            ),
          ),
        ]);

    return LayoutBuilder(builder: (context, c) {
      if (c.maxWidth > c.maxHeight && c.maxHeight < 520) {
        return Row(children: [
          Expanded(child: info),
          SizedBox(width: c.maxWidth * 0.42, child: Center(child: controls)),
        ]);
      }
      return Column(children: [Expanded(child: info), controls]);
    });
  }

  Future<void> _panic(BuildContext context) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (c) => AlertDialog(
        title: const Text('Alles aus?'),
        content: const Text(
            'Cues, Abläufe und Szene werden ausgeblendet (Mikroports bleiben offen).'),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(c, false),
              child: const Text('Abbrechen')),
          FilledButton(
              style: FilledButton.styleFrom(backgroundColor: ScColors.error),
              onPressed: () => Navigator.pop(c, true),
              child: const Text('Alles aus')),
        ],
      ),
    );
    if (ok == true) l.send('/show/panic');
  }
}

class _RunRow extends StatelessWidget {
  final StageLink l;
  final ActiveCue a;
  const _RunRow(this.l, this.a);
  @override
  Widget build(BuildContext context) {
    final c = l.cue(a.id)!;
    final p = progress(l, a);
    final col = p.pre ? ScColors.warn : ScColors.active;
    return Container(
      margin: const EdgeInsets.only(bottom: 6),
      decoration: BoxDecoration(
        color: p.pre ? const Color(0xFF2A2415) : const Color(0xFF16301B),
        border: Border.all(
            color: p.pre ? const Color(0xFF5A4A1E) : const Color(0xFF2C5A36)),
        borderRadius: BorderRadius.circular(10),
      ),
      clipBehavior: Clip.antiAlias,
      child: Stack(children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(10, 4, 4, 4),
          child: Row(children: [
            Text('${c['number']} ',
                style: const TextStyle(fontWeight: FontWeight.bold)),
            Expanded(child: Text(cueName(c), overflow: TextOverflow.ellipsis)),
            Text(timeText(l, a),
                style: ScText.numberSmall.copyWith(color: col)),
            IconButton(
                icon: const Icon(Icons.close, size: 18),
                onPressed: () => l.send('/show/stop', [a.id, 0.5])),
          ]),
        ),
        Positioned.fill(
          child: Align(
            alignment: Alignment.bottomLeft,
            child: FractionallySizedBox(
                widthFactor: p.open ? 0 : p.frac,
                child: Container(height: 3, color: col)),
          ),
        ),
      ]),
    );
  }
}

// ------------------------------------------------------------------ Inspizienz
class _SmPane extends StatefulWidget {
  final StageLink l;
  const _SmPane(this.l);
  @override
  State<_SmPane> createState() => _SmPaneState();
}

class _SmPaneState extends State<_SmPane> {
  final _scroll = ScrollController();
  String _at = '';
  static const _rowH = 56.0;

  @override
  Widget build(BuildContext context) {
    final l = widget.l;
    final cues = l.cues;
    if (_at != l.playhead) {
      _at = l.playhead;
      final i = cues.indexWhere((c) => c['id'] == l.playhead);
      if (i >= 0) {
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (!_scroll.hasClients) return;
          final target =
              (i * _rowH - _scroll.position.viewportDimension / 2 + _rowH / 2)
                  .clamp(0.0, _scroll.position.maxScrollExtent);
          _scroll.animateTo(target,
              duration: const Duration(milliseconds: 300),
              curve: Curves.easeOut);
        });
      }
    }
    final t = TimeOfDay.now(), sec = DateTime.now().second;
    return Column(children: [
      Container(
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
        decoration: const BoxDecoration(
            border: Border(bottom: BorderSide(color: ScColors.divider))),
        child: Row(
            crossAxisAlignment: CrossAxisAlignment.baseline,
            textBaseline: TextBaseline.alphabetic,
            children: [
              Text(
                  '${t.hour.toString().padLeft(2, '0')}:${t.minute.toString().padLeft(2, '0')}:${sec.toString().padLeft(2, '0')}',
                  style: const TextStyle(
                      fontSize: 38,
                      fontWeight: FontWeight.w300,
                      fontFeatures: [FontFeature.tabularFigures()])),
              const SizedBox(width: 14),
              if (l.tc.isNotEmpty)
                Text('TC ${l.tc}',
                    style: const TextStyle(color: Color(0xFF8FA3C8))),
            ]),
      ),
      Expanded(
        child: cues.isEmpty
            ? const Padding(
                padding: EdgeInsets.all(20),
                child: Text('Die Cue-Liste ist leer.'))
            : ListView.builder(
                controller: _scroll,
                itemCount: cues.length,
                itemExtent: _rowH,
                itemBuilder: (_, i) => _SmRow(l, cues[i]),
              ),
      ),
    ]);
  }
}

class _SmRow extends StatelessWidget {
  final StageLink l;
  final Map<String, dynamic> c;
  const _SmRow(this.l, this.c);
  @override
  Widget build(BuildContext context) {
    final id = c['id'] as String;
    final a = l.activeOf(id);
    final play = id == l.playhead;
    final kid = (c['group'] ?? '') != '';
    final off = c['armed'] == false;
    final ty = typeOf(c);
    final notes = c['notes']?.toString() ?? '';
    final qc = parseColor(c['color']);
    final bg = play
        ? const Color(0xFF132017)
        : a != null && a.state == 'run'
            ? const Color(0xFF16301B)
            : Colors.transparent;
    return Opacity(
      opacity: off ? 0.4 : 1,
      child: Container(
        decoration: BoxDecoration(
          color: bg,
          border: Border(
            left: BorderSide(color: qc ?? Colors.transparent, width: 4),
            bottom: const BorderSide(color: Color(0xFF1A1D22)),
          ),
        ),
        padding: const EdgeInsets.fromLTRB(6, 0, 14, 0),
        child: Row(children: [
          SizedBox(
            width: 50,
            child: Text('${c['number']}',
                textAlign: TextAlign.right,
                style: TextStyle(
                    color: play ? ScColors.active : ScColors.textSecondary,
                    fontWeight: play ? FontWeight.bold : FontWeight.normal,
                    fontFeatures: const [FontFeature.tabularFigures()])),
          ),
          const SizedBox(width: 10),
          if (kid) const SizedBox(width: 16),
          Expanded(
            child: Column(
                mainAxisAlignment: MainAxisAlignment.center,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text.rich(
                    TextSpan(children: [
                      TextSpan(
                          text: '${ty.ico} ', style: TextStyle(color: ty.col)),
                      TextSpan(
                          text: '${cueName(c)} ${contMark[c['cont']] ?? ''}'),
                    ]),
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                        fontSize: play ? 19 : 15,
                        fontWeight: play ? FontWeight.bold : FontWeight.w500),
                  ),
                  if (notes.isNotEmpty)
                    Text(notes,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(
                            color: ScColors.textSecondary, fontSize: 12)),
                ]),
          ),
          if (a != null)
            Text(timeText(l, a),
                style: ScText.numberSmall.copyWith(
                    color: a.state == 'pre' ? ScColors.warn : ScColors.active)),
        ]),
      ),
    );
  }
}

// ------------------------------------------------------------------ Mischer
class _MixPane extends StatelessWidget {
  final StageLink l;
  const _MixPane(this.l);
  @override
  Widget build(BuildContext context) {
    return ListView(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
      children: [
        _Fader(
          key: const Key('master'),
          name: 'Master',
          sub: l.scene.isEmpty || l.scene == 'none' ? '' : 'Szene ${l.scene}',
          value: l.master,
          min: -60,
          max: 6,
          bold: true,
          onChanged: (v) => l.send('/master/gain', [v]),
        ),
        for (final n in l.graph.groups) _groupFader(l, n),
        if (l.objs.isEmpty)
          const Padding(
              padding: EdgeInsets.all(20),
              child: Text('Keine Objekte in der Szene.')),
        for (final o in l.objs)
          _Fader(
            key: Key('obj-${o.id}'),
            name: o.id,
            // Pegel aus dem Graphen: der Fader ist dann der Trim dazu
            sub: (o.kind == 'mic' ? 'Mikroport' : o.srcName) +
                (l.graph.linkInto('obj:${o.id}', 'gain') != null
                    ? ' · Trim zum Graphen'
                    : ''),
            value: o.gain,
            min: -60,
            max: 24,
            muted: o.mute,
            onChanged: (v) => l.send('${o.path}/gain', [v, 0.1]),
            onMute: () => l.send('${o.path}/mute', [o.mute ? 0 : 1]),
          ),
      ],
    );
  }
}

/// Gruppe = Knoten „Filter / Pegel“: Fader stellt seinen Pegel (ist der verbunden, den Trim dazu), M schaltet
/// stumm. Beides steht im Graph-Dokument und kommt damit in Szene und Sicherung.
/// Name einer Gruppe: `p.name`, sonst „Gruppe `id`“
String groupName(GNode n) {
  final p = n['p'];
  final s = p is Map ? '${p['name'] ?? ''}'.trim() : '';
  return s.isEmpty ? 'Gruppe ${n['id']}' : s;
}

Future<void> _renameGroup(BuildContext context, StageLink l, GNode n) async {
  final p = n['p'] as Map<String, dynamic>;
  final c = TextEditingController(text: '${p['name'] ?? ''}');
  final r = await showDialog<String>(
    context: context,
    builder: (ctx) => AlertDialog(
      title: const Text('Gruppe benennen'),
      content: TextField(
        key: const Key('grp-name'),
        controller: c,
        autofocus: true,
        decoration: InputDecoration(hintText: 'Gruppe ${n['id']}'),
        onSubmitted: (v) => Navigator.pop(ctx, v),
      ),
      actions: [
        TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: const Text('Abbrechen')),
        TextButton(
            onPressed: () => Navigator.pop(ctx, c.text),
            child: const Text('OK')),
      ],
    ),
  );
  if (r == null || r.trim() == '${p['name'] ?? ''}') return;
  l.snapGraph();
  if (r.trim().isEmpty) {
    p.remove('name');
  } else {
    p['name'] = r.trim();
  }
  l.commitGraph(now: true);
}

Widget _groupFader(StageLink l, GNode n) {
  final id = '${n['id']}';
  final p = n['p'] as Map<String, dynamic>;
  final linked = l.graph.linkInto(id, 'gain') != null;
  final key = linked ? 'trim' : 'gain';
  final members = l.graph.members(id);
  final muted = p['mute'] == true;
  return _Fader(
    key: Key('grp-$id'),
    name: groupName(n),
    sub: (members.isEmpty ? 'leer' : members.join(', ')) +
        (linked ? ' · Trim zum Graphen' : ''),
    value: gnum(p[key], 0),
    min: -60,
    max: 24,
    muted: muted,
    onStart: l.snapGraph,
    onRename: (ctx) => _renameGroup(ctx, l, n),
    onChanged: (v) {
      p[key] = v;
      l.commitGraph();
    },
    onMute: () {
      l.snapGraph();
      if (muted) {
        p.remove('mute');
      } else {
        p['mute'] = true;
      }
      l.commitGraph(now: true);
    },
  );
}

/// Fader, der während des Ziehens den eigenen Wert hält und sonst dem Server folgt.
class _Fader extends StatefulWidget {
  final String name, sub;
  final double value, min, max;
  final bool bold;
  final bool? muted;
  final ValueChanged<double> onChanged;
  final VoidCallback? onMute;

  /// vor dem Ziehen (Stand für Rückgängig merken)
  final VoidCallback? onStart;

  /// Name antippen → umbenennen
  final void Function(BuildContext)? onRename;
  const _Fader({
    super.key,
    required this.name,
    required this.sub,
    required this.value,
    required this.min,
    required this.max,
    required this.onChanged,
    this.bold = false,
    this.muted,
    this.onMute,
    this.onStart,
    this.onRename,
  });
  @override
  State<_Fader> createState() => _FaderState();
}

class _FaderState extends State<_Fader> {
  double? _drag;
  @override
  Widget build(BuildContext context) {
    final v = (_drag ?? widget.value).clamp(widget.min, widget.max);
    return Container(
      padding: const EdgeInsets.symmetric(vertical: 6),
      decoration: const BoxDecoration(
          border: Border(bottom: BorderSide(color: Color(0xFF1A1D22)))),
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        Row(children: [
          Expanded(
            child: Text.rich(
                TextSpan(children: [
                  TextSpan(
                      text: widget.name,
                      style: TextStyle(
                          fontWeight: widget.bold
                              ? FontWeight.bold
                              : FontWeight.normal)),
                  if (widget.sub.isNotEmpty)
                    TextSpan(
                        text: '  ${widget.sub}',
                        style: const TextStyle(
                            color: ScColors.textSecondary, fontSize: 12)),
                ]),
                overflow: TextOverflow.ellipsis),
          ),
          if (widget.onRename != null)
            IconButton(
              tooltip: 'Umbenennen',
              visualDensity: VisualDensity.compact,
              iconSize: 16,
              icon: const Icon(Icons.edit_outlined),
              onPressed: () => widget.onRename!(context),
            ),
          Text('${v.toStringAsFixed(1)} dB',
              style:
                  ScText.numberSmall.copyWith(color: ScColors.textSecondary)),
        ]),
        Row(children: [
          Expanded(
            child: Slider(
              value: v,
              min: widget.min,
              max: widget.max,
              divisions: ((widget.max - widget.min) * 2).round(),
              activeColor: ScColors.warn,
              onChangeStart: (x) {
                widget.onStart?.call();
                setState(() => _drag = x);
              },
              onChanged: (x) {
                setState(() => _drag = x);
                widget.onChanged(x);
              },
              onChangeEnd: (_) => setState(() => _drag = null),
            ),
          ),
          if (widget.muted != null)
            SizedBox(
              width: 52,
              child: TextButton(
                style: TextButton.styleFrom(
                  backgroundColor:
                      widget.muted! ? ScColors.warn : ScColors.surface2,
                  foregroundColor:
                      widget.muted! ? Colors.black : ScColors.textPrimary,
                ),
                onPressed: widget.onMute,
                child: const Text('M'),
              ),
            ),
        ]),
      ]),
    );
  }
}
