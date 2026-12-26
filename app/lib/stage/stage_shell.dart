// Rahmen der Ansichten Show · Inspizienz · Mischer · Cues · Bühne · Graph.
// Bedienplatz (breit): Kopfzeile mit Listen und „Bearbeiten | Show“, darunter die Ansichten, unten die
// Transportleiste mit GO in jeder Ansicht. Handy: Leiste unten, GO groß in „GO“ und schmal in allen anderen Ansichten.
import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:wakelock_plus/wakelock_plus.dart';

import '../showcontrol/ui/design_system/sc_colors.dart';
import 'alerts.dart';
import 'cue_editor.dart';
import 'fields.dart';
import 'graph_editor.dart';
import 'mixer.dart';
import 'pills.dart';
import 'show_view.dart';
import 'stage_link.dart';
import 'stage_map.dart';
import 'stage_menu.dart';
import 'status_bar.dart';
import 'transport.dart';

enum Pane { go, sm, mix, cues, stage, graph }

const _paneIcons = {
  Pane.go: Icons.play_arrow_outlined,
  Pane.sm: Icons.menu_book_outlined,
  Pane.mix: Icons.tune,
  Pane.cues: Icons.notes,
  Pane.stage: Icons.theater_comedy_outlined,
  Pane.graph: Icons.account_tree_outlined
};

/// Reiter am Handy; der Rest liegt unter „Mehr“
const _tabs = [Pane.go, Pane.cues, Pane.mix, Pane.stage];

