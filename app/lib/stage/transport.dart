// Fahren: GO-Knopf, Transportleiste (am Bedienplatz in jeder Ansicht unten), laufende Cues, Alles aus.
import 'dart:async';

import 'package:flutter/gestures.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../showcontrol/ui/design_system/sc_colors.dart';
import '../showcontrol/ui/design_system/sc_typography.dart';
import 'cue_text.dart';
import 'stage_link.dart';

/// Schrift auf dem grünen Knopf
const _onGo = Color(0xFF06170D);

/// GO. Löst beim Drücken aus, nicht erst beim Loslassen – sonst kommt der Einsatz je nach Finger später.
class GoButton extends StatelessWidget {
  final StageLink l;
  final double height;
  final String hint;
  const GoButton(this.l, {super.key, required this.height, this.hint = ''});

  /// Schrift des GO, passend zur Höhe des Knopfs
  double get _font => (height * 0.44).clamp(24.0, 76.0);

  @override
  Widget build(BuildContext context) {
    final on = l.canGo;
    final flash =
        DateTime.now().difference(l.goAt) < const Duration(milliseconds: 260);
    final why = !l.connected
        ? 'keine Verbindung'
        : l.standby
            ? 'Backup im Mitlauf'
            : l.cues.isEmpty
                ? 'keine Cues'
                : 'Ende der Liste';
    return Semantics(
      button: true,
      enabled: on,
      label: 'GO',
      onTap: on ? l.go : null,
      child: Listener(
        onPointerDown: (e) {
          if (!on) return;
          if (e.kind == PointerDeviceKind.mouse &&
              e.buttons != kPrimaryButton) {
            return;
          }
          l.go();
          HapticFeedback.mediumImpact();
        },
        child: MouseRegion(
          cursor: on ? SystemMouseCursors.click : SystemMouseCursors.basic,
          child: Container(
            height: height,
            alignment: Alignment.center,
            decoration: BoxDecoration(
              color: !on
                  ? ScColors.surface2
                  : flash
                      ? Colors.white
                      : ScColors.active,
              borderRadius:
                  BorderRadius.circular((height * 0.26).clamp(14.0, 32.0)),
            ),
            child: ExcludeSemantics(
              child: Column(mainAxisSize: MainAxisSize.min, children: [
                Text('GO',
                    style: TextStyle(
                        fontSize: on ? _font : _font.clamp(24.0, 40.0),
                        height: 1.05,
                        fontWeight: FontWeight.w700,
                        color: on ? _onGo : ScColors.textDisabled)),
                if (!on || hint.isNotEmpty)
                  Text(on ? hint : why,
                      style: TextStyle(
                          fontSize: 11,
                          fontWeight: FontWeight.w600,
                          color: on ? _onGo : ScColors.textDim)),
              ]),
            ),
          ),
        ),
      ),
    );
  }
}

/// „Alles aus“ nimmt auch die Szene weg, deshalb braucht es zwei Drücke: Der erste macht den Knopf scharf
/// („Nochmal“), der zweite löst aus. Am Bedienplatz geht es auch mit zweimal Esc.
class PanicButton extends StatefulWidget {
  final StageLink l;
  final double height, width;
  const PanicButton(this.l, {super.key, this.height = 56, this.width = 112});
  @override
  State<PanicButton> createState() => _PanicButtonState();
}

class _PanicButtonState extends State<PanicButton> {
  Timer? _off, _soon;

  @override
  void dispose() {
    _off?.cancel();
    _soon?.cancel();
    super.dispose();
  }

  void _press() {
    if (_off == null) {
      _soon = Timer(const Duration(milliseconds: 200), () => _soon = null);
      setState(() => _off = Timer(const Duration(milliseconds: 2500), () {
            if (mounted) setState(() => _off = null);
          }));
      return;
    }
    // ein Doppeltipp aus Versehen zählt nicht als zweiter Druck
    if (_soon != null) return;
    _off?.cancel();
    setState(() => _off = null);
    widget.l.send('/show/panic');
  }

