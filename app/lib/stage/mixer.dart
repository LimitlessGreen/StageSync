// Mischer: Kanalzüge mit senkrechten Fadern, am Handy vier nebeneinander. „Griffbereit“ sind die Kanäle, die man
// sich angeheftet hat; sie stehen auch in der Show-Ansicht.
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../showcontrol/ui/design_system/sc_colors.dart';
import '../showcontrol/ui/design_system/sc_typography.dart';
import 'cue_text.dart';
import 'fields.dart';
import 'meters.dart';
import 'motion.dart';
import 'pills.dart';
import 'stage_link.dart';

/// Ein Kanal: Name, Pegel und was man damit tun kann – die Darstellung entscheidet der Mischer
class _Ch {
  /// Kennung zum Anheften: master, obj:…, grp:…
  final String id;
  final Key key;
  final String name, sub;
  final double value, max;
  final bool? muted;
  final ValueChanged<double> onChanged;
  final VoidCallback? onMute;

  /// vor dem Ziehen (Stand für Rückgängig merken)
  final VoidCallback? onStart;

  /// umbenennen
  final void Function(BuildContext)? onRename;
  const _Ch(
      {required this.id,
      required this.key,
      required this.name,
      this.sub = '',
      required this.value,
      required this.max,
      this.muted,
      required this.onChanged,
      this.onMute,
      this.onStart,
      this.onRename});
  double get min => -60;
}

/// Angeheftete Kanäle, je Show auf diesem Gerät gemerkt
class Pins {
  static final change = ValueNotifier(0);
  static final _of = <String, List<String>?>{};
  static String _show(StageLink l) => '${l.doc?['name'] ?? ''}';

  /// null = noch nichts angeheftet, dann gilt die Vorgabe
  static List<String>? of(StageLink l) {
    final show = _show(l);
    if (!_of.containsKey(show)) {
      _of[show] = null;
      SharedPreferences.getInstance().then((p) {
        final v = p.getStringList('pins:$show');
        if (v == null) return;
        _of[show] ??= v;
        change.value++;
      });
    }
    return _of[show];
  }

  static void set(StageLink l, List<String> ids) {
    final show = _show(l);
    _of[show] = ids;
    change.value++;
    SharedPreferences.getInstance()
        .then((p) => p.setStringList('pins:$show', ids));
  }

  @visibleForTesting
  static void reset() => _of.clear();
}

_Ch _master(StageLink l) => _Ch(
    id: 'master',
    key: const Key('master'),
    name: 'Gesamt',
    sub: l.scene.isEmpty || l.scene == 'none' ? '' : 'Szene ${l.scene}',
    value: l.master,
    max: 6,
    onChanged: (v) => l.send('/master/gain', [v]));

_Ch _obj(StageLink l, StageObj o) => _Ch(
      id: 'obj:${o.id}',
      key: Key('obj-${o.id}'),
      name: objName(l, o.id),
      // Pegel aus dem Graphen: der Fader ist dann der Trim dazu
      sub: (o.isMic ? 'Mikroport' : l.soundName(o.src)) +
          (l.graph.linkInto('obj:${o.id}', 'gain') != null
              ? ' · Trim zum Graphen'
              : ''),
      value: o.gain,
      max: 24,
      muted: o.mute,
      onChanged: (v) => l.send('${o.path}/gain', [v, 0.1]),
      onMute: () => l.send('${o.path}/mute', [o.mute ? 0 : 1]),
    );

/// Alle Kanäle in Abteilungen
List<(String, List<_Ch>)> _parts(StageLink l) => [
      // Festes zuerst, Cues zuletzt: startet ein Cue, rutscht kein anderer Fader unter dem Finger weg
      (
        'Mikros',
        [
          for (final o in l.objs)
            if (o.isMic) _obj(l, o)
        ]
      ),
      ('Gruppen', [for (final n in l.graph.groups) _group(l, n)]),
      (
        'Szene',
        [
          for (final o in l.objs)
            if (!o.isMic && !o.id.startsWith('cue_')) _obj(l, o)
        ]
      ),
      (
        'Cues',
        [
          for (final o in l.objs)
            if (!o.isMic && o.id.startsWith('cue_')) _obj(l, o)
        ]
      ),
    ].where((p) => p.$2.isNotEmpty).toList();

