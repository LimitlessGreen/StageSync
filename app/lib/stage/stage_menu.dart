// Menü der Rollen-Ansichten: Shows verwalten (öffnen, neu, Kopie, löschen), weiteres Gerät per QR-Code verbinden, trennen.
import 'package:material_ui/material_ui.dart';
import 'package:qr_flutter/qr_flutter.dart';

import '../showcontrol/ui/design_system/sc_colors.dart';
import 'settings_screen.dart';
import 'soundcheck_screen.dart';
import 'stage_link.dart';
import 'update_screen.dart';
import 'video_screen.dart';

enum _Item {
  shows(Icons.folder_open, 'Shows …'),
  video(Icons.connected_tv, 'Bildausgabe …'),
  check(Icons.record_voice_over, 'Soundcheck …'),
  settings(Icons.settings, 'Einstellungen …'),
  phone(Icons.qr_code_2, 'Handy verbinden …'),
  update(Icons.system_update_alt, 'Version und Updates …'),
  disconnect(Icons.link_off, 'Trennen');

  final IconData icon;
  final String text;
  const _Item(this.icon, this.text);

  /// der Backup-Rechner im Mitlauf bekommt die Show vom Hauptrechner
  bool can(StageLink l) => this != shows || (l.connected && !l.standby);

  void open(BuildContext context, StageLink l) {
    void page(Widget w) =>
        Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => w));
    void dialog(Widget w) =>
        showDialog<void>(context: context, builder: (_) => w);
    switch (this) {
      case shows:
        dialog(ShowPicker(l));
      case video:
        page(VideoScreen(l));
      case check:
        page(SoundcheckScreen(l));
      case settings:
        page(SettingsScreen(l));
      case phone:
        dialog(PhoneLink(l));
      case update:
        page(UpdateScreen(l));
      case disconnect:
        l.disconnect();
    }
  }
}

/// Menü in der Kopfzeile des Bedienplatzes
class StageMenu extends StatelessWidget {
  final StageLink l;
  const StageMenu(this.l, {super.key});

  @override
  Widget build(BuildContext context) => PopupMenuButton<_Item>(
        key: const Key('menu'),
        tooltip: 'Menü',
        // im Show-Modus lenkt nichts ab
        icon: Badge(
            isLabelVisible: l.updateHint && !l.locked,
            backgroundColor: ScColors.next,
            smallSize: 8,
            child: const Icon(Icons.more_vert)),
        onSelected: (i) => i.open(context, l),
        itemBuilder: (_) => [
          for (final i in _Item.values)
            PopupMenuItem(
                value: i,
                enabled: i.can(l),
                child: _Entry(i.icon, i.text,
                    mark: i == _Item.update && l.updateHint)),
        ],
      );
}

/// Ein Eintrag oben im Blatt „Mehr“ am Handy
class MoreItem {
  final IconData icon;
  final String text;
  final VoidCallback onTap;
  const MoreItem(this.icon, this.text, this.onTap);
}

/// „Mehr“ am Handy: weitere Ansichten, Show-Modus, Prüfung und alles aus dem Menü
Future<void> showMore(
    BuildContext context, StageLink l, List<MoreItem> first) async {
  final f = await showModalBottomSheet<VoidCallback>(
    context: context,
    backgroundColor: ScColors.surface,
    isScrollControlled: true,
    showDragHandle: true,
    builder: (d) => SafeArea(
      child: ConstrainedBox(
        constraints:
            BoxConstraints(maxHeight: MediaQuery.sizeOf(d).height * 0.8),
        child: ListView(shrinkWrap: true, children: [
          for (final i in first)
            ListTile(
                leading: Icon(i.icon, size: 22),
                title: Text(i.text),
                onTap: () => Navigator.pop(d, i.onTap)),
          const Divider(height: 12),
          for (final i in _Item.values)
            ListTile(
                enabled: i.can(l),
                leading: Icon(i.icon, size: 22),
                title: Text(i.text),
                trailing:
                    i == _Item.update && l.updateHint ? const _Mark() : null,
                onTap: () => Navigator.pop(d, () => i.open(context, l))),
        ]),
      ),
    ),
  );
  if (context.mounted) f?.call();
}

