// Show fahren: breit die ganze Cue-Liste, daneben laufende Cues, griffbereite Fader und Ausgangspegel; am Handy die
// GO-Fernbedienung; dazu die Inspizienz-Ansicht (nur lesen, große Uhr). Dunkler Grund, große Schrift.
import 'package:material_ui/material_ui.dart';

import '../showcontrol/ui/design_system/sc_colors.dart';
import '../showcontrol/ui/design_system/sc_typography.dart';
import 'cue_lists.dart';
import 'cue_text.dart';
import 'fields.dart';
import 'meters.dart';
import 'mixer.dart';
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
    return LayoutBuilder(
      builder: (_, box) => Row(children: [
        Expanded(
            child:
                l.shown.cart ? CartGrid(l, l.shown) : ShowList(l, jump: true)),
        Container(
          width: (box.maxWidth * 0.28).clamp(330.0, 420.0),
          color: const Color(0xFF121213),
          padding: const EdgeInsets.fromLTRB(16, 4, 16, 12),
          child:
              Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            StageHead(run.isEmpty ? 'Kein Cue läuft' : 'Läuft'),
            Expanded(
              child: ListView(padding: EdgeInsets.zero, children: [
                for (final p in l.post) PostRow(l, p),
                for (final a in run) RunRow(l, a),
                // auch ohne laufenden Cue kann es klingen: die Szene
                if (l.objs.any((o) => !o.isMic && !o.id.startsWith('cue_')))
                  StageNote(
                      'Dazu klingt die Szene${l.scene.isEmpty || l.scene == 'none' ? '' : ' „${l.scene}“'}.'),
              ]),
            ),
            if (box.maxHeight >= 420) ...[
              const StageHead('Griffbereit'),
              SizedBox(
                  height: (box.maxHeight * 0.34).clamp(190.0, 320.0),
                  child: HandyFaders(l)),
            ],
            if (l.speakers.isNotEmpty && box.maxHeight >= 740) ...[
              const StageHead('Ausgänge (dBFS)'),
              SizedBox(
                  height: 96,
                  child: SpeakerMeters(l, key: const Key('meters'))),
            ],
          ]),
        ),
      ]),
    );
  }
}

/// Der nächste Cue groß, mit Notiz, Befund der Prüfung und dem, was danach kommt (Handy)
class NextCard extends StatelessWidget {
  final StageLink l;
  const NextCard(this.l, {super.key});