/// Griffbereit: was angeheftet ist und gerade da ist; ohne Wahl Gesamt, Gruppen und Mikros
List<_Ch> _handy(StageLink l) {
  final all = [_master(l), for (final p in _parts(l)) ...p.$2];
  final pins = Pins.of(l);
  if (pins == null) {
    final base = [
      for (final c in all)
        if (c.id == 'master' ||
            c.id.startsWith('grp:') ||
            c.sub.startsWith('Mikroport'))
          c
    ];
    return base.take(4).toList();
  }
  return [
    for (final id in pins)
      for (final c in all)
        if (c.id == id) c
  ];
}

void _togglePin(StageLink l, String id) {
  final now = [...?Pins.of(l)];
  if (Pins.of(l) == null) now.addAll([for (final c in _handy(l)) c.id]);
  now.contains(id) ? now.remove(id) : now.add(id);
  Pins.set(l, now);
}

/// Die griffbereiten Fader nebeneinander, für die Show-Ansicht
class HandyFaders extends StatelessWidget {
  final StageLink l;
  const HandyFaders(this.l, {super.key});
  @override
  Widget build(BuildContext context) => ValueListenableBuilder(
      valueListenable: Pins.change,
      builder: (_, __, ___) => _Strips(l, _handy(l), compact: true));
}

class MixPane extends StatefulWidget {
  final StageLink l;
  const MixPane(this.l, {super.key});
  @override
  State<MixPane> createState() => _MixPaneState();
}

class _MixPaneState extends State<MixPane> {
  /// am Handy gezeigte Abteilung, '' = griffbereit
  String _part = '';

  StageLink get l => widget.l;

  @override
  Widget build(BuildContext context) => ValueListenableBuilder(
      valueListenable: Pins.change, builder: (_, __, ___) => _body());

  Widget _body() {
    final parts = _parts(l);
    return LayoutBuilder(builder: (context, box) {
      if (box.maxWidth < 700) {
        final part = parts.any((p) => p.$1 == _part) ? _part : '';
        final chs =
            part.isEmpty ? _handy(l) : parts.firstWhere((p) => p.$1 == part).$2;
        return Padding(
          padding: const EdgeInsets.all(12),
          child: Column(children: [
            Segments<String>(
                expand: parts.length < 4,
                height: 44,
                items: [
                  const Seg('', 'Griffbereit', key: Key('mix:')),
                  for (final p in parts)
                    Seg(p.$1, p.$1, key: Key('mix:${p.$1}'))
                ],
                value: part,
                onChanged: (v) => setState(() => _part = v)),
            const SizedBox(height: 12),
            Expanded(child: _Strips(l, chs, part: part)),
            if (part.isEmpty && chs.length == 1 && parts.isNotEmpty)
              const Padding(
                padding: EdgeInsets.only(top: 10),
                child: Text(
                    'Weitere Regler: bei „Szene“ oder „Cues“ die Nadel antippen.',
                    style: TextStyle(color: ScColors.textSecondary)),
              ),
          ]),
        );
      }
      return Row(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        Expanded(
          child: parts.isEmpty
              ? const Center(
                  child: Text('Es läuft gerade kein Klang.',
                      style: TextStyle(color: ScColors.textSecondary)))
              : ListView(
                  scrollDirection: Axis.horizontal,
                  padding: const EdgeInsets.fromLTRB(12, 4, 12, 10),
                  children: [
                    for (final (head, chs) in parts)
                      Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            StageHead.plain(head),
                            Expanded(
                              child: Row(
                                  mainAxisSize: MainAxisSize.min,
                                  crossAxisAlignment:
                                      CrossAxisAlignment.stretch,
                                  children: [
                                    for (final c in chs)
                                      _Strip(l, c, key: c.key),
                                    const SizedBox(width: 18),
                                  ]),
                            ),
                          ]),
                  ],
                ),
        ),
        Container(
          width: 380,
          padding: const EdgeInsets.fromLTRB(12, 4, 12, 10),
          color: ScColors.surface,
          child: Row(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              StageHead.plain('Summe'),
              Expanded(child: _Strip(l, _master(l), key: const Key('master'))),
            ]),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    StageHead.plain('Ausgänge (dBFS)'),
                    Expanded(child: SpeakerMeters(l)),
                  ]),
            ),
          ]),
        ),
      ]);
    });
  }
}