  @override
  Widget build(BuildContext context) {
    final on = widget.l.connected && !widget.l.standby;
    final hot = _off != null;
    return Tooltip(
      message: 'Cues, Abläufe und Szene ausblenden (zweimal drücken)',
      child: Opacity(
        opacity: on ? 1 : 0.4,
        child: Material(
          color: hot ? ScColors.error : ScColors.errorBg,
          shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(18),
              side: const BorderSide(color: ScColors.error, width: 1.5)),
          clipBehavior: Clip.antiAlias,
          child: InkWell(
            canRequestFocus: false,
            onTap: on ? _press : null,
            child: SizedBox(
              height: widget.height,
              width: widget.width,
              child: Center(
                child: Text(hot ? 'Nochmal' : 'Alles aus',
                    style: TextStyle(
                        fontSize: 16,
                        fontWeight: FontWeight.w600,
                        color: hot ? Colors.black : const Color(0xFFFF9089))),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// Knopf der Transportleiste: groß genug für schnelles Treffen
class _TBtn extends StatelessWidget {
  final IconData? icon;
  final String label, tip;
  final VoidCallback? onTap;
  final bool hold;
  final double height;
  const _TBtn(this.icon, this.label,
      {super.key,
      this.onTap,
      this.tip = '',
      this.hold = false,
      this.height = 56});
  @override
  Widget build(BuildContext context) {
    final fg = hold ? Colors.black : ScColors.textPrimary;
    final btn = Material(
      color: hold ? ScColors.warn : ScColors.surface2,
      borderRadius: BorderRadius.circular(18),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: onTap,
        canRequestFocus: false,
        child: Opacity(
          opacity: onTap == null ? 0.4 : 1,
          child: SizedBox(
            height: height,
            child: Center(
                child: icon != null
                    ? Icon(icon, size: 26, color: fg)
                    : Text(label,
                        maxLines: 1,
                        style: TextStyle(
                            fontSize: 16,
                            fontWeight: FontWeight.w500,
                            color: fg))),
          ),
        ),
      ),
    );
    return tip.isEmpty ? btn : Tooltip(message: tip, child: btn);
  }
}

/// Zeiger ↑↓, Anhalten, Stopp. [expand]: Knöpfe füllen die Breite (Handy)
class TransportButtons extends StatelessWidget {
  final StageLink l;
  final bool expand;
  final double height;
  const TransportButtons(this.l,
      {super.key, this.expand = false, this.height = 56});

  @override
  Widget build(BuildContext context) {
    final on = l.connected && !l.standby;
    final held = l.allHeld;
    Widget fit(Widget w) =>
        expand ? Expanded(child: w) : SizedBox(width: 100, child: w);
    const gap = SizedBox(width: 8);
    return Row(
        mainAxisSize: expand ? MainAxisSize.max : MainAxisSize.min,
        children: [
          SizedBox(
            width: 56,
            child: _TBtn(Icons.keyboard_arrow_up, '',
                key: const Key('prev'),
                height: height,
                tip: 'Zeiger zurück',
                onTap: on ? () => l.send('/show/prev') : null),
          ),
          gap,
          SizedBox(
            width: 56,
            child: _TBtn(Icons.keyboard_arrow_down, '',
                key: const Key('next'),
                height: height,
                tip: 'Zeiger vor',
                onTap: on ? () => l.send('/show/next') : null),
          ),
          gap,
          fit(_TBtn(null, held ? 'Weiter' : 'Anhalten',
              key: const Key('pause'),
              height: height,
              tip: held
                  ? 'Angehaltene Cues weiterlaufen lassen'
                  : 'Laufende Cues anhalten; weiter geht es an derselben Stelle',
              hold: held,
              onTap: on && l.active.isNotEmpty ? l.pause : null)),
          gap,
          fit(_TBtn(null, 'Stopp',
              key: const Key('stop'),
              height: height,
              tip: 'Alle Cues ausblenden, die Szene bleibt stehen',
              onTap: on ? () => l.send('/show/stop') : null)),
        ]);
  }
}

/// Unterzeile zum nächsten Cue: Befund der Prüfung, sonst Notiz, sonst Wirkung
Widget _nextSub(StageLink l, Map<String, dynamic> n,
    {double size = 14, int lines = 1}) {
  final bad = l.problemOf('${n['id']}');
  final notes = '${n['notes'] ?? ''}';
  return Text(bad?.text ?? (notes.isNotEmpty ? notes : cueInfo(l, n)),
      maxLines: lines,
      overflow: TextOverflow.ellipsis,
      style: TextStyle(
          fontSize: size,
          height: 1.25,
          color: bad == null
              ? ScColors.textPrimary
              : bad.isErr
                  ? ScColors.error
                  : ScColors.warn));
}

/// Transportleiste am Bedienplatz: steht in jeder Ansicht unten, GO immer links unten.
/// [big]: Show und Inspizienz, dort zählt die Lesbarkeit aus der Entfernung.
class TransportBar extends StatelessWidget {
  final StageLink l;

  /// gelten Leertaste und Esc in dieser Ansicht?
  final bool keys, big;
  const TransportBar(this.l, {super.key, required this.keys, this.big = false});

  @override
  Widget build(BuildContext context) {
    final n = l.cue(l.playhead);
    final after = n == null ? null : cueAfter(l, n);
    final h = big ? 104.0 : 56.0;
    final btn = big ? 80.0 : 52.0;
    return Container(
      padding: EdgeInsets.symmetric(horizontal: 14, vertical: big ? 12 : 8),
      color: ScColors.bar,
      child: LayoutBuilder(
        builder: (_, box) => Row(children: [
          SizedBox(
              width: big ? (box.maxWidth * 0.23).clamp(210.0, 330.0) : 200,
              child: GoButton(l,
                  key: const Key('go'),
                  height: h,
                  hint: big || !keys ? (keys ? 'Leertaste' : 'per Maus') : '')),
          const SizedBox(width: 18),
          Expanded(
            child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  if (big)
                    Text.rich(
                        TextSpan(children: [
                          const TextSpan(
                              text: 'Als Nächstes',
                              style: TextStyle(color: ScColors.nextText)),
                          if (after != null)
                            TextSpan(
                                text: '   danach: ${cueTitle(after)}',
                                style:
                                    const TextStyle(color: ScColors.textDim)),
                        ]),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(fontSize: 14)),
                  Text(n == null ? 'Ende der Liste' : cueTitle(n),
                      key: const Key('nextName'),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                          fontSize: big ? 32 : 17,
                          height: 1.2,
                          fontWeight: FontWeight.w600,
                          color: n == null
                              ? ScColors.textDim
                              : ScColors.nextText)),
                  if (n != null) _nextSub(l, n, size: big ? 17 : 14),
                ]),
          ),
          const SizedBox(width: 12),
          TransportButtons(l, height: btn),
          // Abstand: „Alles aus“ soll man beim Stoppen nicht versehentlich treffen
          SizedBox(width: box.maxWidth > 1150 ? 40 : 20),
          PanicButton(l, key: const Key('panic'), height: btn),
        ]),
      ),
    );
  }
}

/// Schmale GO-Leiste am Handy unter allen Ansichten außer „GO“
class GoStrip extends StatelessWidget {
  final StageLink l;
  const GoStrip(this.l, {super.key});
  @override
  Widget build(BuildContext context) {
    final n = l.cue(l.playhead);
    return Container(
      color: ScColors.bg,
      padding: const EdgeInsets.fromLTRB(14, 8, 12, 8),
      child: Row(children: [
        Expanded(
          child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(n == null ? 'Ende der Liste' : cueTitle(n),
                    key: const Key('nextName'),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                        fontSize: 16,
                        fontWeight: FontWeight.w600,
                        color:
                            n == null ? ScColors.textDim : ScColors.nextText)),
                if (n != null) _nextSub(l, n, size: 13),
              ]),
        ),
        const SizedBox(width: 12),
        SizedBox(
            width: 132, child: GoButton(l, key: const Key('go'), height: 58)),
      ]),
    );
  }
}

