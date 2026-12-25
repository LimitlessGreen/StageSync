// Show fahren: breit die ganze Cue-Liste mit „als Nächstes“, laufenden Cues und Ausgangspegeln; am Handy die
// GO-Fernbedienung; dazu die Inspizienz-Ansicht (nur lesen, große Uhr).
import 'package:material_ui/material_ui.dart';

import '../showcontrol/ui/design_system/sc_colors.dart';
import '../showcontrol/ui/design_system/sc_typography.dart';
import 'cue_lists.dart';
import 'cue_text.dart';
import 'fields.dart';
import 'meters.dart';
import 'stage_link.dart';
import 'transport.dart';

/// laufende Cues, die es in der Liste gibt
List<ActiveCue> _running(StageLink l) =>
    l.active.where((a) => l.cue(a.id) != null).toList();

// ------------------------------------------------------------------ Bedienplatz
class ShowPane extends StatelessWidget {
  final StageLink l;
  const ShowPane(this.l, {super.key});

  @override
  Widget build(BuildContext context) {
    final run = _running(l);
    return Row(children: [
      Expanded(
          child: Column(children: [
        ListBar(l),
        if (l.shown.cart)
          Expanded(child: CartGrid(l, l.shown))
        else ...[
          const _ListHead(),
          Expanded(child: ShowList(l, jump: true)),
        ]
      ])),
      Container(
        width: 400,
        decoration: const BoxDecoration(
            color: ScColors.surface,
            border: Border(left: BorderSide(color: ScColors.divider))),
        child:
            Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          Padding(padding: const EdgeInsets.all(12), child: NextCard(l)),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 12),
            child: StageHead(run.isEmpty ? 'Kein Cue läuft' : 'Läuft'),
          ),
          Expanded(
            child: ListView(
                padding: const EdgeInsets.symmetric(horizontal: 12),
                children: [
                  for (final a in run) RunRow(l, a),
                  for (final p in l.post) PostRow(l, p),
                  // auch ohne laufenden Cue kann es klingen: die Szene
                  if (l.objs.any((o) => !o.isMic && !o.id.startsWith('cue_')))
                    StageNote(
                        'Dazu klingt die Szene${l.scene.isEmpty || l.scene == 'none' ? '' : ' „${l.scene}“'}.'),
                ]),
          ),
          if (l.speakers.isNotEmpty) ...[
            const Padding(
                padding: EdgeInsets.symmetric(horizontal: 12),
                child: StageHead('Ausgänge (dBFS)')),
            Padding(
                padding: const EdgeInsets.fromLTRB(12, 0, 12, 8),
                child: SizedBox(
                    height: 150,
                    child: SpeakerMeters(l, key: const Key('meters')))),
          ],
        ]),
      ),
    ]);
  }
}

/// Der nächste Cue groß, mit Notiz, Befund der Prüfung und dem, was danach kommt
class NextCard extends StatelessWidget {
  final StageLink l;
  final bool frame;
  const NextCard(this.l, {super.key, this.frame = true});

  @override
  Widget build(BuildContext context) {
    final n = l.cue(l.playhead);
    final after = n == null ? null : cueAfter(l, n);
    final notes = '${n?['notes'] ?? ''}';
    final bad = n == null ? null : l.problemOf('${n['id']}');
    final off = n != null && !l.armed(n);
    final body =
        Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      const Text('ALS NÄCHSTES',
          style: TextStyle(
              color: ScColors.next,
              fontSize: 11,
              fontWeight: FontWeight.w700,
              letterSpacing: 1.2)),
      const SizedBox(height: 4),
      Text(n == null ? 'Ende der Liste' : cueTitle(n),
          key: frame ? null : const Key('nextName'),
          maxLines: 3,
          overflow: TextOverflow.ellipsis,
          style: const TextStyle(
              fontSize: 26, height: 1.15, fontWeight: FontWeight.w700)),
      if (n != null) ...[
        const SizedBox(height: 6),
        Row(children: [
          CueIcon(typeOf(n), size: 16),
          const SizedBox(width: 6),
          Expanded(
              child: Text(
                  cueInfo(l, n).isEmpty ? typeOf(n).name : cueInfo(l, n),
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(color: ScColors.textSecondary))),
        ]),
        if (off)
          const _Hint(ScColors.warn, 'unscharf – GO überspringt die Wirkung'),
        if (bad != null)
          _Hint(bad.isErr ? ScColors.error : ScColors.warn, bad.text),
        if (notes.isNotEmpty) ...[
          const SizedBox(height: 8),
          Text(notes,
              maxLines: 5,
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(fontSize: 16, height: 1.3)),
        ],
      ],
      if (after != null) ...[
        const SizedBox(height: 10),
        Text('danach: ${cueTitle(after)}',
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: const TextStyle(color: ScColors.textDim)),
      ],
    ]);
    if (!frame) return body;
    return Container(
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
          color: ScColors.nextBg,
          borderRadius: BorderRadius.circular(10),
          border: Border.all(color: ScColors.next.withValues(alpha: 0.5))),
      child: body,
    );
  }
}