/// Kanalzüge in fester Breite: bis vier füllen den Platz, mehr lassen sich seitlich schieben
class _Strips extends StatelessWidget {
  final StageLink l;
  final List<_Ch> chs;
  final String part;
  final bool compact;
  const _Strips(this.l, this.chs, {this.part = '', this.compact = false});
  @override
  Widget build(BuildContext context) {
    if (chs.isEmpty) {
      return const Center(
          child: Text(
              'Nichts angeheftet.\nIm Mischer die Nadel an einem Kanal antippen.',
              textAlign: TextAlign.center,
              style: TextStyle(color: ScColors.textSecondary)));
    }
    return LayoutBuilder(builder: (_, box) {
      const gap = 8.0;
      final n = chs.length.clamp(3, 4);
      // ein angeschnittener fünfter Zug zeigt, dass es seitlich weitergeht
      final w = (box.maxWidth - gap * (n - 1)) / (chs.length > 4 ? 4.35 : n);
      return ListView.separated(
        key: ValueKey('strips:$part'),
        scrollDirection: Axis.horizontal,
        itemCount: chs.length,
        separatorBuilder: (_, __) => const SizedBox(width: gap),
        itemBuilder: (_, i) => _Strip(l, chs[i],
            key: chs[i].key, width: w, margin: 0, compact: compact),
      );
    });
  }
}

// ------------------------------------------------------------------ Gruppen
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

/// Gruppe = Knoten „Filter / Pegel“: Fader stellt seinen Pegel (ist der verbunden, den Trim dazu), M schaltet
/// stumm. Beides steht im Graph-Dokument und kommt damit in Szene und Sicherung.
_Ch _group(StageLink l, GNode n) {
  final id = '${n['id']}';
  final p = n['p'] as Map<String, dynamic>;
  final linked = l.graph.linkInto(id, 'gain') != null;
  final key = linked ? 'trim' : 'gain';
  final members = l.graph.members(id);
  final muted = p['mute'] == true;
  return _Ch(
    id: 'grp:$id',
    key: Key('grp-$id'),
    name: groupName(n),
    sub: (members.isEmpty
            ? 'leer'
            : members.map((m) => objName(l, m)).join(', ')) +
        (linked ? ' · Trim zum Graphen' : ''),
    value: gnum(p[key], 0),
    max: 24,
    muted: muted,
    onStart: l.snapGraph,
    onRename: l.locked ? null : (ctx) => _renameGroup(ctx, l, n),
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

// ------------------------------------------------------------------ Darstellung
/// Pegel eintippen
Future<void> _askDb(BuildContext context, _Ch c) async {
  final t = TextEditingController(text: c.value.toStringAsFixed(1));
  t.selection = TextSelection(baseOffset: 0, extentOffset: t.text.length);
  final r = await showDialog<String>(
    context: context,
    builder: (ctx) => AlertDialog(
      title: Text(c.name),
      content: TextField(
          key: const Key('db'),
          controller: t,
          autofocus: true,
          keyboardType: const TextInputType.numberWithOptions(
              decimal: true, signed: true),
          decoration: const InputDecoration(suffixText: 'dB'),
          onSubmitted: (v) => Navigator.pop(ctx, v)),
      actions: [
        TextButton(
            onPressed: () => Navigator.pop(ctx, '0'),
            child: const Text('0 dB')),
        FilledButton(
            onPressed: () => Navigator.pop(ctx, t.text),
            child: const Text('Setzen')),
      ],
    ),
  );
  final v = double.tryParse((r ?? '').trim().replaceAll(',', '.'));
  if (v == null) return;
  c.onStart?.call();
  c.onChanged(v.clamp(c.min, c.max).toDouble());
}

class _Mute extends StatelessWidget {
  final _Ch c;
  const _Mute(this.c);
  @override
  Widget build(BuildContext context) {
    final on = c.muted!;
    return Tooltip(
      message: on ? 'Stumm – tippen für Ton' : 'Stumm schalten',
      child: Material(
        color: on ? ScColors.error : ScColors.surface2,
        borderRadius: BorderRadius.circular(14),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          canRequestFocus: false,
          onTap: c.onMute,
          child: SizedBox(
            height: 44,
            child: Center(
              child: Text('Stumm',
                  style: TextStyle(
                      fontSize: 13.5,
                      fontWeight: FontWeight.w500,
                      color: on ? Colors.black : ScColors.textPrimary)),
            ),
          ),
        ),
      ),
    );
  }
}

/// Kanalzug: Name, Fader, Zahl zum Antippen, Stumm. [compact]: ohne Nadel und Stumm (Show-Ansicht)
class _Strip extends StatefulWidget {
  final StageLink l;
  final _Ch c;
  final double width, margin;
  final bool compact;
  const _Strip(this.l, this.c,
      {super.key, this.width = 96, this.margin = 6, this.compact = false});
  @override
  State<_Strip> createState() => _StripState();
}

class _StripState extends State<_Strip> {
  double? _drag;

  @override
  Widget build(BuildContext context) {
    final l = widget.l, c = widget.c;
    final v = (_drag ?? c.value).clamp(c.min, c.max).toDouble();
    final compact = widget.compact;
    final pinned = _handy(l).any((x) => x.id == c.id);
    return Container(
      width: widget.width,
      margin: EdgeInsets.only(right: widget.margin),
      padding: const EdgeInsets.fromLTRB(6, 8, 6, 6),
      decoration: BoxDecoration(
          color: ScColors.card, borderRadius: BorderRadius.circular(14)),
      child: Column(children: [
        Tooltip(
          message: [c.name, c.sub].where((x) => x.isNotEmpty).join('\n'),
          child: InkWell(
            onTap: c.onRename == null || compact
                ? null
                : () => c.onRename!(context),
            child: SizedBox(
              height: compact ? 20 : 46,
              width: double.infinity,
              child: Column(children: [
                Row(mainAxisAlignment: MainAxisAlignment.center, children: [
                  Flexible(
                    child: Text(c.name,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(
                            fontSize: 13.5, fontWeight: FontWeight.w500)),
                  ),
                  if (c.onRename != null && !compact)
                    const Padding(
                      padding: EdgeInsets.only(left: 3),
                      child: Icon(Icons.edit_outlined,
                          size: 12, color: ScColors.textDim),
                    ),
                ]),
                if (c.sub.isNotEmpty && !compact)
                  Text(c.sub,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                          fontSize: 11, color: ScColors.textDim)),
              ]),
            ),
          ),
        ),
        const SizedBox(height: 4),
        Expanded(
          child: Row(children: [
            SizedBox(
                width: 24,
                child: c.id == 'master'
                    ? _MasterMeter(l)
                    : CustomPaint(
                        painter: FaderScale(c.max),
                        child: const SizedBox.expand())),
            const SizedBox(width: 4),
            Expanded(
              child: VFader(
                value: c.value,
                max: c.max,
                dim: c.muted == true,
                label: c.name,
                onStart: c.onStart,
                onChanged: c.onChanged,
                onDrag: (x) => setState(() => _drag = x),
              ),
            ),
          ]),
        ),
        InkWell(
          onTap: () => _askDb(context, c),
          borderRadius: BorderRadius.circular(8),
          child: SizedBox(
            height: compact ? 32 : 36,
            width: double.infinity,
            child: Center(
              child: Text(dbText(v),
                  maxLines: 1,
                  style: ScText.number
                      .copyWith(fontSize: 14.5, fontWeight: FontWeight.w600)),
            ),
          ),
        ),
        if (!compact) ...[
          SizedBox(
              width: double.infinity,
              height: 44,
              child: c.muted == null ? null : _Mute(c)),
          SizedBox(
            height: 36,
            child: IconButton(
                key: Key('pin:${c.id}'),
                tooltip: pinned ? 'Nicht mehr griffbereit' : 'Griffbereit',
                padding: EdgeInsets.zero,
                icon: Icon(pinned ? Icons.push_pin : Icons.push_pin_outlined,
                    size: 17,
                    color: pinned ? ScColors.textPrimary : ScColors.textDim),
                onPressed: () => _togglePin(l, c.id)),
          ),
        ],
      ]),
    );
  }
}