class _Entry extends StatelessWidget {
  final IconData icon;
  final String text;
  final bool mark;
  const _Entry(this.icon, this.text, {this.mark = false});
  @override
  Widget build(BuildContext context) =>
      Row(mainAxisSize: MainAxisSize.min, children: [
        Icon(icon, size: 20, color: ScColors.textSecondary),
        const SizedBox(width: 12),
        Flexible(child: Text(text, overflow: TextOverflow.ellipsis)),
        if (mark) ...[const SizedBox(width: 8), const _Mark()],
      ]);
}

/// blauer Punkt: hier gibt es etwas Neues
class _Mark extends StatelessWidget {
  const _Mark();
  @override
  Widget build(BuildContext context) => const Badge(
      key: Key('updateMark'), smallSize: 8, backgroundColor: ScColors.next);
}

/// Shows auf dem Server: öffnen, neu anlegen, als Kopie sichern, löschen.
/// Öffnen, Neu und Kopie stoppen laufende Cues – dann wird nachgefragt.
class ShowPicker extends StatefulWidget {
  final StageLink l;
  const ShowPicker(this.l, {super.key});
  @override
  State<ShowPicker> createState() => _ShowPickerState();
}

class _ShowPickerState extends State<ShowPicker> {
  final _name = TextEditingController();
  String? _error;

  StageLink get l => widget.l;