class _Hint extends StatelessWidget {
  final Color col;
  final String text;
  const _Hint(this.col, this.text);
  @override
  Widget build(BuildContext context) => Padding(
        padding: const EdgeInsets.only(top: 6),
        child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Icon(Icons.warning_amber_rounded, size: 18, color: col),
          const SizedBox(width: 6),
          Expanded(
              child: Text(text,
                  style: TextStyle(color: col, fontWeight: FontWeight.w600))),
        ]),
      );
}

// ------------------------------------------------------------------ Liste
const _wNr = 56.0, _wInfo = 260.0, _wTime = 84.0;

class _ListHead extends StatelessWidget {
  const _ListHead();
  @override
  Widget build(BuildContext context) {
    const st = TextStyle(color: ScColors.textDim, fontSize: 11);
    return LayoutBuilder(
      builder: (_, box) => Container(
        height: 28,
        decoration: const BoxDecoration(
            border: Border(bottom: BorderSide(color: ScColors.divider))),
        child: Row(children: [
          const SizedBox(width: 38),
          const SizedBox(
              width: _wNr,
              child: Text('Nr.', textAlign: TextAlign.right, style: st)),
          const SizedBox(width: 54),
          const Expanded(child: Text('Name', style: st)),
          if (box.maxWidth > 760)
            const SizedBox(
                width: _wInfo,
                child: Padding(
                    padding: EdgeInsets.only(left: 10),
                    child: Text('Wirkung', style: st))),
          const SizedBox(
              width: _wTime,
              child: Text('Zeit', textAlign: TextAlign.right, style: st)),
          const SizedBox(width: 38),
        ]),
      ),
    );
  }
}

/// Cue-Liste zum Mitlesen; folgt dem Zeiger. [jump]: Zeiger lässt sich setzen (Tipp auf den Rand oder Doppelklick)
class ShowList extends StatefulWidget {
  final StageLink l;
  final bool jump;
  const ShowList(this.l, {super.key, this.jump = false});
  @override
  State<ShowList> createState() => _ShowListState();
}

class _ShowListState extends State<ShowList> {
  final _scroll = ScrollController();
  String _at = '';
  static const _rowH = 52.0;

  @override
  void dispose() {
    _scroll.dispose();
    super.dispose();
  }

  static List<Map<String, dynamic>> _visible(StageLink l) => [
        for (final c in l.listCues)
          if (!l.parents(c).any((g) => l.folded.contains(g['id']))) c
      ];

  void _follow() {
    if (!mounted || !_scroll.hasClients) return;
    final l = widget.l;
    final rows = _visible(l), at = l.cue(l.playhead);
    // steht der Zeiger in einer zugeklappten Gruppe, zählt die Gruppe
    final ids = {
      l.playhead,
      if (at != null)
        for (final g in l.parents(at)) '${g['id']}'
    };
    var i = rows.lastIndexWhere((c) => ids.contains(c['id']));
    if (i < 0) i = rows.length;
    // Zeiger im oberen Drittel: man sieht, was war, und vor allem, was kommt
    final y = (i * _rowH - _scroll.position.viewportDimension / 3)
        .clamp(0.0, _scroll.position.maxScrollExtent);
    _scroll.animateTo(y,
        duration: const Duration(milliseconds: 300), curve: Curves.easeOut);
  }

  @override
  Widget build(BuildContext context) {
    final l = widget.l;
    final cues = _visible(l);
    if (_at != l.playhead) {
      _at = l.playhead;
      WidgetsBinding.instance.addPostFrameCallback((_) => _follow());
    }
    if (cues.isEmpty) {
      return const Padding(
          padding: EdgeInsets.all(24),
          child: Text(
              'Die Cue-Liste ist leer.\n\nCues legt man unter „Cues“ an, eine andere Show öffnet man oben über den Namen.',
              style: TextStyle(color: ScColors.textSecondary)));
    }
    return LayoutBuilder(
      builder: (_, box) => Scrollbar(
        controller: _scroll,
        child: ListView.builder(
          controller: _scroll,
          itemCount: cues.length,
          itemExtent: _rowH,
          itemBuilder: (_, i) =>
              _ShowRow(l, cues[i], jump: widget.jump, info: box.maxWidth > 760),
        ),
      ),
    );
  }
}

