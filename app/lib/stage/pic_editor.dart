// Lage eines Bildes auf der Leinwand: ziehen, an der Ecke größer und kleiner, rastet an Mitte und Rändern ein.
import 'dart:math' as math;

import 'package:flutter/gestures.dart';
import 'package:material_ui/material_ui.dart';

import '../showcontrol/ui/design_system/sc_colors.dart';
import 'cue_text.dart';
import 'media.dart';
import 'stage_link.dart';
import 'video.dart';

class PicEditor extends StatefulWidget {
  final StageLink l;
  final Map<String, dynamic> c;
  const PicEditor(this.l, this.c, {super.key});
  @override
  State<PicEditor> createState() => _PicEditorState();
}

class _PicEditorState extends State<PicEditor> {
  /// Werte während des Ziehens
  Map<String, double> _now = {};
  bool _scaling = false;
  Offset _from = Offset.zero;
  DateTime _sent = DateTime(0);

  StageLink get l => widget.l;
  Map<String, dynamic> get c => widget.c;
  String get id => '${c['id']}';
  double _v(String k) => _now[k] ?? picOf(c, k);

  @override
  void didUpdateWidget(PicEditor old) {
    super.didUpdateWidget(old);
    if (old.c['id'] != c['id'] || '${old.c['pic']}' != '${c['pic']}') _now = {};
  }

  void _put(Map<String, double> v) {
    setState(() => _now = {..._now, ...v});
    final t = DateTime.now();
    if (l.activeOf(id) != null && t.difference(_sent).inMilliseconds > 66) {
      _sent = t;
      l.picLive(id, _now);
    }
  }

  void _done() {
    if (_now.isEmpty) return;
    final v = {
      for (final e in _now.entries)
        e.key: (e.value * 10000).roundToDouble() / 10000
    };
    l.setCue(id, {'pic': picWith(c['pic'] as Map?, v)});
  }

  /// nahe an Mitte oder Rand der Leinwand: dorthin. [half] = halbe Bildgröße in Teilen der Leinwand
  static double _snap(double x, double half, double near) {
    for (final p in [0.0, half - 0.5, 0.5 - half]) {
      if ((x - p).abs() < near) return p;
    }
    return x;
  }

  @override
  Widget build(BuildContext context) {
    final s = l.stageOf(c);
    final kind = picKind(c['src']);
    final m = l.mediaOf('${c['src']}');
    final style = (c['style'] as Map?) ?? const {};
    final size = switch (kind) {
      'color' => (s.w, s.h),
      // so breit wie die Textspalte; die Höhe schätzt die Zahl der Zeilen
      'text' => (
          s.w * num0(style['width'], 0.9),
          s.h *
              num0(style['size'], 0.1) *
              num0(style['line'], 1.2) *
              ('${c['text'] ?? ''}'.split('\n').length + 0.3)
        ),
      _ => picSize(m?.pic?.w ?? 1920, m?.pic?.h ?? 1080, '${c['fit'] ?? ''}',
          cropOf(c), s),
    };
    return LayoutBuilder(builder: (_, box) {
      // Rand, damit man Bilder außerhalb der Leinwand noch greifen kann
      const rim = 22.0;
      final w = math.min(box.maxWidth - 2 * rim, 320 * s.w / s.h);
      final k = w / s.w, h = s.h * k;
      final bw = size.$1 * k * _v('scale'), bh = size.$2 * k * _v('scale');
      final cx = rim + w * (0.5 + _v('x')), cy = rim + h * (0.5 + _v('y'));
      final turn = _v('rot') * math.pi / 180;
      Offset local(Offset p) {
        final d = p - Offset(cx, cy);
        return Offset(d.dx * math.cos(turn) + d.dy * math.sin(turn),
            d.dy * math.cos(turn) - d.dx * math.sin(turn));
      }

      return GestureDetector(
        key: const Key('picArea'),
        behavior: HitTestBehavior.opaque,
        dragStartBehavior: DragStartBehavior.down,
        onPanStart: (d) {
          final p = local(d.localPosition);
          _scaling = (p.dx.abs() - bw / 2).abs() < 18 &&
              (p.dy.abs() - bh / 2).abs() < 18;
          _from = d.localPosition - Offset(cx, cy);
        },
        onPanUpdate: (d) {
          if (_scaling) {
            final r = (d.localPosition - Offset(cx, cy)).distance;
            final full =
                math.sqrt(math.pow(size.$1 * k, 2) + math.pow(size.$2 * k, 2)) /
                    2;
            var f = (r / full).clamp(0.02, 20.0).toDouble();
            if ((f - 1).abs() < 0.02) f = 1;
            _put({'scale': f});
          } else {
            final p = d.localPosition - _from;
            final flat = _v('rot') == 0;
            _put({
              'x':
                  _snap((p.dx - rim) / w - 0.5, flat ? bw / w / 2 : 0.5, 6 / w),
              'y':
                  _snap((p.dy - rim) / h - 0.5, flat ? bh / h / 2 : 0.5, 6 / h),
            });
          }
        },
        onPanEnd: (_) => _done(),
        onDoubleTap: () => l.setCue(id, {
          'pic':
              picWith(c['pic'] as Map?, {'x': 0, 'y': 0, 'scale': 1, 'rot': 0})
        }),
        child: SizedBox(
          height: h + 2 * rim,
          child: ClipRect(
            child: Stack(children: [
              Positioned(
                left: rim,
                top: rim,
                width: w,
                height: h,
                child: DecoratedBox(
                    decoration: BoxDecoration(
                        color: Colors.black,
                        border: Border.all(color: ScColors.divider))),
              ),
              Positioned(
                left: cx - bw / 2,
                top: cy - bh / 2,
                width: math.max(bw, 1),
                height: math.max(bh, 1),
                child: Transform.rotate(
                  angle: turn,
                  child: Container(
                    clipBehavior: Clip.hardEdge,
                    foregroundDecoration: BoxDecoration(
                        border: Border.all(color: ScColors.textPrimary)),
                    decoration: const BoxDecoration(),
                    child: Opacity(
                        opacity: _v('opacity').clamp(0.15, 1.0).toDouble(),
                        child: _content(kind, m, style, k * _v('scale'), s)),
                  ),
                ),
              ),
              for (final (dx, dy) in const [(-1, -1), (1, -1), (-1, 1), (1, 1)])
                _corner(cx, cy, dx * bw / 2, dy * bh / 2, turn),
              // Leinwand über dem Bild andeuten, wenn es sie ganz verdeckt
              Positioned(
                left: rim,
                top: rim,
                width: w,
                height: h,
                child: IgnorePointer(
                  child: DecoratedBox(
                      decoration: BoxDecoration(
                          border: Border.all(
                              color: ScColors.textSecondary
                                  .withValues(alpha: 0.5)))),
                ),
              ),
            ]),
          ),
        ),
      );
    });
  }

