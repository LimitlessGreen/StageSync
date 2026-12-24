// Fahren: GO-Knopf, Transportleiste (am Bedienplatz in jeder Ansicht unten), laufende Cues, Alles aus.
import 'package:flutter/gestures.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../showcontrol/ui/design_system/sc_colors.dart';
import '../showcontrol/ui/design_system/sc_typography.dart';
import 'cue_text.dart';
import 'stage_link.dart';

/// GO. Löst beim Drücken aus, nicht erst beim Loslassen – sonst kommt der Einsatz je nach Finger später.
class GoButton extends StatelessWidget {
  final StageLink l;
  final double height;
  final String hint;
  const GoButton(this.l, {super.key, required this.height, this.hint = ''});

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
              borderRadius: BorderRadius.circular(12),
            ),
            child: ExcludeSemantics(
              child: Column(mainAxisSize: MainAxisSize.min, children: [
                Text('GO',
                    style: TextStyle(
                        fontSize: height > 90 ? 44 : 28,
                        height: 1.05,
                        fontWeight: FontWeight.w900,
                        letterSpacing: 3,
                        color: on ? Colors.black : ScColors.textDisabled)),
                if (!on || hint.isNotEmpty)
                  Text(on ? hint : why,
                      style: TextStyle(
                          fontSize: 11,
                          fontWeight: FontWeight.w600,
                          color:
                              on ? const Color(0xFF0B3A20) : ScColors.textDim)),
              ]),
            ),
          ),
        ),
      ),
    );
  }
}

/// „Alles aus“ fragt nach – es nimmt auch die Szene weg. Am Bedienplatz geht es ohne Frage mit zweimal Esc.
Future<void> askPanic(BuildContext context, StageLink l) async {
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
            style: FilledButton.styleFrom(
                backgroundColor: ScColors.error, foregroundColor: Colors.black),
            onPressed: () => Navigator.pop(c, true),
            child: const Text('Alles aus')),
      ],
    ),
  );
  if (ok == true) l.send('/show/panic');
}

enum _Look { plain, hold, panic }

/// Knopf der Transportleiste: groß genug für schnelles Treffen, Zeichen und Wort
class _TBtn extends StatelessWidget {
  final IconData icon;
  final String label, tip;
  final VoidCallback? onTap;
  final _Look look;
  static const height = 56.0;
  const _TBtn(this.icon, this.label,
      {super.key, this.onTap, this.tip = '', this.look = _Look.plain});
  @override
  Widget build(BuildContext context) {
    final fg = switch (look) {
      _Look.plain => ScColors.textPrimary,
      _Look.hold => Colors.black,
      _Look.panic => ScColors.error
    };
    final btn = Material(
      color: switch (look) {
        _Look.plain => ScColors.surface2,
        _Look.hold => ScColors.warn,
        _Look.panic => ScColors.errorBg
      },
      shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(10),
          side: BorderSide(
              color: look == _Look.panic ? ScColors.error : ScColors.divider)),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: onTap,
        canRequestFocus: false,
        child: Container(
          height: height,
          constraints: const BoxConstraints(minWidth: 48),
          padding: EdgeInsets.symmetric(horizontal: label.isEmpty ? 0 : 10),
          child: Opacity(
            opacity: onTap == null ? 0.4 : 1,
            child:
                Column(mainAxisAlignment: MainAxisAlignment.center, children: [
              Icon(icon, size: 22, color: fg),
              if (label.isNotEmpty)
                Text(label,
                    maxLines: 1,
                    style: TextStyle(
                        fontSize: 12, fontWeight: FontWeight.w600, color: fg)),
            ]),
          ),
        ),
      ),
    );
    return tip.isEmpty ? btn : Tooltip(message: tip, child: btn);
  }
}

/// Zeiger ↑↓, Pause, Stopp, Alles aus. [expand]: Knöpfe füllen die Breite (Handy)
class TransportButtons extends StatelessWidget {
  final StageLink l;
  final bool expand;
  const TransportButtons(this.l, {super.key, this.expand = false});

  @override
  Widget build(BuildContext context) {
    final on = l.connected && !l.standby;
    final held = l.allHeld;
    Widget fit(Widget w) =>
        expand ? Expanded(child: w) : SizedBox(width: 84, child: w);
    return Row(
        mainAxisSize: expand ? MainAxisSize.max : MainAxisSize.min,
        children: [
          _TBtn(Icons.keyboard_arrow_up, '',
              key: const Key('prev'),
              tip: 'Zeiger zurück',
              onTap: on ? () => l.send('/show/prev') : null),
          const SizedBox(width: 4),
          _TBtn(Icons.keyboard_arrow_down, '',
              key: const Key('next'),
              tip: 'Zeiger vor',
              onTap: on ? () => l.send('/show/next') : null),
          const SizedBox(width: 12),
          fit(_TBtn(held ? Icons.play_arrow : Icons.pause,
              held ? 'Weiter' : 'Anhalten',
              key: const Key('pause'),
              tip: held
                  ? 'Angehaltene Cues weiterlaufen lassen'
                  : 'Laufende Cues anhalten; weiter geht es an derselben Stelle',
              look: held ? _Look.hold : _Look.plain,
              onTap: on && l.active.isNotEmpty ? l.pause : null)),
          const SizedBox(width: 6),
          fit(_TBtn(Icons.stop, 'Stopp',
              key: const Key('stop'),
              tip: 'Alle Cues ausblenden, die Szene bleibt stehen',
              onTap: on ? () => l.send('/show/stop') : null)),
          SizedBox(width: expand ? 6 : 20),
          fit(_TBtn(Icons.power_settings_new, 'Alles aus',
              key: const Key('panic'),
              tip: 'Cues, Abläufe und Szene ausblenden',
              look: _Look.panic,
              onTap: on ? () => askPanic(context, l) : null)),
        ]);
  }
}

