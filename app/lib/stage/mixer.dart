// Mischer: breit als Kanalzüge mit senkrechten Fadern, schmal (Handy) als Liste mit waagerechten.
import 'package:material_ui/material_ui.dart';

import '../showcontrol/ui/design_system/sc_colors.dart';
import '../showcontrol/ui/design_system/sc_typography.dart';
import 'cue_text.dart';
import 'fields.dart';
import 'meters.dart';
import 'motion.dart';
import 'stage_link.dart';

/// Ein Kanal: Name, Pegel und was man damit tun kann – die Darstellung entscheidet der Mischer
class _Ch {
  final Key key;
  final String name, sub;
  final Color color;
  final double value, max;
  final bool? muted;
  final ValueChanged<double> onChanged;
  final VoidCallback? onMute;

  /// vor dem Ziehen (Stand für Rückgängig merken)
  final VoidCallback? onStart;

  /// umbenennen
  final void Function(BuildContext)? onRename;
  const _Ch(
      {required this.key,
      required this.name,
      this.sub = '',
      this.color = ScColors.next,
      required this.value,
      required this.max,
      this.muted,
      required this.onChanged,
      this.onMute,
      this.onStart,
      this.onRename});
  double get min => -60;
}

class MixPane extends StatelessWidget {
  final StageLink l;
  const MixPane(this.l, {super.key});

  _Ch get _master => _Ch(
      key: const Key('master'),
      name: 'Master',
      sub: l.scene.isEmpty || l.scene == 'none' ? '' : 'Szene ${l.scene}',
      color: ScColors.textPrimary,
      value: l.master,
      max: 6,
      onChanged: (v) => l.send('/master/gain', [v]));

  _Ch _obj(StageObj o) => _Ch(
        key: Key('obj-${o.id}'),
        name: objName(l, o.id),
        // Pegel aus dem Graphen: der Fader ist dann der Trim dazu
        sub: (o.isMic ? 'Mikroport' : l.soundName(o.src)) +
            (l.graph.linkInto('obj:${o.id}', 'gain') != null
                ? ' · Trim zum Graphen'
                : ''),
        color: o.isMic
            ? ScColors.active
            : o.id.startsWith('cue_')
                ? cueTypes['audio']!.col
                : cueTypes['scene']!.col,
        value: o.gain,
        max: 24,
        muted: o.mute,
        onChanged: (v) => l.send('${o.path}/gain', [v, 0.1]),
        onMute: () => l.send('${o.path}/mute', [o.mute ? 0 : 1]),
      );

  @override
  Widget build(BuildContext context) {
    final mics = [
      for (final o in l.objs)
        if (o.isMic) _obj(o)
    ];
    final cues = [
      for (final o in l.objs)
        if (!o.isMic && o.id.startsWith('cue_')) _obj(o)
    ];
    final scene = [
      for (final o in l.objs)
        if (!o.isMic && !o.id.startsWith('cue_')) _obj(o)
    ];
    final parts = [
      // Festes zuerst, Cues zuletzt: startet ein Cue, rutscht kein anderer Fader unter dem Finger weg
      ('Mikros', mics),
      ('Gruppen', [for (final n in l.graph.groups) _group(l, n)]),
      ('Szene', scene),
      ('Cues', cues)
    ].where((p) => p.$2.isNotEmpty).toList();
    return LayoutBuilder(builder: (context, box) {
      if (box.maxWidth < 700 || box.maxHeight < 340) {
        return ListView(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
          children: [
            _Row(_master, key: _master.key),
            for (final (head, chs) in parts) ...[
              StageHead(head),
              for (final c in chs) _Row(c, key: c.key),
            ],
            if (parts.isEmpty) const StageNote('Es läuft gerade kein Klang.'),
          ],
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
                                    for (final c in chs) _Strip(c, key: c.key),
                                    const SizedBox(width: 18),
                                  ]),
                            ),
                          ]),
                  ],
                ),
        ),
        Container(
          width: 400,
          padding: const EdgeInsets.fromLTRB(12, 4, 12, 10),
          decoration: const BoxDecoration(
              color: ScColors.surface,
              border: Border(left: BorderSide(color: ScColors.divider))),
          child: Row(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              StageHead.plain('Summe'),
              Expanded(child: _Strip(_master, key: _master.key)),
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
    key: Key('grp-$id'),
    name: groupName(n),
    sub: (members.isEmpty
            ? 'leer'
            : members.map((m) => objName(l, m)).join(', ')) +
        (linked ? ' · Trim zum Graphen' : ''),
    color: cueTypes['group']!.col,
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

/// Fader, der während des Ziehens den eigenen Wert hält und sonst dem Server folgt.
class _Fader extends StatefulWidget {
  final _Ch c;
  final Widget Function(BuildContext, double value, Widget slider) builder;
  const _Fader(this.c, this.builder);
  @override
  State<_Fader> createState() => _FaderState();
}

class _FaderState extends State<_Fader> {
  double? _drag;
  @override
  Widget build(BuildContext context) {
    final c = widget.c;
    final v = (_drag ?? c.value).clamp(c.min, c.max).toDouble();
    return widget.builder(
      context,
      v,
      Slider(
        value: v,
        min: c.min,
        max: c.max,
        divisions: ((c.max - c.min) * 2).round(),
        activeColor: c.muted == true ? ScColors.past : c.color,
        onChangeStart: (x) {
          c.onStart?.call();
          setState(() => _drag = x);
        },
        onChanged: (x) {
          setState(() => _drag = x);
          c.onChanged(x);
        },
        onChangeEnd: (_) => setState(() => _drag = null),
      ),
    );
  }
}

class _Mute extends StatelessWidget {
  final _Ch c;
  const _Mute(this.c);
  @override
  Widget build(BuildContext context) => Tooltip(
        message: c.muted! ? 'Stumm – tippen für Ton' : 'Stumm schalten',
        child: TextButton(
          style: TextButton.styleFrom(
            minimumSize: const Size(52, 40),
            backgroundColor: c.muted! ? ScColors.warn : ScColors.surface2,
            foregroundColor: c.muted! ? Colors.black : ScColors.textPrimary,
          ),
          onPressed: c.onMute,
          child: const Text('M'),
        ),
      );
}

class _DbText extends StatelessWidget {
  final _Ch c;
  final double v;
  const _DbText(this.c, this.v);
  @override
  Widget build(BuildContext context) => InkWell(
        onTap: () => _askDb(context, c),
        borderRadius: BorderRadius.circular(4),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 4),
          child: Text('${v.toStringAsFixed(1)} dB',
              style: ScText.numberSmall
                  .copyWith(color: ScColors.textPrimary, fontSize: 13)),
        ),
      );
}