const _paneNames = {
  Pane.go: 'Show',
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

  int _sec = -1;

  /// gedrückte Tasten, die einem Cue gehören
  final _held = <LogicalKeyboardKey>{};

  /// letzte Warnung oder Fehlermeldung, steht einige Sekunden oben über der Kopfzeile
  (String, String)? _toast;
  Timer? _toastEnd;

  /// Bildschirm anlassen, solange die Show offen ist – ein dunkles Handy ist kein GO-Knopf
  Future<void> _awake(bool on) async {
    try {
      await WakelockPlus.toggle(enable: on);
    } catch (_) {} // nicht jedes System kann das
  }

  /// Space, Esc: gelten überall außer im Graphen (dort gehören sie der Timeline und dem Werkzeug)
  bool get _keysHere => pane != Pane.graph;

  @override
  void initState() {
    super.initState();
    _awake(true);
    // Zeiten laufender Cues 5-mal je Sekunde neu zeichnen, sonst (Uhr, Rechenlast) nur im Sekundentakt.
    // Mit NVIDIA-Treiber zeichnet die App auf dem Prozessor, den der Ton braucht.
    _tick = Timer.periodic(const Duration(milliseconds: 200), (_) {
      final l = ref.read(stageLinkProvider);
      final sec = DateTime.now().second;
      final run = l.active.any((a) => !a.hold) ||
          l.post.isNotEmpty ||
          (pane == Pane.stage && l.connected);
      if (!run && sec == _sec) return;
      setState(() => _sec = sec);
    });
    SharedPreferences.getInstance().then((p) {
      final i = p.getInt('stage_pane');
      if (i != null && i < Pane.values.length && mounted) {
        setState(() => pane = Pane.values[i]);
      }
    });
    _logSub = ref.read(stageLinkProvider).log.listen((e) {
      if (e.$1 == 'info' || !mounted) return;
      _toastEnd?.cancel();
      _toastEnd = Timer(Duration(seconds: e.$1 == 'err' ? 10 : 5), () {
        if (mounted) setState(() => _toast = null);
      });
      setState(() => _toast = e);
    });
    FocusManager.instance.addEarlyKeyEventHandler(_onKey);
  }

  /// Tastenkürzel am Bedienplatz wie im Browser-Pult: Leertaste GO · Esc Stopp, zweimal kurz
  /// hintereinander = Alles aus · ↑↓ Zeiger (in Show, Inspizienz und Cues) · 1–6 Ansicht.
  /// Die Tasten zum Bearbeiten (Entf, Enter, Strg+Z/D) behandelt die Cue-Ansicht selbst.
  /// Abgefangen vor dem Fokusbaum: sonst drückte die Leertaste zusätzlich den Knopf mit Fokus.
  KeyEventResult _onKey(KeyEvent e) {
    // losgelassene Cue-Taste: auch dann melden, wenn inzwischen ein Dialog offen ist
    if (e is KeyUpEvent && _held.contains(e.logicalKey)) {
      _held.remove(e.logicalKey);
      ref.read(stageLinkProvider).send('/show/key', [keyName(e), 0]);
      return KeyEventResult.handled;
    }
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
    final list = pane == Pane.go || pane == Pane.cues || pane == Pane.sm;
    if (k == LogicalKeyboardKey.space && _keysHere) {
      if (first) l.go();
      return KeyEventResult
          .handled; // auch geschluckt, damit die Leertaste keinen Knopf mit Fokus drückt
    }
    if (k == LogicalKeyboardKey.escape && _keysHere) {
      // auf der Bühne hebt Esc erst die Auswahl auf
      if (pane == Pane.stage && stageHasSelection) {
        return KeyEventResult.ignored;
      }
      if (!first) return KeyEventResult.handled;
      final now = DateTime.now();
      final twice = now.difference(_escAt) < const Duration(milliseconds: 600);
      l.send(twice ? '/show/panic' : '/show/stop');
      _escAt = twice ? DateTime(0) : now;
      return KeyEventResult.handled;
    }
    // Tasten, die in der Show einem Cue gehören, gehen vor
    final name = _keysHere ? keyName(e) : null;
    if (name != null &&
        l.connected &&
        !l.standby &&
        l.cues.any((c) => '${c['key'] ?? ''}'.toUpperCase() == name)) {
      if (first) {
        _held.add(k);
        l.send('/show/key', [name, 1]);
      }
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
    _toastEnd?.cancel();
    _awake(false);
    super.dispose();
  }

  void _setPane(Pane p) {
    setState(() => pane = p);
    SharedPreferences.getInstance()
        .then((s) => s.setInt('stage_pane', p.index));
  }

  /// Cue in der Cue-Ansicht zeigen (aus Prüfung und Protokoll)
  void _showCue(String id) {
    _setPane(Pane.cues);
    ref.read(stageLinkProvider).reveal.value = id;
  }

  Widget _paneOf(StageLink l, bool wide) => switch (pane) {
        Pane.go => wide ? ShowPane(l) : GoPane(l),
        Pane.sm => SmPane(l, wide: wide),
        Pane.mix => MixPane(l),
        Pane.cues => CuePane(l),
        Pane.stage => StagePane(l),
        Pane.graph => l.locked
            ? Column(children: [
                const _LockNote(),
                Expanded(child: AbsorbPointer(child: GraphPane(l)))
              ])
            : GraphPane(l),
      };

  @override
  Widget build(BuildContext context) {
    final l = ref.watch(stageLinkProvider);
    final size = MediaQuery.sizeOf(context);
    final wide = size.width >= 1000 && size.height >= 560;
    final main = wide ? _desk(l) : _phone(l);
    final toast = _toast;
    return Stack(children: [
      main,
      if (toast != null)
        Positioned(
          top: MediaQuery.paddingOf(context).top + 4,
          left: 0,
          right: 0,
          child: Center(
            child: _Toast(toast.$1, toast.$2,
                onClose: () => setState(() => _toast = null)),
          ),
        ),
    ]);
  }

  /// „Show“ führt zur Show-Ansicht, „Bearbeiten“ von dort zu den Cues; Mischer und Bühne bleiben stehen
  void _onMode(bool show) {
    if (show && (pane == Pane.cues || pane == Pane.graph)) _setPane(Pane.go);
    if (!show && pane == Pane.go) _setPane(Pane.cues);
  }

  bool get _dark => pane == Pane.go || pane == Pane.sm;

  Widget _desk(StageLink l) => Scaffold(
        backgroundColor: _dark ? ScColors.stage : ScColors.bg,
        body: Column(children: [
          StatusBar(l,
              onCue: _showCue, onMode: _onMode, editLists: pane == Pane.cues),
          _RoleBanner(l),
          Container(
            height: 46,
            color: ScColors.bg,
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
            child: Row(children: [
              Segments<Pane>(items: [
                for (final p in Pane.values)
                  Seg(p, _paneNames[p]!, tip: 'Taste ${p.index + 1}')
              ], value: pane, onChanged: _setPane),
              const SizedBox(width: 16),
              Expanded(child: _Hint(l, onCue: _showCue)),
            ]),
          ),
          Expanded(child: ClipRect(child: _paneOf(l, true))),
        ]),
        bottomNavigationBar: TransportBar(l, keys: _keysHere, big: _dark),
      );

  Widget _phone(StageLink l) {
    final typing = MediaQuery.viewInsetsOf(context).bottom > 0;
    final tab = _tabs.indexOf(pane);
    return Scaffold(
      backgroundColor: ScColors.stage,
      appBar: AppBar(
        toolbarHeight: 52,
        titleSpacing: 16,
        backgroundColor: ScColors.bar,
        title: Row(children: [
          LinkDot(l),
          const SizedBox(width: 10),
          Expanded(
              child: Text(pane == Pane.go ? _showName(l) : _paneNames[pane]!,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(
                      fontSize: 17, fontWeight: FontWeight.w600))),
        ]),
        actions: [
          AlertBell(l, onCue: _showCue, quiet: true),
          if (l.locked)
            const Tooltip(
                message: 'Show-Modus: Bearbeiten gesperrt',
                child: Icon(Icons.lock_outline,
                    size: 18, color: ScColors.textDim)),
          const SizedBox(width: 10),
          const WallClock(seconds: false),
          const SizedBox(width: 16),
        ],
      ),
      body: Column(children: [
        _RoleBanner(l),
        Expanded(child: _paneOf(l, false)),
      ]),
      // beim Tippen weg: der Platz gehört dann dem Feld, und kein Daumen trifft GO
      bottomNavigationBar: typing
          ? null
          : Column(mainAxisSize: MainAxisSize.min, children: [
              if (pane != Pane.go) GoStrip(l),
              NavigationBar(
                selectedIndex: tab < 0 ? _tabs.length : tab,
                onDestinationSelected: (i) =>
                    i < _tabs.length ? _setPane(_tabs[i]) : _more(l),
                destinations: [
                  for (final p in _tabs)
                    NavigationDestination(
                        icon: Icon(_paneIcons[p]),
                        label: p == Pane.go ? 'GO' : _paneNames[p]!),
                  const NavigationDestination(
                      key: Key('menu'),
                      icon: Icon(Icons.more_horiz),
                      label: 'Mehr'),
                ],
              ),
            ]),
    );
  }

  static String _showName(StageLink l) => l.doc?['name']?.toString() ?? 'Show';

  void _more(StageLink l) => showMore(context, l, [
        for (final p in const [Pane.sm, Pane.graph])
          MoreItem(_paneIcons[p]!, _paneNames[p]!, () => _setPane(p)),
        if (l.connected && !l.standby)
          MoreItem(
              l.locked ? Icons.lock_open : Icons.lock_outline,
              l.locked ? 'Bearbeiten freigeben …' : 'Show-Modus einschalten',
              () => toggleLock(context, l)),
        MoreItem(Icons.notifications_none, 'Prüfung und Protokoll …',
            () => AlertBell.open(context, l, _showCue)),
      ]);
}

/// Neben den Ansichten: was vor der Vorstellung noch fehlt, sonst der Hinweis auf den Show-Modus
class _Hint extends StatelessWidget {
  final StageLink l;
  final ValueChanged<String> onCue;
  const _Hint(this.l, {required this.onCue});
  @override
  Widget build(BuildContext context) {
    final list = [
      for (final lv in const ['err', 'warn'])
        ...l.problems.where((p) => p.level == lv)
    ];
    if (list.isEmpty) {
      return Align(
        alignment: Alignment.centerRight,
        child: Text(l.locked ? 'Bearbeiten gesperrt' : '',
            style: const TextStyle(fontSize: 13, color: ScColors.textDim)),
      );
    }
    final p = list.first, c = l.cue(p.id);
    final col = p.isErr ? ScColors.error : ScColors.warn;
    return Align(
      alignment: Alignment.centerRight,
      child: InkWell(
        customBorder: const StadiumBorder(),
        canRequestFocus: false,
        onTap: c == null
            ? () => AlertBell.open(context, l, onCue)
            : () => onCue(p.id),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
          child: Row(mainAxisSize: MainAxisSize.min, children: [
            Container(
                width: 8,
                height: 8,
                decoration: BoxDecoration(color: col, shape: BoxShape.circle)),
            const SizedBox(width: 8),
            Flexible(
              child: Text(
                  '${list.length} ${list.length == 1 ? 'Hinweis' : 'Hinweise'}'
                  '${c == null ? '' : ' · Cue ${c['number']}'}: ${p.text}',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(fontSize: 13, color: col)),
            ),
          ]),
        ),
      ),
    );
  }
}