/// Zeit eines laufenden Cues in Worten: „noch 0:05,3“, „seit 1:12“. Zehntel nur unter zehn Sekunden.
String runText(StageLink l, ActiveCue a) {
  final p = progress(l, a);
  String t(double s) => s < 10 ? fmtT(s) : fmtT(s).split(',').first;
  if (p.pre) return 'in ${t(p.total - p.el)}';
  return p.open ? 'seit ${t(p.el)}' : 'noch ${t(p.total - p.el)}';
}

/// Ein laufender Cue: Name, Restzeit, Fortschritt, einzeln anhalten oder ausblenden
class RunRow extends StatelessWidget {
  final StageLink l;
  final ActiveCue a;
  const RunRow(this.l, this.a, {super.key});

  /// schmaler als üblich, damit der Name Platz hat
  static Widget _small(
          {Key? key,
          required String tooltip,
          required Widget icon,
          VoidCallback? onPressed}) =>
      IconButton(
          key: key,
          tooltip: tooltip,
          icon: icon,
          padding: EdgeInsets.zero,
          visualDensity: VisualDensity.compact,
          constraints: const BoxConstraints(minWidth: 36, minHeight: 40),
          onPressed: onPressed);

  @override
  Widget build(BuildContext context) {
    final c = l.cue(a.id)!;
    final p = progress(l, a);
    final wait = a.hold || p.pre;
    final (col, text, bg) = wait
        ? (ScColors.warn, ScColors.warn, ScColors.warnBg)
        : (ScColors.active, ScColors.activeText, ScColors.activeBg);
    final on = l.connected && !l.standby;
    final canHold = p.pre || !const ['fade', 'scene'].contains(c['type']);
    final track = a.track;
    final file = l.mediaOf('${c['src'] ?? ''}');
    final pos = filePos(l, a);
    return Container(
      margin: const EdgeInsets.only(bottom: 8),
      decoration: BoxDecoration(
        color: bg,
        borderRadius: BorderRadius.circular(14),
      ),
      clipBehavior: Clip.antiAlias,
      child: Column(mainAxisSize: MainAxisSize.min, children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(14, 7, 8, 7),
          child: Row(children: [
            Text('${c['number']}  ', style: const TextStyle(fontSize: 16)),
            Expanded(
                child: Text(
                    track == null
                        ? cueName(c)
                        : '${cueName(c)} · ${track.$1} von ${track.$2}',
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(
                        fontSize: 16, fontWeight: FontWeight.w500))),
            const SizedBox(width: 8),
            Column(crossAxisAlignment: CrossAxisAlignment.end, children: [
              if (a.hold)
                Text('angehalten', style: TextStyle(fontSize: 11, color: text)),
              Text(runText(l, a),
                  style: ScText.number
                      .copyWith(color: text, fontSize: 18, height: 1.15)),
            ]),
            const SizedBox(width: 4),
            _small(
                key: Key('hold:${a.id}'),
                tooltip: a.hold ? 'Weiter' : 'Anhalten',
                icon: Icon(a.hold ? Icons.play_arrow : Icons.pause, size: 22),
                onPressed: on && canHold ? () => l.pause(a.id) : null),
            const SizedBox(width: 2),
            IconButton(
                key: Key('out:${a.id}'),
                tooltip: 'Ausblenden',
                style: IconButton.styleFrom(
                    backgroundColor:
                        ScColors.textPrimary.withValues(alpha: 0.1),
                    foregroundColor: ScColors.textPrimary,
                    fixedSize: const Size.square(44)),
                icon: const Icon(Icons.stop, size: 24),
                onPressed: on ? () => l.send('/show/stop', [a.id, 0.5]) : null),
          ]),
        ),
        // eigene Zeile, damit der Name daneben lesbar bleibt
        if (track != null || loopsOn(c))
          Row(mainAxisAlignment: MainAxisAlignment.end, children: [
            if (track != null) ...[
              _small(
                  key: Key('trackPrev:${a.id}'),
                  tooltip: 'Voriger Titel',
                  icon: const Icon(Icons.skip_previous, size: 20),
                  onPressed:
                      on ? () => l.send('/show/track', [a.id, -1]) : null),
              _small(
                  key: Key('trackNext:${a.id}'),
                  tooltip: 'Nächster Titel',
                  icon: const Icon(Icons.skip_next, size: 20),
                  onPressed:
                      on ? () => l.send('/show/track', [a.id, 1]) : null),
            ],
            if (loopsOn(c))
              _small(
                  key: Key('devamp:${a.id}'),
                  tooltip: 'Schleife zu Ende spielen und verlassen',
                  icon: const Icon(Icons.redo, size: 20),
                  onPressed: on
                      ? () => l.send('/show/devamp', [
                            a.id,
                            // ohne Abschnitte wiederholt sich die ganze Datei
                            if (!slicesOf(c).any((x) => x.$2 < 0 || x.$2 > 1)) 1
                          ])
                      : null),
            const SizedBox(width: 8),
          ]),
        if (pos != null && file != null && file.sec > 0 && !p.pre)
          _SeekBar(
              key: Key('seek:${a.id}'),
              at: pos / file.sec,
              color: col,
              onSeek: on
                  ? (x) => l.send('/show/seek',
                      [a.id, (x * file.sec * 1000).roundToDouble() / 1000])
                  : null)
        else
          LinearProgressIndicator(
              value: p.open ? 1 : p.frac,
              minHeight: 4,
              color: col,
              backgroundColor: Colors.transparent),
      ]),
    );
  }
}

