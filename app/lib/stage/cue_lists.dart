// Mehrere Cue-Listen und Carts: Leiste zum Wechseln und die Knopftafel eines Carts.
import 'package:flutter/gestures.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../showcontrol/ui/design_system/sc_colors.dart';
import '../showcontrol/ui/design_system/sc_typography.dart';
import 'cue_text.dart';
import 'stage_link.dart';

/// Alle Listen und Carts als Reiter. Mit nur einer Liste erscheint sie nur beim Bearbeiten.
class ListBar extends StatelessWidget {
  final StageLink l;
  final bool edit;
  const ListBar(this.l, {super.key, this.edit = false});

  bool _runs(CueList x) => l.active.any((a) {
        final c = l.cue(a.id);
        return c != null && l.listOf(c) == x.id;
      });

  Future<void> _dialog(BuildContext context, CueList? x,
      {required bool cart}) async {
    final r = await showDialog<Map<String, Object?>>(
        context: context, builder: (_) => _ListDialog(x, cart: cart));
    if (r != null) {
      l.op({'op': 'list', if (x != null) 'id': x.id, 'patch': r, 'tag': l.tag});
    }
  }

  Future<void> _delete(BuildContext context, CueList x) async {
    final n = l.cuesOf(x.id).length;
    final ok = n == 0 ||
        await showDialog<bool>(
              context: context,
              builder: (d) => AlertDialog(
                title: Text('„${x.name}“ löschen?'),
                content: Text(n == 1
                    ? 'Der Cue darin wird mit gelöscht.'
                    : 'Die $n Cues darin werden mit gelöscht.'),
                actions: [
                  TextButton(
                      onPressed: () => Navigator.pop(d, false),
                      child: const Text('Abbrechen')),
                  FilledButton(
                      onPressed: () => Navigator.pop(d, true),
                      child: const Text('Löschen')),
                ],
              ),
            ) ==
            true;
    if (!ok) return;
    if (l.cart == x.id) l.showList(l.list);
    l.op({'op': 'listdel', 'id': x.id});
  }

  @override
  Widget build(BuildContext context) {
    final lists = l.lists;
    if (lists.length < 2 && !edit) return const SizedBox.shrink();
    final sel = l.shown;
    final can = edit && l.canEdit;
    return Container(
      height: 40,
      alignment: Alignment.centerLeft,
      child: Row(mainAxisSize: MainAxisSize.min, children: [
        Flexible(
          child: SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            child: Row(children: [
              for (final x in lists)
                Tooltip(
                  message: x.cart
                      ? 'Cart: Knöpfe zum Antippen'
                      : x.id == l.list
                          ? 'GO geht in dieser Liste weiter'
                          : 'GO auf diese Liste stellen',
                  child: Material(
                    color: x.id == sel.id ? ScColors.bg : Colors.transparent,
                    borderRadius:
                        const BorderRadius.vertical(top: Radius.circular(10)),
                    clipBehavior: Clip.antiAlias,
                    child: InkWell(
                      key: Key('list:${x.id}'),
                      canRequestFocus: false,
                      onTap: () => l.showList(x.id),
                      child: Container(
                        height: 40,
                        padding: const EdgeInsets.symmetric(horizontal: 14),
                        child: Row(children: [
                          if (x.cart) ...[
                            const Icon(Icons.grid_view,
                                size: 14, color: ScColors.textDim),
                            const SizedBox(width: 7),
                          ],
                          Text(
                              x.name.isEmpty
                                  ? (x.cart ? 'Cart' : 'Liste')
                                  : x.name,
                              style: TextStyle(
                                  fontSize: 13.5,
                                  fontWeight: x.id == sel.id
                                      ? FontWeight.w500
                                      : FontWeight.w400,
                                  color: x.id == sel.id
                                      ? ScColors.textPrimary
                                      : ScColors.textDim)),
                          // Punkt: grün = hier läuft etwas, blau = hier geht GO weiter
                          if (_runs(x) || (x.id == l.list && lists.length > 1))
                            Container(
                              width: 7,
                              height: 7,
                              margin: const EdgeInsets.only(left: 8),
                              decoration: BoxDecoration(
                                  shape: BoxShape.circle,
                                  color: _runs(x)
                                      ? ScColors.active
                                      : ScColors.next),
                            ),
                        ]),
                      ),
                    ),
                  ),
                ),
            ]),
          ),
        ),
        if (edit) ...[
          if (sel.id.isNotEmpty)
            PopupMenuButton<String>(
              key: const Key('listMenu'),
              enabled: can,
              tooltip: '„${sel.name}“ ändern',
              icon: const Icon(Icons.more_horiz, size: 20),
              onSelected: (v) => v == 'del'
                  ? _delete(context, sel)
                  : _dialog(context, sel, cart: sel.cart),
              itemBuilder: (_) => [
                PopupMenuItem(
                    value: 'edit',
                    child:
                        Text(sel.cart ? 'Name und Größe …' : 'Umbenennen …')),
                const PopupMenuItem(value: 'del', child: Text('Löschen')),
              ],
            ),
          PopupMenuButton<bool>(
            key: const Key('listAdd'),
            enabled: can,
            tooltip: 'Weitere Liste oder Cart anlegen',
            icon: const Icon(Icons.add, size: 20),
            onSelected: (cart) => _dialog(context, null, cart: cart),
            itemBuilder: (_) => const [
              PopupMenuItem(
                  key: Key('listAdd:list'),
                  value: false,
                  child: ListTile(
                      leading: Icon(Icons.format_list_bulleted),
                      title: Text('Cue-Liste'),
                      subtitle: Text('eigener Zeiger, läuft unabhängig'))),
              PopupMenuItem(
                  key: Key('listAdd:cart'),
                  value: true,
                  child: ListTile(
                      leading: Icon(Icons.grid_view),
                      title: Text('Cart'),
                      subtitle: Text('Tafel mit Knöpfen zum Antippen'))),
            ],
          ),
        ],
      ]),
    );
  }
}

