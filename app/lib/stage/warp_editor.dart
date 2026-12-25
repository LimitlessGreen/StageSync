// Einen Ausgang ausrichten: Ecken und Gitterpunkte ziehen, Ausschnitt der Leinwand, Überlappung, Masken.
import 'dart:async';
import 'dart:convert';

import 'package:flutter/gestures.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../showcontrol/ui/design_system/sc_colors.dart';
import 'cue_text.dart';
import 'fields.dart';
import 'stage_link.dart';
import 'video_screen.dart';

typedef Pt = (double, double);

List<Pt> _pts(Object? v) => [
      for (final p in (v as List?) ?? const [])
        if (p is List && p.length >= 2) (num0(p[0]), num0(p[1]))
    ];
List<List<double>> _json(List<Pt> v) => [
      for (final p in v)
        [(p.$1 * 1e5).roundToDouble() / 1e5, (p.$2 * 1e5).roundToDouble() / 1e5]
    ];

/// gerades Gitter
List<Pt> flatGrid(int cols, int rows) => [
      for (var r = 0; r < rows; r++)
        for (var c = 0; c < cols; c++) (c / (cols - 1), r / (rows - 1))
    ];

/// Gitter mit mehr oder weniger Punkten, das ungefähr dieselbe Form behält
List<Pt> regrid(List<Pt> g, int cols, int rows, int nc, int nr) {
  Pt at(double u, double v) {
    final x = u * (cols - 1), y = v * (rows - 1);
    final i = x.floor().clamp(0, cols - 2), j = y.floor().clamp(0, rows - 2);
    final fx = x - i, fy = y - j;
    Pt mix(Pt a, Pt b, double k) =>
        (a.$1 + (b.$1 - a.$1) * k, a.$2 + (b.$2 - a.$2) * k);
    return mix(mix(g[j * cols + i], g[j * cols + i + 1], fx),
        mix(g[(j + 1) * cols + i], g[(j + 1) * cols + i + 1], fx), fy);
  }

  return [for (final p in flatGrid(nc, nr)) at(p.$1, p.$2)];
}

class WarpScreen extends StatefulWidget {
  final StageLink l;
  final String id;

  /// Testbild beim Verlassen anlassen, weil es vorher schon an war
  final bool keep;
  const WarpScreen(this.l, this.id, {super.key, this.keep = false});
  @override
  State<WarpScreen> createState() => _WarpScreenState();
}

class _WarpScreenState extends State<WarpScreen> {
  StageLink get l => widget.l;
  final _focus = FocusNode();

  /// was gezogen wird: -1 = Gitter, sonst Nummer der Maske
  int _mask = -1;

  /// gewählter Punkt
  int _sel = 0;

  /// Punkte während des Ziehens; der Server antwortet verzögert
  List<Pt>? _now;
  Timer? _settle;
  DateTime _sent = DateTime(0);

  Map<String, dynamic>? get _o =>
      l.outputs.where((o) => o['id'] == widget.id).firstOrNull;

  int _cols(Map o) => num0(o['cols'], 2).toInt();
  int _rows(Map o) => num0(o['rows'], 2).toInt();
  List<Map<String, dynamic>> _masks(Map o) => [
        for (final m in (o['masks'] as List?) ?? const [])
          Map<String, dynamic>.of(m as Map<String, dynamic>)
      ];

  List<Pt> _points(Map o) {
    if (_now != null) return _now!;
    if (_mask >= 0) {
      final m = _masks(o);
      return _mask < m.length ? _pts(m[_mask]['pts']) : const [];
    }
    final g = _pts(o['grid']);
    return g.length == _cols(o) * _rows(o) ? g : flatGrid(_cols(o), _rows(o));
  }

  void _set(Map<String, Object?> v) => changeOutput(l, widget.id, v);

  void _put(List<Pt> v, {bool done = false}) {
    final o = _o;
    if (o == null) return;
    setState(() => _now = v);
    final t = DateTime.now();
    if (done || t.difference(_sent).inMilliseconds > 90) {
      _sent = t;
      if (_mask < 0) {
        _set({'grid': _json(v)});
      } else {
        final m = _masks(o);
        if (_mask < m.length) m[_mask]['pts'] = _json(v);
        _set({'masks': m});
      }
    }
    if (done) {
      _settle?.cancel();
      _settle = Timer(const Duration(milliseconds: 500), () {
        if (mounted) setState(() => _now = null);
      });
    }
  }

  void _pick(int mask) => setState(() {
        _mask = mask;
        _sel = 0;
        _now = null;
      });

  @override
  void initState() {
    super.initState();
    l.send('/video/test', [1, '${_o?['stage'] ?? ''}']);
    _test = true;
  }

  bool _test = false;