  @override
  void dispose() {
    _name.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: l,
      builder: (context, _) {
        final current = l.doc?['name']?.toString() ?? '';
        return AlertDialog(
          title: const Text('Shows'),
          contentPadding: const EdgeInsets.fromLTRB(0, 12, 0, 0),
          content: SizedBox(
            width: 360,
            child: Column(mainAxisSize: MainAxisSize.min, children: [
              if (l.locked)
                const Padding(
                    padding: EdgeInsets.fromLTRB(24, 0, 24, 8),
                    child: Text(
                        'Show-Modus: Zum Wechseln erst entsperren (oben „Bearbeiten“, am Handy unter „Mehr“).',
                        style: TextStyle(color: ScColors.warn))),
              Flexible(
                child: ListView(shrinkWrap: true, children: [
                  if (l.shows.isEmpty)
                    const Padding(
                        padding:
                            EdgeInsets.symmetric(horizontal: 24, vertical: 8),
                        child: Text('Keine Shows auf dem Server.')),
                  for (final n in l.shows)
                    ListTile(
                      key: Key('show:$n'),
                      contentPadding:
                          const EdgeInsets.only(left: 24, right: 12),
                      leading: Icon(
                          n == current
                              ? Icons.radio_button_checked
                              : Icons.radio_button_off,
                          color: n == current
                              ? ScColors.active
                              : ScColors.textDim),
                      title: Text(n),
                      subtitle: n == current ? const Text('geöffnet') : null,
                      trailing: n == current
                          ? null
                          : IconButton(
                              key: Key('del:$n'),
                              tooltip: 'Show löschen',
                              icon: const Icon(Icons.delete_outline, size: 20),
                              onPressed: l.locked ? null : () => _delete(n)),
                      onTap: n == current || l.locked
                          ? null
                          : () => _switch(
                              '„$n“ öffnen?', 'Öffnen', () => l.openShow(n)),
                    ),
                ]),
              ),
              const Divider(height: 1),
              Padding(
                padding: const EdgeInsets.fromLTRB(24, 12, 24, 0),
                child: Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Expanded(
                        child: TextField(
                          key: const Key('showName'),
                          controller: _name,
                          decoration: InputDecoration(
                              isDense: true,
                              labelText: 'Name für Neu / Kopie',
                              errorText: _error,
                              errorMaxLines: 2),
                          onChanged: (_) {
                            if (_error != null) setState(() => _error = null);
                          },
                        ),
                      ),
                      const SizedBox(width: 8),
                      Tooltip(
                        message: 'Leere Show anlegen und öffnen',
                        child: OutlinedButton(
                            key: const Key('showNew'),
                            onPressed:
                                l.locked ? null : () => _create(copy: false),
                            child: const Text('Neu')),
                      ),
                      const SizedBox(width: 6),
                      Tooltip(
                        message: '„$current“ unter dem neuen Namen sichern',
                        child: OutlinedButton(
                            key: const Key('showCopy'),
                            onPressed:
                                l.locked ? null : () => _create(copy: true),
                            child: const Text('Kopie')),
                      ),
                    ]),
              ),
            ]),
          ),
          actions: [
            TextButton(
                key: const Key('versions'),
                onPressed: l.locked || current.isEmpty
                    ? null
                    : () => showDialog<void>(
                        context: context, builder: (_) => VersionPicker(l)),
                child: const Text('Frühere Stände …')),
            TextButton(
                onPressed: () => Navigator.pop(context),
                child: const Text('Schließen')),
          ],
        );
      },
    );
  }

  void _create({required bool copy}) {
    final n = _name.text.trim();
    final err = StageLink.showNameError(n) ??
        (l.shows.contains(n) ? 'Diese Show gibt es schon' : null);
    if (err != null) {
      setState(() => _error = err);
      return;
    }
    _switch(copy ? 'Kopie „$n“ anlegen?' : 'Neue Show „$n“ anlegen?', 'Anlegen',
        () => copy ? l.copyShow(n) : l.newShow(n));
  }

  /// Zu einer anderen Show wechseln; laufen Cues, erst nachfragen. Schließt danach den Dialog.
  Future<void> _switch(String title, String yes, VoidCallback run) async {
    if (l.active.isNotEmpty) {
      final ok = await showDialog<bool>(
        context: context,
        builder: (c) => AlertDialog(
          title: Text(title),
          content: const Text(
              'Es laufen noch Cues. Beim Wechsel der Show werden sie gestoppt.'),
          actions: [
            TextButton(
                onPressed: () => Navigator.pop(c, false),
                child: const Text('Abbrechen')),
            FilledButton(
                onPressed: () => Navigator.pop(c, true), child: Text(yes)),
          ],
        ),
      );
      if (ok != true) return;
    }
    run();
    if (mounted) Navigator.pop(context);
  }

  Future<void> _delete(String name) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (c) => AlertDialog(
        title: Text('Show „$name“ löschen?'),
        content: const Text(
            'Die Show verschwindet aus der Liste. Frühere Stände bleiben auf dem Show-Rechner im Ordner shows/.verlauf.'),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(c, false),
              child: const Text('Abbrechen')),
          FilledButton(
              style: FilledButton.styleFrom(backgroundColor: ScColors.error),
              onPressed: () => Navigator.pop(c, true),
              child: const Text('Löschen')),
        ],
      ),
    );
    if (ok == true) l.deleteShow(name);
  }
}

/// Frühere Stände der offenen Show, die der Server beim Bearbeiten von selbst sichert
class VersionPicker extends StatefulWidget {
  final StageLink l;
  const VersionPicker(this.l, {super.key});
  @override
  State<VersionPicker> createState() => _VersionPickerState();
}

class _VersionPickerState extends State<VersionPicker> {
  @override
  void initState() {
    super.initState();
    widget.l.loadVersions();
  }

  static String _when(DateTime t) {
    String two(int x) => x.toString().padLeft(2, '0');
    final now = DateTime.now();
    final clock = '${two(t.hour)}:${two(t.minute)} Uhr';
    if (t.year == now.year && t.month == now.month && t.day == now.day) {
      return 'heute, $clock';
    }
    return '${two(t.day)}.${two(t.month)}.${t.year}, $clock';
  }