class _ListDialog extends StatefulWidget {
  final CueList? x;
  final bool cart;
  const _ListDialog(this.x, {required this.cart});
  @override
  State<_ListDialog> createState() => _ListDialogState();
}

class _ListDialogState extends State<_ListDialog> {
  late final _name = TextEditingController(
      text: widget.x?.name ?? (widget.cart ? 'Cart' : 'Liste'));
  late int _rows = widget.x?.rows ?? 4, _cols = widget.x?.cols ?? 4;

  @override
  void dispose() {
    _name.dispose();
    super.dispose();
  }

  void _done() {
    final n = _name.text.trim();
    if (n.isEmpty) return;
    Navigator.pop(context, <String, Object?>{
      'name': n,
      if (widget.cart) ...{'kind': 'cart', 'rows': _rows, 'cols': _cols}
    });
  }

  Widget _size(String label, String key, int v, ValueChanged<int> set) =>
      Row(children: [
        Expanded(child: Text(label)),
        IconButton(
            key: Key('$key-'),
            onPressed: v > 1 ? () => setState(() => set(v - 1)) : null,
            icon: const Icon(Icons.remove)),
        SizedBox(
            width: 28,
            child:
                Text('$v', textAlign: TextAlign.center, style: ScText.number)),
        IconButton(
            key: Key('$key+'),
            onPressed: v < 15 ? () => setState(() => set(v + 1)) : null,
            icon: const Icon(Icons.add)),
      ]);

  @override
  Widget build(BuildContext context) => AlertDialog(
        title: Text(widget.x != null
            ? 'Ändern'
            : widget.cart
                ? 'Neuer Cart'
                : 'Neue Cue-Liste'),
        content: SizedBox(
          width: 320,
          child: Column(mainAxisSize: MainAxisSize.min, children: [
            TextField(
                key: const Key('listName'),
                controller: _name,
                autofocus: true,
                onSubmitted: (_) => _done(),
                decoration: const InputDecoration(labelText: 'Name')),
            if (widget.cart) ...[
              const SizedBox(height: 12),
              _size('Zeilen', 'rows', _rows, (v) => _rows = v),
              _size('Spalten', 'cols', _cols, (v) => _cols = v),
            ],
          ]),
        ),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(context),
              child: const Text('Abbrechen')),
          FilledButton(
              key: const Key('listOk'),
              onPressed: _done,
              child: Text(widget.x == null ? 'Anlegen' : 'Übernehmen')),
        ],
      );
}

/// Welcher Cue auf welchem Platz liegt. Doppelt belegte Plätze: der spätere Cue rückt auf den nächsten freien.
List<Map<String, dynamic>?> cartCells(StageLink l, CueList x) {
  final size = x.rows * x.cols;
  final out = List<Map<String, dynamic>?>.filled(size, null, growable: true);
  final late = <Map<String, dynamic>>[];
  for (final c in l.cuesOf(x.id)) {
    if ('${c['group'] ?? ''}'.isNotEmpty) continue; // gehört zu einer Gruppe
    final at = num0(c['cell']).toInt();
    if (at >= 0 && at < size && out[at] == null) {
      out[at] = c;
    } else {
      late.add(c);
    }
  }
  for (final c in late) {
    final i = out.indexOf(null);
    i < 0 ? out.add(c) : out[i] = c;
  }
  return out;
}