/// Stelle in der Datei; antippen oder ziehen springt (beim Loslassen)
class _SeekBar extends StatefulWidget {
  final double at;
  final Color color;
  final ValueChanged<double>? onSeek;
  const _SeekBar(
      {super.key, required this.at, required this.color, this.onSeek});
  @override
  State<_SeekBar> createState() => _SeekBarState();
}

class _SeekBarState extends State<_SeekBar> {
  double? _to;
  @override
  Widget build(BuildContext context) => LayoutBuilder(builder: (_, box) {
        double f(Offset p) => (p.dx / box.maxWidth).clamp(0.0, 1.0).toDouble();
        final f0 = widget.onSeek;
        return Tooltip(
          message: 'Stelle in der Datei – antippen zum Springen',
          waitDuration: const Duration(seconds: 1),
          child: GestureDetector(
            behavior: HitTestBehavior.opaque,
            onTapUp: f0 == null ? null : (d) => f0(f(d.localPosition)),
            onHorizontalDragUpdate: f0 == null
                ? null
                : (d) => setState(() => _to = f(d.localPosition)),
            onHorizontalDragEnd: f0 == null
                ? null
                : (_) {
                    final to = _to;
                    setState(() => _to = null);
                    if (to != null) f0(to);
                  },
            child: Container(
              height: 16,
              alignment: Alignment.bottomLeft,
              child: LinearProgressIndicator(
                  value: (_to ?? widget.at).clamp(0.0, 1.0).toDouble(),
                  minHeight: 6,
                  color: widget.color,
                  backgroundColor: Colors.black26),
            ),
          ),
        );
      });
}

/// Nachlauf: der nächste Cue wartet auf seinen Einsatz
class PostRow extends StatelessWidget {
  final StageLink l;
  final PostWait p;
  const PostRow(this.l, this.p, {super.key});
  @override
  Widget build(BuildContext context) {
    final c = l.cue(p.id);
    if (c == null) return const SizedBox.shrink();
    final rest = p.of -
        p.el -
        DateTime.now().difference(l.stateAt).inMilliseconds / 1000;
    return Padding(
      padding: const EdgeInsets.fromLTRB(10, 2, 10, 6),
      child: Row(children: [
        const Icon(Icons.hourglass_empty, size: 16, color: ScColors.warn),
        const SizedBox(width: 8),
        Expanded(
            child: Text('nach ${cueTitle(c)}',
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(color: ScColors.textSecondary))),
        Text('weiter in ${fmtT(rest)}',
            style: ScText.numberSmall.copyWith(color: ScColors.warn)),
      ]),
    );
  }
}