class _LockNote extends StatelessWidget {
  const _LockNote();
  @override
  Widget build(BuildContext context) => Container(
        width: double.infinity,
        color: ScColors.surface2,
        padding: const EdgeInsets.symmetric(vertical: 6, horizontal: 12),
        child: const Text(
            'Show-Modus: Bearbeiten ist gesperrt. Zum Ändern auf „Bearbeiten“ umschalten.',
            textAlign: TextAlign.center,
            style: TextStyle(color: ScColors.textSecondary)),
      );
}

/// Meldung des Servers, oben und nie über dem GO-Knopf
class _Toast extends StatelessWidget {
  final String level, text;
  final VoidCallback onClose;
  const _Toast(this.level, this.text, {required this.onClose});
  @override
  Widget build(BuildContext context) {
    final (icon, col) = levelMark(level);
    return Container(
      constraints: const BoxConstraints(maxWidth: 720),
      margin: const EdgeInsets.symmetric(horizontal: 8),
      decoration: BoxDecoration(boxShadow: const [
        BoxShadow(color: Colors.black54, blurRadius: 12, offset: Offset(0, 4))
      ], borderRadius: BorderRadius.circular(14)),
      child: Material(
        color: level == 'err' ? ScColors.errorBg : ScColors.warnBg,
        shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(14),
            side: BorderSide(color: col)),
        child: Row(mainAxisSize: MainAxisSize.min, children: [
          const SizedBox(width: 12),
          Icon(icon, size: 20, color: col),
          const SizedBox(width: 10),
          Flexible(child: Text(text, maxLines: 3)),
          IconButton(
              tooltip: 'Ausblenden (bleibt im Protokoll)',
              icon: const Icon(Icons.expand_less, size: 20),
              onPressed: onClose),
        ]),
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
            ScColors.error,
            Colors.black,
            'KEINE VERBINDUNG – die Anzeige ist veraltet, GO geht hier nicht. Suche den Rechner …'
          )
        : l.standby
            ? (
                ScColors.warnBg,
                ScColors.warn,
                'BACKUP im Mitlauf – tippen für den Hauptrechner'
              )
            : (
                ScColors.error,
                Colors.black,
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
                  textAlign: TextAlign.center,
                  style: TextStyle(color: fg, fontWeight: FontWeight.w700))),
        ),
      ),
    );
  }
}