/// Kanalzug (breit)
class _Strip extends StatelessWidget {
  final _Ch c;
  const _Strip(this.c, {super.key});
  @override
  Widget build(BuildContext context) => Container(
        width: 96,
        margin: const EdgeInsets.only(right: 6),
        decoration: BoxDecoration(
            color: ScColors.surface,
            borderRadius: BorderRadius.circular(8),
            border: Border.all(color: ScColors.divider)),
        clipBehavior: Clip.antiAlias,
        child: _Fader(
          c,
          (context, v, slider) => Column(children: [
            Container(height: 4, color: c.color),
            Tooltip(
              message: [c.name, c.sub].where((x) => x.isNotEmpty).join('\n'),
              child: InkWell(
                onTap: c.onRename == null ? null : () => c.onRename!(context),
                child: Container(
                  height: 62,
                  width: double.infinity,
                  padding: const EdgeInsets.fromLTRB(6, 6, 6, 0),
                  child: Column(children: [
                    Text(c.name,
                        maxLines: c.sub.isEmpty ? 3 : 2,
                        textAlign: TextAlign.center,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(
                            fontSize: 12.5,
                            height: 1.15,
                            fontWeight: FontWeight.w600)),
                    if (c.onRename != null)
                      const Icon(Icons.edit_outlined,
                          size: 12, color: ScColors.textDim),
                    if (c.sub.isNotEmpty)
                      Text(c.sub,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(
                              fontSize: 11, color: ScColors.textDim)),
                  ]),
                ),
              ),
            ),
            Expanded(
              child: Row(children: [
                Expanded(
                    child: CustomPaint(
                        painter: _Scale(c.min, c.max),
                        child: const SizedBox.expand())),
                RotatedBox(quarterTurns: 3, child: slider),
                const Expanded(child: SizedBox()),
              ]),
            ),
            _DbText(c, v),
            Padding(
                padding: const EdgeInsets.fromLTRB(6, 2, 6, 6),
                child: c.muted == null
                    ? const SizedBox(height: 40)
                    : SizedBox(width: double.infinity, child: _Mute(c))),
          ]),
        ),
      );
}

/// dB-Teilung neben dem Fader; der Schieber läuft zwischen den Rändern des Slider-Knopfs
class _Scale extends CustomPainter {
  final double min, max;
  _Scale(this.min, this.max);
  @override
  void paint(Canvas c, Size s) {
    const pad = 24.0; // Rand, den der Slider auf beiden Seiten lässt
    for (final db in const [20, 10, 0, -10, -20, -30, -40, -50, -60]) {
      if (db < min || db > max) continue;
      final y = pad + (s.height - 2 * pad) * (max - db) / (max - min);
      final p = TextPainter(
          text: TextSpan(
              text: '${db.abs()}',
              style: TextStyle(
                  fontSize: 10,
                  fontWeight: db == 0 ? FontWeight.w800 : FontWeight.w400,
                  color: db == 0 ? ScColors.textPrimary : ScColors.textDim)),
          textDirection: TextDirection.ltr)
        ..layout();
      p.paint(c, Offset(s.width - p.width, y - p.height / 2));
    }
  }

  @override
  bool shouldRepaint(_Scale old) => old.min != min || old.max != max;
}

/// Zeile mit waagerechtem Fader (Handy)
class _Row extends StatelessWidget {
  final _Ch c;
  const _Row(this.c, {super.key});
  @override
  Widget build(BuildContext context) => Container(
        padding: const EdgeInsets.symmetric(vertical: 6),
        decoration: const BoxDecoration(
            border: Border(bottom: BorderSide(color: ScColors.line))),
        child: _Fader(
          c,
          (context, v, slider) =>
              Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            Row(children: [
              Expanded(
                child: Text.rich(
                    TextSpan(children: [
                      TextSpan(
                          text: c.name,
                          style: const TextStyle(fontWeight: FontWeight.w600)),
                      if (c.sub.isNotEmpty)
                        TextSpan(
                            text: '  ${c.sub}',
                            style: const TextStyle(
                                color: ScColors.textSecondary, fontSize: 12)),
                    ]),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis),
              ),
              if (c.onRename != null)
                IconButton(
                  tooltip: 'Umbenennen',
                  visualDensity: VisualDensity.compact,
                  iconSize: 16,
                  icon: const Icon(Icons.edit_outlined),
                  onPressed: () => c.onRename!(context),
                ),
              _DbText(c, v),
            ]),
            Row(children: [
              Expanded(child: slider),
              if (c.muted != null) _Mute(c),
            ]),
          ]),
        ),
      );
}