/// Knopftafel. Beim Fahren löst ein Druck den Cue aus; mit [onSelect] (Bearbeiten) wählt er ihn, und Knöpfe lassen
/// sich verschieben.
class CartGrid extends StatelessWidget {
  final StageLink l;
  final CueList x;
  final String selected;
  final ValueChanged<String>? onSelect;

  /// leerer Platz angetippt
  final ValueChanged<int>? onEmpty;
  const CartGrid(this.l, this.x,
      {super.key, this.selected = '', this.onSelect, this.onEmpty});

  @override
  Widget build(BuildContext context) {
    final cells = cartCells(l, x);
    final edit = onSelect != null;
    return LayoutBuilder(builder: (_, box) {
      const gap = 6.0;
      // am Handy nicht kleiner als ein Finger: lieber rollen
      final cols = box.maxWidth / x.cols < 84
          ? (box.maxWidth / 84).floor().clamp(1, x.cols)
          : x.cols;
      final rows = (cells.length / cols).ceil();
      final h = ((box.maxHeight - gap) / rows - gap).clamp(64.0, 230.0);
      return GridView.builder(
        padding: const EdgeInsets.all(gap),
        gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
            crossAxisCount: cols,
            mainAxisExtent: h,
            mainAxisSpacing: gap,
            crossAxisSpacing: gap),
        itemCount: cells.length,
        itemBuilder: (_, i) {
          final c = cells[i];
          if (!edit) {
            return c == null
                ? const _Hole()
                : CartButton(l, c, instant: rows * (h + gap) <= box.maxHeight);
          }
          final can = l.canEdit;
          return DragTarget<String>(
            onWillAcceptWithDetails: (d) => can && d.data != '${c?['id']}',
            onAcceptWithDetails: (d) {
              final from =
                  cells.indexWhere((k) => k != null && k['id'] == d.data);
              l.op({
                'op': 'batch',
                'ops': [
                  {
                    'op': 'set',
                    'id': d.data,
                    'patch': {'cell': i}
                  },
                  // besetzter Platz: tauschen
                  if (c != null)
                    {
                      'op': 'set',
                      'id': c['id'],
                      'patch': {'cell': from}
                    }
                ]
              });
            },
            builder: (_, over, __) {
              if (c == null) {
                return _Hole(
                    key: Key('cell:$i'),
                    hot: over.isNotEmpty,
                    onTap: can && onEmpty != null ? () => onEmpty!(i) : null);
              }
              final id = '${c['id']}';
              final b = CartButton(l, c,
                  selected: id == selected || over.isNotEmpty,
                  onTap: () => onSelect!(id));
              if (!can) return b;
              return LongPressDraggable<String>(
                data: id,
                delay: const Duration(milliseconds: 250),
                feedback: Opacity(
                    opacity: 0.85,
                    child: SizedBox(
                        width: box.maxWidth / cols - gap,
                        height: h,
                        child: Material(
                            type: MaterialType.transparency,
                            child: CartButton(l, c)))),
                childWhenDragging: const _Hole(),
                child: b,
              );
            },
          );
        },
      );
    });
  }
}

class _Hole extends StatelessWidget {
  final bool hot;
  final VoidCallback? onTap;
  const _Hole({super.key, this.hot = false, this.onTap});
  @override
  Widget build(BuildContext context) => InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(12),
        child: Container(
          alignment: Alignment.center,
          decoration: BoxDecoration(
              color: hot ? ScColors.selected : null,
              borderRadius: BorderRadius.circular(12),
              border: Border.all(color: ScColors.line)),
          child: onTap == null
              ? null
              : const Icon(Icons.add, color: ScColors.textDisabled),
        ),
      );
}

/// Ein Knopf des Carts: Name, Taste, Länge bzw. Restzeit, Fortschritt
class CartButton extends StatelessWidget {
  final StageLink l;
  final Map<String, dynamic> c;
  final bool selected;

  /// gesetzt = Bearbeiten: Tippen wählt statt auszulösen
  final VoidCallback? onTap;

  /// auch mit dem Finger sofort beim Drücken auslösen; nur, wenn die Tafel nicht gerollt werden kann
  final bool instant;
  const CartButton(this.l, this.c,
      {super.key, this.selected = false, this.onTap, this.instant = false});