  Future<void> _open(ShowVersion v) async {
    final l = widget.l;
    final ok = await showDialog<bool>(
      context: context,
      builder: (c) => AlertDialog(
        title: Text('Stand von ${_when(v.at)} öffnen?'),
        content: Text(l.active.isEmpty
            ? 'Der jetzige Stand wird vorher gesichert.'
            : 'Laufende Cues, die es damals nicht gab, werden ausgeblendet. Der jetzige Stand wird vorher gesichert.'),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(c, false),
              child: const Text('Abbrechen')),
          FilledButton(
              onPressed: () => Navigator.pop(c, true),
              child: const Text('Öffnen')),
        ],
      ),
    );
    if (ok != true || !mounted) return;
    l.restoreVersion(v.file);
    Navigator.pop(context);
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
        listenable: widget.l,
        builder: (context, _) {
          final list = [...widget.l.versions]
            ..sort((a, b) => b.at.compareTo(a.at));
          return AlertDialog(
            title: Text('Frühere Stände von „${widget.l.doc?['name'] ?? ''}“'),
            contentPadding: const EdgeInsets.only(top: 12),
            content: SizedBox(
              width: 360,
              child: list.isEmpty
                  ? const Padding(
                      padding: EdgeInsets.fromLTRB(24, 0, 24, 12),
                      child: Text(
                          'Noch keine. Beim Bearbeiten sichert der Server alle paar Minuten einen Stand.'))
                  : ListView(shrinkWrap: true, children: [
                      for (final v in list)
                        ListTile(
                            key: Key('version:${v.file}'),
                            contentPadding:
                                const EdgeInsets.symmetric(horizontal: 24),
                            leading: const Icon(Icons.history,
                                color: ScColors.textSecondary),
                            title: Text(_when(v.at)),
                            subtitle: Text(
                                '${v.cues} ${v.cues == 1 ? 'Cue' : 'Cues'}'),
                            onTap: () => _open(v)),
                    ]),
            ),
            actions: [
              TextButton(
                  onPressed: () => Navigator.pop(context),
                  child: const Text('Schließen')),
            ],
          );
        },
      );
}

/// QR-Code mit Adresse (und PIN) dieses Servers für die Handy-App.
class PhoneLink extends StatefulWidget {
  final StageLink l;
  const PhoneLink(this.l, {super.key});
  @override
  State<PhoneLink> createState() => _PhoneLinkState();
}

class _PhoneLinkState extends State<PhoneLink> {
  int _i = 0;

  @override
  Widget build(BuildContext context) {
    final l = widget.l;
    final links = l.phoneLinks;
    if (links.isEmpty) {
      return AlertDialog(
        title: const Text('Handy verbinden'),
        content: const Text(
            'Der Server ist nur auf dem Show-Rechner selbst erreichbar.\n\n'
            'Für andere Geräte den Server mit Netz-Freigabe und PIN starten:\n'
            'stageserver --host 0.0.0.0 --pin …'),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(context),
              child: const Text('Schließen')),
        ],
      );
    }
    final i = _i.clamp(0, links.length - 1);
    return AlertDialog(
      title: const Text('Handy verbinden'),
      content: SizedBox(
        width: 280,
        child: Column(mainAxisSize: MainAxisSize.min, children: [
          Container(
            color: Colors.white,
            padding: const EdgeInsets.all(10),
            child: QrImageView(
                key: const Key('qr'), data: links[i], size: 240, gapless: true),
          ),
          const SizedBox(height: 12),
          Text(
              '${l.serverName.isEmpty ? '' : '${l.serverName} · '}${l.addrs[i]}:${l.httpPort}',
              textAlign: TextAlign.center),
          const SizedBox(height: 4),
          Text(
              l.pin.isEmpty
                  ? 'In der App auf „QR-Code scannen“ tippen.'
                  : 'In der App auf „QR-Code scannen“ tippen. Der Code enthält die PIN.',
              textAlign: TextAlign.center,
              style:
                  const TextStyle(color: ScColors.textSecondary, fontSize: 12)),
          if (links.length > 1) ...[
            const SizedBox(height: 10),
            Wrap(spacing: 6, children: [
              for (var k = 0; k < links.length; k++)
                ChoiceChip(
                    label: Text(l.addrs[k]),
                    selected: k == i,
                    onSelected: (_) => setState(() => _i = k)),
            ]),
          ],
        ]),
      ),
      actions: [
        TextButton(
            onPressed: () => Navigator.pop(context),
            child: const Text('Schließen')),
      ],
    );
  }
}