  @override
  void dispose() {
    _settle?.cancel();
    _focus.dispose();
    if (_test || widget.keep) l.send('/video/test', [widget.keep ? 1 : 0, '']);
    super.dispose();
  }

  /// Größe des Ausgangs in Bildpunkten, soweit bekannt
  Size _size(Map o) {
    for (final p in l.players) {
      if ('${o['host']}'.isNotEmpty && p['name'] != o['host']) continue;
      final s = ((p['screens'] as List?) ?? const []);
      final hit = s.where((x) => x['id'] == o['screen']).firstOrNull ??
          (s.isEmpty ? null : s.first);
      if (hit != null) return Size(num0(hit['w'], 1920), num0(hit['h'], 1080));
    }
    return const Size(1920, 1080);
  }

  KeyEventResult _key(FocusNode n, KeyEvent e) {
    final o = _o;
    if (e is KeyUpEvent || o == null || !l.canEdit) {
      return KeyEventResult.ignored;
    }
    final v = [..._points(o)];
    if (_sel >= v.length) return KeyEventResult.ignored;
    final k = e.logicalKey;
    if (k == LogicalKeyboardKey.keyN || k == LogicalKeyboardKey.keyP) {
      setState(() =>
          _sel = (_sel + (k == LogicalKeyboardKey.keyN ? 1 : -1)) % v.length);
      return KeyEventResult.handled;
    }
    final d = {
      LogicalKeyboardKey.arrowLeft: (-1, 0),
      LogicalKeyboardKey.arrowRight: (1, 0),
      LogicalKeyboardKey.arrowUp: (0, -1),
      LogicalKeyboardKey.arrowDown: (0, 1),
    }[k];
    if (d == null) return KeyEventResult.ignored;
    final s = _size(o);
    final step = HardwareKeyboard.instance.isShiftPressed ? 10 : 1;
    v[_sel] = (
      v[_sel].$1 + d.$1 * step / s.width,
      v[_sel].$2 + d.$2 * step / s.height
    );
    _put(v, done: true);
    return KeyEventResult.handled;
  }

  // -------------------------------------------------------------- Formular
  Widget _num(String label, double v, ValueChanged<double> f,
          {double k = 100, Key? key}) =>
      StageRow(
          label,
          StageField(
              key: key,
              value: numText(v * k),
              number: true,
              onCommit: (t) {
                final x = double.tryParse(
                    t.trim().replaceAll(',', '.').replaceAll('−', '-'));
                if (x != null) f(x / k);
              }));

  List<double> _four(Object? v, List<double> def) => [
        for (var i = 0; i < 4; i++)
          num0(v is List && i < v.length ? v[i] : null, def[i])
      ];