  @override
  Widget build(BuildContext context) {
    final id = '${c['id']}';
    final a = l.activeOf(id);
    final wait = a != null && (a.hold || a.state == 'pre');
    final p = a == null ? null : progress(l, a);
    final col = wait ? ScColors.warn : ScColors.active;
    final bad = l.problemOf(id);
    final on = l.connected && !l.standby;
    final key = '${c['key'] ?? ''}';
    final len = playTime(l, c);
    final mark = cueColor(l, c);
    final body = Container(
      decoration: BoxDecoration(
        color: a != null
            ? (wait ? ScColors.warnBg : ScColors.activeBg)
            : mark == null
                ? ScColors.surface2
                : Color.alphaBlend(
                    mark.withValues(alpha: 0.22), ScColors.surface2),
        borderRadius: BorderRadius.circular(12),
        border: Border.all(
            width: selected || a != null ? 2 : 1,
            color: selected
                ? ScColors.textPrimary
                : a != null
                    ? col
                    : mark ?? ScColors.divider),
      ),
      clipBehavior: Clip.antiAlias,
      child: Stack(children: [
        if (p != null && !p.open)
          Positioned(
            left: 0,
            right: 0,
            bottom: 0,
            child: LinearProgressIndicator(
                value: p.frac,
                minHeight: 5,
                color: col,
                backgroundColor: Colors.transparent),
          ),
        Padding(
          padding: const EdgeInsets.all(8),
          child:
              Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Expanded(
              child: Text(cueName(c),
                  maxLines: 3,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(
                      fontSize: 15, height: 1.15, fontWeight: FontWeight.w600)),
            ),
            Row(children: [
              if (bad != null)
                Icon(Icons.warning_amber_rounded,
                    size: 15, color: bad.isErr ? ScColors.error : ScColors.warn)
              else
                CueIcon(typeOf(c), size: 14),
              if (key.isNotEmpty) ...[
                const SizedBox(width: 6),
                KeyCap(key),
              ],
              const Spacer(),
              Text(
                  a != null
                      ? timeText(l, a)
                      : len == null
                          ? ''
                          : len < 0
                              ? '∞'
                              : fmtLen(len),
                  style: ScText.numberSmall.copyWith(
                      color: a == null ? ScColors.textSecondary : col)),
            ]),
          ]),
        ),
      ]),
    );
    final view = Opacity(opacity: l.armed(c) ? 1 : 0.45, child: body);
    if (onTap != null) {
      return GestureDetector(key: Key('cart:$id'), onTap: onTap, child: view);
    }
    void fire() {
      l.send('/show/fire', [id]);
      HapticFeedback.mediumImpact();
    }

    return Semantics(
      button: true,
      enabled: on,
      label: cueName(c),
      onTap: on ? fire : null,
      child: GestureDetector(
        // Rechtsklick (beim Rollen auch langer Druck): ausblenden
        onSecondaryTap:
            on && a != null ? () => l.send('/show/stop', [id, 0.5]) : null,
        child: Listener(
          key: Key('cart:$id'),
          behavior: HitTestBehavior.opaque,
          // beim Drücken auslösen; lässt sich die Tafel rollen, mit dem Finger erst beim Tippen
          onPointerDown: (e) {
            if (on &&
                (e.kind == PointerDeviceKind.mouse
                    ? e.buttons == kPrimaryButton
                    : instant)) {
              fire();
            }
          },
          child: GestureDetector(
            supportedDevices: const {
              PointerDeviceKind.touch,
              PointerDeviceKind.stylus
            },
            onTap: on && !instant ? fire : null,
            onLongPress: on && !instant && a != null
                ? () => l.send('/show/stop', [id, 0.5])
                : null,
            child: view,
          ),
        ),
      ),
    );
  }
}

/// Taste, die einen Cue auslöst
class KeyCap extends StatelessWidget {
  final String text;
  const KeyCap(this.text, {super.key});
  @override
  Widget build(BuildContext context) => Container(
        padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 1),
        decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(4),
            border: Border.all(color: ScColors.textDim)),
        child: Text(text,
            style: const TextStyle(
                fontSize: 11, color: ScColors.textSecondary, height: 1.2)),
      );
}

/// Pfeil zum Zuklappen einer Gruppe; bei anderen Cues gleich breiter Platz
class FoldMark extends StatelessWidget {
  final StageLink l;
  final Map<String, dynamic> c;
  const FoldMark(this.l, this.c, {super.key});
  @override
  Widget build(BuildContext context) {
    if (c['type'] != 'group') return const SizedBox(width: 20);
    final id = '${c['id']}';
    final shut = l.folded.contains(id);
    return InkWell(
      key: Key('fold:$id'),
      canRequestFocus: false,
      onTap: () => l.fold(id),
      child: SizedBox(
          width: 20,
          height: 36,
          child: Icon(shut ? Icons.arrow_right : Icons.arrow_drop_down,
              size: 20, color: ScColors.textSecondary)),
    );
  }
}