  Widget _corner(double cx, double cy, double dx, double dy, double turn) {
    final x = cx + dx * math.cos(turn) - dy * math.sin(turn);
    final y = cy + dx * math.sin(turn) + dy * math.cos(turn);
    return Positioned(
        left: x - 5,
        top: y - 5,
        child: IgnorePointer(
            child: Container(
                width: 10,
                height: 10,
                decoration: BoxDecoration(
                    color: ScColors.textPrimary,
                    border: Border.all(color: Colors.black)))));
  }

  Widget _content(String kind, MediaFile? m, Map style, double k, PicStage s) {
    switch (kind) {
      case 'color':
        return ColoredBox(
            color: parseColor('${c['src']}'.replaceFirst('color:', '')) ??
                Colors.black);
      case 'text':
        final px = s.h * num0(style['size'], 0.1) * k;
        return ColoredBox(
          color: parseColor(style['back']) ?? Colors.transparent,
          child: OverflowBox(
            maxHeight: double.infinity,
            child: Text('${c['text'] ?? ''}',
                textScaler: TextScaler.noScaling,
                textAlign: switch (style['align']) {
                  'left' => TextAlign.left,
                  'right' => TextAlign.right,
                  _ => TextAlign.center
                },
                style: TextStyle(
                    fontFamily: '${style['font'] ?? ''}',
                    fontSize: px,
                    height: num0(style['line'], 1.2),
                    color: parseColor(style['color']) ?? Colors.white,
                    fontWeight: style['bold'] == true ? FontWeight.bold : null,
                    fontStyle:
                        style['italic'] == true ? FontStyle.italic : null)),
          ),
        );
      case 'file' when m?.pic != null:
        final crop = cropOf(c);
        final fx = 1 - crop[0] - crop[2], fy = 1 - crop[1] - crop[3];
        return LayoutBuilder(builder: (_, b) {
          final w = b.maxWidth / math.max(fx, 0.01);
          final h = b.maxHeight / math.max(fy, 0.01);
          return Stack(clipBehavior: Clip.hardEdge, children: [
            Positioned(
                left: -crop[0] * w,
                top: -crop[1] * h,
                width: w,
                height: h,
                child: MediaThumb(l, m!,
                    at: isMovie(m) ? num0(c['start']) : null)),
          ]);
        });
    }
    return ColoredBox(
        color: ScColors.surface2,
        child: Center(
            child: Icon(
                kind == 'cam'
                    ? Icons.videocam_outlined
                    : kind == 'url'
                        ? Icons.cast
                        : Icons.movie_outlined,
                color: ScColors.textDim)));
  }
}

/// kleines Bild einer Datei; fehlt es, nur ein Zeichen
class MediaThumb extends StatelessWidget {
  final StageLink l;
  final MediaFile m;
  final double? at;
  final BoxFit fit;
  const MediaThumb(this.l, this.m,
      {super.key, this.at, this.fit = BoxFit.fill});
  @override
  Widget build(BuildContext context) => m.busy && m.pic == null
      ? const ColoredBox(color: ScColors.surface2)
      : Image.network('${l.thumbUri(m, at)}',
          fit: fit,
          gaplessPlayback: true,
          errorBuilder: (_, __, ___) => const ColoredBox(
              color: ScColors.surface2,
              child: Icon(Icons.movie_outlined,
                  size: 18, color: ScColors.textDim)));
}