  List<Widget> _form(Map<String, dynamic> o) {
    final src = _four(o['src'], const [0, 0, 1, 1]);
    final edge = _four(o['edge'], const [0, 0, 0, 0]);
    final masks = _masks(o);
    void grid(int c, int r) {
      _pick(-1);
      _set({
        'cols': c,
        'rows': r,
        'grid': _json(regrid(_points(o), _cols(o), _rows(o), c, r))
      });
    }

    List<double> put(List<double> v, int i, double x) => [...v]..[i] = x;
    return [
      const StageHead('Form'),
      StageRow(
          'Punkte',
          StageSelect(
              key: const Key('gridSize'),
              value: '${_cols(o)}x${_rows(o)}',
              options: const [
                ('2x2', 'nur die Ecken'),
                ('3x3', '3 × 3'),
                ('4x4', '4 × 4'),
                ('5x5', '5 × 5'),
                ('9x2', '9 × 2 (Rundhorizont)'),
                ('9x5', '9 × 5'),
              ],
              onChanged: (v) {
                final p = v.split('x').map(int.parse).toList();
                grid(p[0], p[1]);
              })),
      Wrap(spacing: 8, children: [
        TextButton(
            key: const Key('gridReset'),
            onPressed: () {
              _pick(-1);
              _set({'grid': _json(flatGrid(_cols(o), _rows(o)))});
            },
            child: const Text('Zurücksetzen')),
      ]),
      const StageNote(
          'Punkte ziehen oder antippen und mit den Pfeiltasten schieben: ein Bildpunkt, mit Umschalt zehn. N und P wechseln den Punkt.'),
      StageRow(
          'Drehen',
          StageSelect(
              value: '${num0(o['turn']).toInt()}',
              options: const [
                ('0', 'nicht'),
                ('90', '90°'),
                ('180', '180° (hängender Beamer)'),
                ('270', '270°')
              ],
              onChanged: (v) => _set({'turn': int.parse(v)}))),
      CheckboxListTile(
          key: const Key('flip'),
          contentPadding: EdgeInsets.zero,
          dense: true,
          controlAffinity: ListTileControlAffinity.leading,
          title: const Text('spiegeln (Rückprojektion)'),
          value: o['flip'] == true,
          onChanged: (v) => _set({'flip': v == true})),
      const StageHead('Ausschnitt der Leinwand (%)'),
      for (final (i, n)
          in const ['ab links', 'ab oben', 'Breite', 'Höhe'].indexed)
        _num(n, src[i], (x) => _set({'src': put(src, i, x)}),
            key: Key('src:$i')),
      const StageHead('Überlappung (%)'),
      for (final (i, n) in const ['links', 'oben', 'rechts', 'unten'].indexed)
        _num(n, edge[i], (x) => _set({'edge': put(edge, i, x)}),
            key: Key('edge:$i')),
      _num('Verlauf', num0(o['edgeGamma'], 2.2), (x) => _set({'edgeGamma': x}),
          k: 1),
      const StageNote(
          'Anteil des Ausschnitts, den auch der Nachbar zeigt. Ist die Naht heller als der Rest, den Verlauf kleiner stellen, ist sie dunkler, größer.'),
      const StageHead('Helligkeit'),
      _num('Helligkeit (%)', num0(o['bright'], 1), (x) => _set({'bright': x})),
      _num('Gamma', num0(o['gamma'], 1), (x) => _set({'gamma': x}), k: 1),
      StageHead('Masken',
          action: TextButton.icon(
              key: const Key('maskAdd'),
              onPressed: () {
                _set({
                  'masks': [
                    ...masks,
                    {
                      'pts': [
                        [.3, .3],
                        [.7, .3],
                        [.7, .7],
                        [.3, .7]
                      ],
                      'keep': false,
                      'soft': 0
                    }
                  ]
                });
                _pick(masks.length);
              },
              icon: const Icon(Icons.add, size: 16),
              label: const Text('Maske'))),
      if (masks.isEmpty)
        const StageNote('Verdecken, was neben der Leinwand landet.'),
      for (final (i, m) in masks.indexed)
        Container(
          color: _mask == i ? ScColors.selected : null,
          padding: const EdgeInsets.symmetric(horizontal: 6),
          child: Column(children: [
            Row(children: [
              Expanded(
                  child: TextButton(
                      key: Key('mask:$i'),
                      onPressed: () => _pick(_mask == i ? -1 : i),
                      child: Align(
                          alignment: Alignment.centerLeft,
                          child: Text('Maske ${i + 1}')))),
              IconButton(
                  tooltip: 'Maske löschen',
                  icon: const Icon(Icons.delete_outline, size: 18),
                  onPressed: () {
                    _pick(-1);
                    _set({
                      'masks': [...masks]..removeAt(i)
                    });
                  }),
            ]),
            if (_mask == i) ...[
              StageSelect(
                  key: Key('mask:$i:keep'),
                  value: m['keep'] == true ? 'keep' : '',
                  options: const [
                    ('', 'innen schwarz'),
                    ('keep', 'nur innen Bild')
                  ],
                  onChanged: (v) => _set({
                        'masks': [...masks]..[i] = {...m, 'keep': v == 'keep'}
                      })),
              _num(
                  'Weicher Rand (%)',
                  num0(m['soft']),
                  (x) => _set({
                        'masks': [...masks]..[i] = {...m, 'soft': x}
                      })),
              Wrap(spacing: 8, children: [
                TextButton(
                    key: const Key('ptAdd'),
                    onPressed: () {
                      final v = [..._points(o)];
                      final a = v[_sel % v.length],
                          b = v[(_sel + 1) % v.length];
                      v.insert(_sel % v.length + 1,
                          ((a.$1 + b.$1) / 2, (a.$2 + b.$2) / 2));
                      _put(v, done: true);
                      setState(() => _sel++);
                    },
                    child: const Text('Punkt dazu')),
                TextButton(
                    onPressed: _points(o).length > 3
                        ? () {
                            final v = [..._points(o)]..removeAt(_sel);
                            setState(() => _sel = 0);
                            _put(v, done: true);
                          }
                        : null,
                    child: const Text('Punkt weg')),
              ]),
            ],
          ]),
        ),
    ];
  }