class _ShowRow extends StatelessWidget {
  final StageLink l;
  final Map<String, dynamic> c;
  final bool jump, info;
  const _ShowRow(this.l, this.c, {required this.jump, required this.info});

  @override
  Widget build(BuildContext context) {
    final id = c['id'] as String;
    final a = l.activeOf(id);
    final play = id == l.playhead;
    final notes = '${c['notes'] ?? ''}';
    final bad = l.problemOf(id);
    final cont = contOf(c);
    final wait = a != null && (a.hold || a.state == 'pre');
    final col = a == null
        ? null
        : wait
            ? ScColors.warn
            : ScColors.active;
    final p = a == null ? null : progress(l, a);
    void set() => l.send('/show/playhead', [id]);
    final can = jump && l.connected && !l.standby;
    return Opacity(
      opacity: l.armed(c) ? 1 : 0.45,
      child: Material(
        color: play
            ? ScColors.nextBg
            : a != null
                ? (wait ? ScColors.warnBg : ScColors.activeBg)
                : isHeading(c)
                    ? ScColors.surface2
                    : Colors.transparent,
        child: InkWell(
          key: ValueKey('row:$id'),
          onDoubleTap: can ? set : null,
          canRequestFocus: false,
          child: Stack(children: [
            Container(
              decoration: BoxDecoration(
                border: Border(
                  left: BorderSide(
                      color: cueColor(l, c) ?? Colors.transparent, width: 5),
                  bottom: const BorderSide(color: ScColors.line),
                ),
              ),
              child: Row(children: [
                Tooltip(
                  message: can && !play ? 'Zeiger hierher' : '',
                  child: InkWell(
                    onTap: can ? set : null,
                    canRequestFocus: false,
                    child: SizedBox(
                      width: 33,
                      height: double.infinity,
                      child: play
                          ? const Icon(Icons.play_arrow,
                              color: ScColors.next, size: 24)
                          : null,
                    ),
                  ),
                ),
                SizedBox(
                  width: _wNr,
                  child: Text('${c['number']}',
                      maxLines: 1,
                      textAlign: TextAlign.right,
                      style: ScText.number.copyWith(
                          fontSize: 16,
                          color: play
                              ? ScColors.next
                              : col ?? ScColors.textSecondary)),
                ),
                SizedBox(width: 4 + l.parents(c).length.clamp(0, 5) * 20.0),
                FoldMark(l, c),
                CueIcon(typeOf(c)),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                      mainAxisAlignment: MainAxisAlignment.center,
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(cueName(c),
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                                fontSize: 16,
                                height: 1.2,
                                fontWeight:
                                    play || c['type'] == 'group' || isHeading(c)
                                        ? FontWeight.w700
                                        : FontWeight.w500)),
                        if (notes.isNotEmpty)
                          Text(notes,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: const TextStyle(
                                  color: ScColors.textSecondary,
                                  fontSize: 12.5)),
                      ]),
                ),
                if (c['flag'] == true)
                  const Icon(Icons.flag, size: 16, color: ScColors.textPrimary),
                if ('${c['key'] ?? ''}'.isNotEmpty)
                  Padding(
                      padding: const EdgeInsets.only(left: 6),
                      child: KeyCap('${c['key']}')),
                if (info)
                  SizedBox(
                    width: _wInfo,
                    child: Padding(
                      padding: const EdgeInsets.only(left: 10),
                      child: Text(bad?.text ?? cueInfo(l, c),
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                              fontSize: 12.5,
                              color: bad == null
                                  ? ScColors.textDim
                                  : bad.isErr
                                      ? ScColors.error
                                      : ScColors.warn)),
                    ),
                  )
                else if (bad != null)
                  Tooltip(
                      message: bad.text,
                      child: Icon(Icons.warning_amber_rounded,
                          size: 20,
                          color: bad.isErr ? ScColors.error : ScColors.warn)),
                SizedBox(
                  width: _wTime,
                  child: Text(a != null ? timeText(l, a) : _planned(l, c),
                      maxLines: 1,
                      textAlign: TextAlign.right,
                      style: a == null
                          ? ScText.numberSmall
                              .copyWith(color: ScColors.textDim, fontSize: 13)
                          : ScText.number.copyWith(color: col, fontSize: 16)),
                ),
                SizedBox(
                    width: 38,
                    child: cont == null
                        ? null
                        : Tooltip(
                            message: cont.$2,
                            child: Icon(cont.$1,
                                size: 16, color: ScColors.textDim))),
              ]),
            ),
            if (p != null && !p.open)
              Positioned(
                  left: 5,
                  right: 0,
                  bottom: 0,
                  child: LinearProgressIndicator(
                      value: p.frac,
                      minHeight: 3,
                      color: col,
                      backgroundColor: Colors.transparent)),
          ]),
        ),
      ),
    );
  }

  /// Zeiten, die schon vorher feststehen: geladene Stelle, Vorlauf, Blendzeit, Länge der Datei
  static String _planned(StageLink l, Map<String, dynamic> c) {
    final at = l.loaded[c['id']];
    if (at != null) return 'ab ${fmtLen(at < 0 ? -at : at)}';
    String t(Object? v) {
      final x = v is num ? v.toDouble() : 0.0;
      return x == x.roundToDouble() ? '${x.toInt()}' : x.toStringAsFixed(1);
    }

    final pre =
        c['pre'] is num && (c['pre'] as num) > 0 ? '+${t(c['pre'])} ' : '';
    final len = switch (c['type']) {
      'fade' || 'wait' => '${t(c['time'])} s',
      'scene' => '${t(c['fade'])} s',
      'audio' || 'video' => switch (playTime(l, c)) {
          null => '',
          < 0 => '∞',
          final x => fmtLen(x)
        },
      _ => ''
    };
    return pre.isNotEmpty && len.isEmpty ? '${pre}s' : '$pre$len';
  }
}