  @override
  Widget build(BuildContext context) {
    final n = l.cue(l.playhead);
    final after = n == null ? null : cueAfter(l, n);
    final notes = '${n?['notes'] ?? ''}';
    final bad = n == null ? null : l.problemOf('${n['id']}');
    return Container(
      width: double.infinity,
      color: ScColors.nextBg,
      padding: const EdgeInsets.fromLTRB(16, 12, 16, 14),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        const Text('Als Nächstes',
            style: TextStyle(color: ScColors.nextText, fontSize: 14)),
        const SizedBox(height: 2),
        Text(n == null ? 'Ende der Liste' : cueTitle(n),
            key: const Key('nextName'),
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
            style: const TextStyle(
                fontSize: 28, height: 1.15, fontWeight: FontWeight.w600)),
        if (n != null) ...[
          const SizedBox(height: 4),
          Text(
              notes.isNotEmpty
                  ? notes
                  : cueInfo(l, n).isEmpty
                      ? typeOf(n).name
                      : cueInfo(l, n),
              maxLines: 4,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                  fontSize: 17,
                  height: 1.3,
                  color: notes.isNotEmpty
                      ? ScColors.textPrimary
                      : ScColors.textSecondary)),
          if (!l.armed(n))
            const _Hint(ScColors.warn, 'unscharf – GO überspringt die Wirkung'),
          if (bad != null)
            _Hint(bad.isErr ? ScColors.error : ScColors.warn, bad.text),
        ],
        if (after != null) ...[
          const SizedBox(height: 6),
          Text('danach: ${cueTitle(after)}',
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(color: ScColors.textDim)),
        ],
      ]),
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
const _wInfo = 230.0;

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
  static const _rowH = 62.0;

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
              _ShowRow(l, cues[i], jump: widget.jump, info: box.maxWidth > 700),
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
    final (col, text, bg) = a != null
        ? wait
            ? (ScColors.warn, ScColors.warn, ScColors.warnBg)
            : (ScColors.active, ScColors.textPrimary, ScColors.activeBg)
        : play
            ? (ScColors.next, ScColors.textPrimary, ScColors.nextBg)
            : (Colors.transparent, ScColors.textSecondary, Colors.transparent);
    final p = a == null ? null : progress(l, a);
    void set() => l.send('/show/playhead', [id]);
    final can = jump && l.connected && !l.standby;
    final mark = cueColor(l, c);
    return Opacity(
      opacity: l.armed(c) ? 1 : 0.45,
      child: Material(
        color: a == null && !play && isHeading(c) ? ScColors.card : bg,
        child: InkWell(
          key: ValueKey('row:$id'),
          onDoubleTap: can ? set : null,
          canRequestFocus: false,
          child: Stack(children: [
            Container(
              decoration: BoxDecoration(
                border: Border(
                  // läuft grün, als Nächstes blau – steht beides an, zeigt der Rand den Zeiger
                  left: BorderSide(
                      color: play ? ScColors.next : col, width: info ? 8 : 6),
                  bottom: const BorderSide(color: Color(0xFF1E1E1F)),
                ),
              ),
              child: Row(children: [
                Tooltip(
                  message: can && !play ? 'Zeiger hierher' : '',
                  child: InkWell(
                    onTap: can ? set : null,
                    canRequestFocus: false,
                    child: SizedBox(
                      width: info ? 62 : 48,
                      height: double.infinity,
                      child: Align(
                        alignment: Alignment.centerRight,
                        child: Text('${c['number']}',
                            maxLines: 1,
                            style: ScText.number.copyWith(
                                fontSize: info ? 21 : 18,
                                fontWeight: FontWeight.w600)),
                      ),
                    ),
                  ),
                ),
                SizedBox(width: 8 + l.parents(c).length.clamp(0, 5) * 20.0),
                FoldMark(l, c),
                if (mark != null)
                  Container(
                      width: 5,
                      height: 28,
                      margin: const EdgeInsets.only(right: 8),
                      decoration: BoxDecoration(
                          color: mark, borderRadius: BorderRadius.circular(3))),
                if (info) ...[
                  CueIcon(typeOf(c), size: 22),
                  const SizedBox(width: 14),
                ] else
                  const SizedBox(width: 4),
                Expanded(
                  child: Column(
                      mainAxisAlignment: MainAxisAlignment.center,
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(cueName(c),
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                                fontSize: info ? 19 : 17,
                                height: 1.2,
                                fontWeight:
                                    play || c['type'] == 'group' || isHeading(c)
                                        ? FontWeight.w600
                                        : FontWeight.w500)),
                        if (notes.isNotEmpty)
                          Text(notes,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: const TextStyle(
                                  color: ScColors.textDim, fontSize: 13.5)),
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
                      child: Text(bad?.text ?? cueShort(l, c),
                          maxLines: 2,
                          textAlign: TextAlign.right,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                              fontSize: 13.5,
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
                  width: info ? 124 : 96,
                  child: Text(a != null ? runText(l, a) : plannedText(l, c),
                      maxLines: 1,
                      textAlign: TextAlign.right,
                      style: ScText.number.copyWith(
                          color: text,
                          fontSize: info ? 17 : 15,
                          fontWeight:
                              a == null ? FontWeight.w500 : FontWeight.w600)),
                ),
                SizedBox(
                    width: 32,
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
                  left: info ? 8 : 6,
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
          NextCard(l),
          Expanded(
            child: ListView(
              padding: const EdgeInsets.fromLTRB(12, 12, 12, 0),
              children: [
                for (final p in l.post) PostRow(l, p),
                for (final a in run) RunRow(l, a),
              ],
            ),
          ),
        ]
      ]);
      final controls = Padding(
        padding: const EdgeInsets.fromLTRB(12, 8, 12, 12),
        child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              // weit weg vom GO: „Alles aus“ soll man nicht versehentlich treffen
              Align(
                  alignment: Alignment.centerRight,
                  child: PanicButton(l, key: const Key('panic'), height: 46)),
              const SizedBox(height: 16),
              TransportButtons(l, expand: true),
              const SizedBox(height: 12),
              GoButton(l,
                  key: const Key('go'),
                  height:
                      flat ? 110 : (c.maxHeight * 0.25).clamp(120.0, 200.0)),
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

  /// am Bedienplatz stehen Listen und Uhr schon in der Kopfzeile
  final bool wide;
  const SmPane(this.l, {super.key, this.wide = false});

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
                      fontWeight: FontWeight.w500,
                      fontFeatures: [FontFeature.tabularFigures()])),
              const SizedBox(width: 14),
              if (l.tc.isNotEmpty)
                Text('TC ${l.tc}',
                    style: const TextStyle(color: ScColors.textSecondary)),
            ]),
      ),
      if (!wide) ListBar(l),
      Expanded(child: l.shown.cart ? CartGrid(l, l.shown) : ShowList(l)),
    ]);
  }
}