  // -------------------------------------------------------------- Fläche
  Widget _area(Map<String, dynamic> o) {
    final s = _size(o);
    final pts = _points(o);
    return LayoutBuilder(builder: (_, box) {
      const rim = 26.0;
      final fit = applyBoxFit(BoxFit.contain, s,
              Size(box.maxWidth - 2 * rim, box.maxHeight - 2 * rim))
          .destination;
      final at = Offset(
          (box.maxWidth - fit.width) / 2, (box.maxHeight - fit.height) / 2);
      Offset px(Pt p) => at + Offset(p.$1 * fit.width, p.$2 * fit.height);
      int? near(Offset p) {
        int? best;
        var d = 30.0;
        for (final (i, q) in pts.indexed) {
          final x = (px(q) - p).distance;
          if (x < d) {
            d = x;
            best = i;
          }
        }
        return best;
      }

      return GestureDetector(
        key: const Key('warpArea'),
        behavior: HitTestBehavior.opaque,
        dragStartBehavior: DragStartBehavior.down,
        onTapDown: (d) {
          _focus.requestFocus();
          final i = near(d.localPosition);
          if (i != null) setState(() => _sel = i);
        },
        onPanStart: (d) {
          _focus.requestFocus();
          final i = near(d.localPosition);
          setState(() => _sel = l.canEdit ? i ?? -1 : -1);
        },
        onPanUpdate: (d) {
          if (_sel < 0 || _sel >= pts.length) return;
          final v = [..._points(o)];
          v[_sel] = (
            v[_sel].$1 + d.delta.dx / fit.width,
            v[_sel].$2 + d.delta.dy / fit.height
          );
          _put(v);
        },
        onPanEnd: (_) {
          if (_now != null) _put(_now!, done: true);
          if (_sel < 0) setState(() => _sel = 0);
        },
        child: Stack(children: [
          Positioned(
              left: at.dx,
              top: at.dy,
              width: fit.width,
              height: fit.height,
              child: OutputPreview(l, widget.id)),
          Positioned.fill(
              child: CustomPaint(
                  painter: _Lines([for (final p in pts) px(p)],
                      _mask < 0 ? _cols(o) : 0, _sel, at & fit))),
        ]),
      );
    });
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
        listenable: l,
        builder: (context, _) {
          final o = _o;
          if (o == null) {
            return Scaffold(
                appBar: AppBar(),
                body: const Center(
                    child: Text('Den Ausgang gibt es nicht mehr.')));
          }
          return Scaffold(
            appBar: AppBar(title: Text('${o['name']} ausrichten'), actions: [
              const Text('Testbild'),
              Switch(
                  value: _test,
                  onChanged: (v) {
                    setState(() => _test = v);
                    l.send('/video/test',
                        v ? [1, '${o['stage'] ?? ''}'] : [0, '']);
                  }),
              const SizedBox(width: 12),
            ]),
            body: LayoutBuilder(builder: (_, box) {
              final area = Focus(
                  focusNode: _focus,
                  autofocus: true,
                  onKeyEvent: _key,
                  child: _area(o));
              final form = AbsorbPointer(
                absorbing: !l.canEdit,
                child: SingleChildScrollView(
                    padding: const EdgeInsets.fromLTRB(16, 4, 16, 24),
                    child: Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: _form(o))),
              );
              return box.maxWidth >= 820
                  ? Row(children: [
                      Expanded(child: area),
                      SizedBox(width: 340, child: form)
                    ])
                  : Column(children: [
                      SizedBox(height: box.maxHeight * 0.42, child: area),
                      const Divider(height: 1),
                      Expanded(child: form)
                    ]);
            }),
          );
        },
      );
}

class _Lines extends CustomPainter {
  final List<Offset> p;

  /// Spalten des Gitters; 0 = geschlossener Umriss einer Maske
  final int cols;
  final int sel;
  final Rect frame;
  _Lines(this.p, this.cols, this.sel, this.frame);

  String get _key => jsonEncode([
        for (final o in p) [o.dx, o.dy]
      ]);

  @override
  void paint(Canvas c, Size size) {
    final line = Paint()
      ..color = ScColors.textPrimary.withValues(alpha: 0.7)
      ..strokeWidth = 1.2;
    c.drawRect(
        frame,
        Paint()
          ..style = PaintingStyle.stroke
          ..color = ScColors.divider);
    for (var i = 0; i < p.length; i++) {
      if (cols == 0) {
        c.drawLine(p[i], p[(i + 1) % p.length], line);
        continue;
      }
      if (i % cols < cols - 1) c.drawLine(p[i], p[i + 1], line);
      if (i + cols < p.length) c.drawLine(p[i], p[i + cols], line);
    }
    for (final (i, o) in p.indexed) {
      c.drawCircle(o, i == sel ? 8 : 5.5,
          Paint()..color = i == sel ? ScColors.textPrimary : ScColors.surface2);
      c.drawCircle(
          o,
          i == sel ? 8 : 5.5,
          Paint()
            ..style = PaintingStyle.stroke
            ..strokeWidth = 1.5
            ..color = i == sel ? Colors.black : ScColors.textPrimary);
    }
  }

  @override
  bool shouldRepaint(_Lines old) =>
      old.sel != sel ||
      old.cols != cols ||
      old.frame != frame ||
      old._key != _key;
}