// ------------------------------------------------------------------ Handy: GO
class GoPane extends StatelessWidget {
  final StageLink l;
  const GoPane(this.l, {super.key});

  @override
  Widget build(BuildContext context) {
    final run = _running(l);
    return LayoutBuilder(builder: (context, c) {
      final flat = c.maxWidth > c.maxHeight && c.maxHeight < 520;
      final info =
          Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        ListBar(l),
        if (l.shown.cart)
          Expanded(child: CartGrid(l, l.shown))
        else ...[
          Padding(
              padding: const EdgeInsets.fromLTRB(16, 14, 16, 10),
              child: NextCard(l, frame: false)),
          const Divider(),
          Expanded(
            child: ListView(
              padding: const EdgeInsets.fromLTRB(12, 10, 12, 0),
              children: [
                for (final a in run) RunRow(l, a),
                for (final p in l.post) PostRow(l, p),
              ],
            ),
          ),
        ]
      ]);
      final controls = Padding(
        padding: const EdgeInsets.fromLTRB(12, 10, 12, 12),
        child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              TransportButtons(l, expand: true),
              // Abstand: „Alles aus“ soll man beim GO nicht versehentlich treffen
              const SizedBox(height: 16),
              GoButton(l, key: const Key('go'), height: flat ? 110 : 130),
            ]),
      );
      if (flat) {
        return Row(children: [
          Expanded(child: info),
          SizedBox(width: c.maxWidth * 0.48, child: Center(child: controls)),
        ]);
      }
      return Column(children: [Expanded(child: info), controls]);
    });
  }
}

// ------------------------------------------------------------------ Inspizienz
class SmPane extends StatelessWidget {
  final StageLink l;
  const SmPane(this.l, {super.key});

  @override
  Widget build(BuildContext context) {
    final t = DateTime.now();
    String two(int x) => x.toString().padLeft(2, '0');
    return Column(children: [
      Container(
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
        decoration: const BoxDecoration(
            border: Border(bottom: BorderSide(color: ScColors.divider))),
        child: Row(
            crossAxisAlignment: CrossAxisAlignment.baseline,
            textBaseline: TextBaseline.alphabetic,
            children: [
              Text('${two(t.hour)}:${two(t.minute)}:${two(t.second)}',
                  style: const TextStyle(
                      fontSize: 40,
                      fontWeight: FontWeight.w300,
                      fontFeatures: [FontFeature.tabularFigures()])),
              const SizedBox(width: 14),
              if (l.tc.isNotEmpty)
                Text('TC ${l.tc}',
                    style: const TextStyle(color: ScColors.textSecondary)),
            ]),
      ),
      ListBar(l),
      Expanded(child: l.shown.cart ? CartGrid(l, l.shown) : ShowList(l)),
    ]);
  }
}