/// Höchster Ausgangspegel neben dem Gesamt-Fader
class _MasterMeter extends StatelessWidget {
  final StageLink l;
  const _MasterMeter(this.l);
  @override
  Widget build(BuildContext context) => RepaintBoundary(
        child: ValueListenableBuilder(
          valueListenable: l.meterTick,
          builder: (_, __, ___) {
            var top = 0.0;
            if (l.connected) {
              for (final x in l.meters) {
                if (x > top) top = x;
              }
            }
            return CustomPaint(
                size: Size.infinite, painter: _BarPainter(meterPos(top)));
          },
        ),
      );
}

class _BarPainter extends CustomPainter {
  final double v;
  _BarPainter(this.v);
  @override
  void paint(Canvas c, Size s) {
    final x = s.width - 10;
    RRect bar(double from) =>
        RRect.fromLTRBR(x, from, x + 6, s.height, const Radius.circular(3));
    c.drawRRect(bar(0), Paint()..color = ScColors.surface2);
    if (v <= 0) return;
    c.drawRRect(
        bar(s.height * (1 - v)),
        Paint()
          ..color = v > 0.95
              ? ScColors.meterHigh
              : v > 0.8
                  ? ScColors.meterMid
                  : ScColors.meterLow);
  }

  @override
  bool shouldRepaint(_BarPainter o) => o.v != v;
}