/// Transportleiste am Bedienplatz: steht in jeder Ansicht unten, GO immer an derselben Stelle.
class TransportBar extends StatelessWidget {
  final StageLink l;

  /// gelten Leertaste und Esc in dieser Ansicht?
  final bool keys;
  const TransportBar(this.l, {super.key, required this.keys});

  @override
  Widget build(BuildContext context) {
    final n = l.cue(l.playhead);
    final bad = n == null ? null : l.problemOf('${n['id']}');
    final notes = '${n?['notes'] ?? ''}';
    return Container(
      padding: const EdgeInsets.all(8),
      decoration: const BoxDecoration(
          color: ScColors.surface,
          border: Border(top: BorderSide(color: ScColors.divider))),
      child: Row(children: [
        SizedBox(
            width: 210,
            child: GoButton(l,
                key: const Key('go'),
                height: 64,
                hint: keys ? 'Leertaste' : 'per Maus')),
        const SizedBox(width: 16),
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
                        fontSize: 20,
                        fontWeight: FontWeight.w700,
                        color: n == null ? ScColors.textDim : ScColors.next)),
                if (n != null)
                  Text(bad?.text ?? (notes.isNotEmpty ? notes : cueInfo(l, n)),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                          color: bad == null
                              ? ScColors.textSecondary
                              : bad.isErr
                                  ? ScColors.error
                                  : ScColors.warn)),
              ]),
        ),
        const SizedBox(width: 12),
        TransportButtons(l),
      ]),
    );
  }
}

/// Ein laufender Cue: Name, Restzeit, Fortschritt, einzeln anhalten oder ausblenden
class RunRow extends StatelessWidget {
  final StageLink l;
  final ActiveCue a;
  const RunRow(this.l, this.a, {super.key});

  /// schmaler als üblich, damit bei einer Playlist alle Knöpfe neben den Namen passen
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
    final (col, bg, state) = a.hold
        ? (ScColors.warn, ScColors.warnBg, 'angehalten')
        : p.pre
            ? (ScColors.warn, ScColors.warnBg, 'startet in')
            : (
                ScColors.active,
                ScColors.activeBg,
                p.open ? 'läuft seit' : 'noch'
              );
    final on = l.connected && !l.standby;
    final canHold = p.pre || !const ['fade', 'scene'].contains(c['type']);
    final track = a.track;
    final file = l.mediaOf('${c['src'] ?? ''}');
    final pos = filePos(l, a);
    return Container(
      margin: const EdgeInsets.only(bottom: 6),
      decoration: BoxDecoration(
        color: bg,
        border: Border.all(color: col.withValues(alpha: 0.35)),
        borderRadius: BorderRadius.circular(8),
      ),
      clipBehavior: Clip.antiAlias,
      child: Column(mainAxisSize: MainAxisSize.min, children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(10, 4, 2, 4),
          child: Row(children: [
            CueIcon(typeOf(c), size: 16),
            const SizedBox(width: 8),
            Text('${c['number']}  ',
                style: const TextStyle(fontWeight: FontWeight.w700)),
            Expanded(
                child: Text(
                    track == null
                        ? cueName(c)
                        : '${cueName(c)} · ${track.$1} von ${track.$2}',
                    overflow: TextOverflow.ellipsis)),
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
            Column(crossAxisAlignment: CrossAxisAlignment.end, children: [
              Text(state, style: TextStyle(fontSize: 10, color: col)),
              Text(timeText(l, a),
                  style: ScText.number.copyWith(color: col, height: 1.1)),
            ]),
            _small(
                key: Key('hold:${a.id}'),
                tooltip: a.hold ? 'Weiter' : 'Anhalten',
                icon: Icon(a.hold ? Icons.play_arrow : Icons.pause, size: 20),
                onPressed: on && canHold ? () => l.pause(a.id) : null),
            _small(
                tooltip: 'Ausblenden',
                icon: const Icon(Icons.close, size: 20),
                onPressed: on ? () => l.send('/show/stop', [a.id, 0.5]) : null),
          ]),
        ),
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
              value: p.open ? 0 : p.frac,
              minHeight: 3,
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
