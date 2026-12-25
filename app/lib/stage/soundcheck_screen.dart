// Soundcheck einrichten: wer welches Mikrofon hat, freigeben (QR-Code für die Darsteller), Ergebnisse prüfen und
// vergleichen. Die Darsteller selbst nutzen die Seite `ui/soundcheck.html`.
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:qr_flutter/qr_flutter.dart';

import '../showcontrol/ui/design_system/sc_colors.dart';
import 'fields.dart';
import 'soundcheck.dart';
import 'stage_link.dart';
import 'video_screen.dart' show freeId;

class SoundcheckScreen extends StatefulWidget {
  final StageLink l;
  const SoundcheckScreen(this.l, {super.key});
  @override
  State<SoundcheckScreen> createState() => _SoundcheckScreenState();
}

class _SoundcheckScreenState extends State<SoundcheckScreen> {
  StageLink get l => widget.l;

  /// welche Adresse des Servers im Code steht (mehrere Netze)
  int _net = 0;

  bool get _wing => (l.check['desk'] as Map?)?['kind'] == 'wing';

  void _desk(String k, Object v) =>
      l.setCheck((c) => (c['desk'] as Map)[k] = v);

  void _add() => l.setCheck((c) {
        final ps = c['people'] as List;
        // nächster freier Mikroport; Eingang und Pult-Kanal meist gleich nummeriert
        var n = 1;
        while (ps.any((p) => p['mic'] == n)) {
          n++;
        }
        ps.add({
          'id': freeId('d', ps),
          'name': '',
          'mic': n,
          'ch': n.clamp(1, 12),
          'desk': _wing ? n : 0,
        });
      });

  Widget _access(BuildContext context, bool can) {
    final open = l.check['open'] == true;
    final links = [
      for (final a in l.addrs)
        'http://$a:${l.httpPort}/soundcheck?k=${l.check['key']}',
    ];
    final link = links.isEmpty ? '' : links[_net.clamp(0, links.length - 1)];
    return _Box([
      SwitchListTile(
        key: const Key('checkOpen'),
        contentPadding: EdgeInsets.zero,
        title: const Text(
          'Soundcheck freigeben',
          style: TextStyle(fontSize: 16, fontWeight: FontWeight.w600),
        ),
        subtitle: const Text(
          'Die Darsteller scannen den Code, tippen auf ihren Namen und werden durchgeführt. '
          'Solange ist ihr Mikroport stumm. Im Show-Modus schließt der Soundcheck von selbst.',
        ),
        value: open,
        onChanged: can ? (v) => l.send('/soundcheck/open', [v ? 1 : 0]) : null,
      ),
      if (open && links.isEmpty)
        const StageNote(
          'Der Server ist nur auf diesem Rechner erreichbar. Für Handys mit Netz-Freigabe starten: stageserver --host 0.0.0.0 --pin …',
        ),
      if (open && links.isNotEmpty)
        Padding(
          padding: const EdgeInsets.only(top: 8),
          child: Wrap(
            spacing: 16,
            runSpacing: 10,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              Container(
                color: Colors.white,
                padding: const EdgeInsets.all(8),
                child: QrImageView(
                  key: const Key('checkQr'),
                  data: link,
                  size: 180,
                  gapless: true,
                ),
              ),
              ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 340),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    SelectableText(
                      link,
                      style: const TextStyle(color: ScColors.textSecondary),
                    ),
                    const SizedBox(height: 8),
                    Wrap(
                      spacing: 8,
                      runSpacing: 6,
                      children: [
                        OutlinedButton(
                          onPressed: () => Clipboard.setData(
                            ClipboardData(text: link),
                          ),
                          child: const Text('Adresse kopieren'),
                        ),
                        OutlinedButton(
                          key: const Key('checkKey'),
                          onPressed:
                              can ? () => l.send('/soundcheck/key', [1]) : null,
                          child: const Text('Neuer Code'),
                        ),
                      ],
                    ),
                    if (links.length > 1)
                      Padding(
                          padding: const EdgeInsets.only(top: 8),
                          child: Wrap(spacing: 6, runSpacing: 6, children: [
                            for (var k = 0; k < links.length; k++)
                              ChoiceChip(
                                  label: Text(l.addrs[k]),
                                  selected: links[k] == link,
                                  onSelected: (_) => setState(() => _net = k)),
                          ])),
                    const StageNote(
                      'Der Code öffnet nur den Soundcheck, nicht die Show. Ein neuer Code macht den alten ungültig.',
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
    ]);
  }

  /// Wer gerade dran ist und wo
  Widget _running(bool can) => ValueListenableBuilder(
        valueListenable: l.checkLive,
        builder: (_, live, __) {
          final r = live['run'] as Map?;
          if (r == null) return const SizedBox();
          final p = l.checkPeople
              .where((p) => p['id'] == r['id'])
              .firstOrNull?['name'];
          final help = r['step'] == 'help';
          return Container(
            key: const Key('checkRun'),
            margin: const EdgeInsets.only(bottom: 12),
            padding: const EdgeInsets.fromLTRB(14, 10, 8, 10),
            decoration: BoxDecoration(
              color: help ? ScColors.warnBg : ScColors.activeBg,
              borderRadius: BorderRadius.circular(8),
            ),
            child: Row(
              children: [
                Expanded(
                  child: Text(
                    '${p ?? '?'}: ${r['say']}'
                    '${help ? '\n${r['hint']}' : ''}',
                  ),
                ),
                if (r['step'] != 'done')
                  TextButton(
                    onPressed:
                        can ? () => l.send('/soundcheck/cancel', [1]) : null,
                    child: const Text('Abbrechen'),
                  ),
              ],
            ),
          );
        },
      );

  Widget _deskCard(bool can) {
    final d = (l.check['desk'] as Map?) ?? const {};
    final up = (l.check['wing'] as Map?)?['up'] == true;
    return _Box([
      const Text(
        'Pult',
        style: TextStyle(fontSize: 16, fontWeight: FontWeight.w600),
      ),
      const SizedBox(height: 6),
      StageRow(
        'Vorverstärker',
        StageSelect(
          key: const Key('deskKind'),
          value: '${d['kind'] ?? 'none'}',
          options: const [
            ('none', 'von Hand am Pult'),
            ('wing', 'Behringer WING, automatisch'),
          ],
          onChanged: (v) => _desk('kind', v),
        ),
      ),
      if (_wing) ...[
        StageRow(
          'Adresse',
          StageField(
            key: const Key('deskHost'),
            value: '${d['host'] ?? ''}',
            hint: '192.168.1.70',
            onCommit: (v) => _desk('host', v.trim()),
          ),
        ),
        Text(
          up
              ? 'Verbunden'
              : '${d['host'] ?? ''}'.isEmpty
                  ? 'IP-Adresse des Pults eintragen (WING: Setup, Network)'
                  : 'Keine Antwort vom Pult',
          style: TextStyle(
            fontSize: 12,
            color: up ? ScColors.active : ScColors.warn,
          ),
        ),
        const SizedBox(height: 4),
        StageRow(
          'Kanalzug',
          StageSelect(
            key: const Key('deskStrip'),
            value: '${d['strip'] ?? 'stage'}',
            options: const [('stage', 'in StageSync'), ('desk', 'im Pult')],
            onChanged: (v) => _desk('strip', v),
          ),
        ),
        StageNote(
          d['strip'] == 'desk'
              ? 'Klang und Kompressor stehen dann im Pult-Kanal. StageSync muss das Signal hinter dem Kanalzug bekommen, sonst hört man davon nichts.'
              : 'StageSync stellt am Pult nur den Vorverstärker. Der Pult-Kanal ist während des Soundchecks stumm; sein eigener Klang bleibt unberührt.',
        ),
      ] else
        const StageNote(
          'Fehlende Verstärkung gleicht StageSync digital aus. Übersteuert ein Mikrofon, bittet die Seite den Darsteller, die Technik zu holen.',
        ),
    ]);
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
        listenable: l,
        builder: (context, _) {
          final can = l.canEdit;
          final ps = l.checkPeople;
          return Scaffold(
            appBar: AppBar(
              backgroundColor: ScColors.surface,
              title: const Text('Soundcheck'),
            ),
            body: ListView(
              padding: const EdgeInsets.fromLTRB(16, 12, 16, 24),
              children: [
                if (!can)
                  Padding(
                    padding: const EdgeInsets.only(bottom: 10),
                    child: Text(
                      !l.connected
                          ? 'Keine Verbindung zum Server.'
                          : l.standby
                              ? 'Backup im Mitlauf: Bedienung am Hauptrechner.'
                              : 'Show-Modus: zum Ändern oben auf das Schloss tippen.',
                      style: const TextStyle(color: ScColors.warn),
                    ),
                  ),
                _access(context, can),
                _running(can),
                _Box([
                  Row(
                    children: [
                      const Expanded(
                        child: Text(
                          'Darsteller',
                          style: TextStyle(
                            fontSize: 16,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                      ),
                      TextButton.icon(
                        key: const Key('checkAdd'),
                        onPressed: can ? _add : null,
                        icon: const Icon(Icons.add, size: 18),
                        label: const Text('Hinzufügen'),
                      ),
                    ],
                  ),
                  if (ps.isEmpty)
                    const StageNote(
                      'Noch niemand. Trag ein, wer welchen Mikroport trägt.',
                    ),
                  for (final p in ps)
                    PersonRow(l, p, wing: _wing, key: Key('person:${p['id']}')),
                ]),
                AbsorbPointer(absorbing: !can, child: _deskCard(can)),
                _Box([
                  const Text(
                    'Text zum Vorlesen',
                    style: TextStyle(fontSize: 16, fontWeight: FontWeight.w600),
                  ),
                  const SizedBox(height: 6),
                  StageField(
                    key: const Key('checkText'),
                    value: '${l.check['text'] ?? ''}',
                    lines: 5,
                    onCommit: (v) => l.setCheck((c) => c['text'] = v),
                  ),
                  const StageNote(
                    'Am besten ein paar Sätze aus dem Stück. Leer = „Nordwind und Sonne“.',
                  ),
                ]),
              ],
            ),
          );
        },
      );
}

class _Box extends StatelessWidget {
  final List<Widget> children;
  const _Box(this.children);
  @override
  Widget build(BuildContext context) => Card(
        margin: const EdgeInsets.only(bottom: 12),
        elevation: 0,
        color: ScColors.surface,
        shape: RoundedRectangleBorder(
          side: const BorderSide(color: ScColors.divider),
          borderRadius: BorderRadius.circular(8),
        ),
        child: Padding(
          padding: const EdgeInsets.fromLTRB(14, 10, 14, 12),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: children,
          ),
        ),
      );
}

/// Ein Darsteller: Mikrofon, Pegel, Ergebnis
class PersonRow extends StatelessWidget {
  final StageLink l;
  final Map<String, dynamic> p;
  final bool wing;
  const PersonRow(this.l, this.p, {super.key, required this.wing});

  String get id => '${p['id']}';

  void _set(String k, Object v) => l.setCheck((c) {
        for (final x in c['people'] as List) {
          if (x['id'] == id) (x as Map)[k] = v;
        }
      });

  Widget _num(String label, String k, bool can) => SizedBox(
        width: 74,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              label,
              style:
                  const TextStyle(color: ScColors.textSecondary, fontSize: 11),
            ),
            AbsorbPointer(
              absorbing: !can,
              child: StageField(
                key: Key('$k:$id'),
                value: k == 'desk' && p[k] == 0 ? '' : '${p[k] ?? ''}',
                number: true,
                onCommit: (v) => _set(k, int.tryParse(v.trim()) ?? 0),
              ),
            ),
          ],
        ),
      );

  static String _when(num at) {
    final t = DateTime.fromMillisecondsSinceEpoch(at.toInt());
    final now = DateTime.now();
    String two(int x) => x.toString().padLeft(2, '0');
    final clock = '${two(t.hour)}:${two(t.minute)} Uhr';
    return t.day == now.day && t.month == now.month && t.year == now.year
        ? 'heute, $clock'
        : '${t.day}.${t.month}., $clock';
  }

  @override
  Widget build(BuildContext context) {
    final can = l.canEdit;
    final r = p['result'] as Map?;
    final notes = ((r?['notes'] as List?) ?? const []).cast<String>();
    final ch = ((p['ch'] as num?) ?? 1).toInt();
    return Container(
      padding: const EdgeInsets.symmetric(vertical: 10),
      decoration: const BoxDecoration(
        border: Border(top: BorderSide(color: ScColors.line)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Wrap(
            spacing: 10,
            runSpacing: 8,
            crossAxisAlignment: WrapCrossAlignment.end,
            children: [
              SizedBox(
                width: 220,
                child: AbsorbPointer(
                  absorbing: !can,
                  child: StageField(
                    key: Key('name:$id'),
                    value: '${p['name'] ?? ''}',
                    hint: 'Name',
                    onCommit: (v) => _set('name', v.trim()),
                  ),
                ),
              ),
              _num('Mikroport', 'mic', can),
              _num('Eingang', 'ch', can),
              if (wing) _num('Pult-Kanal', 'desk', can),
              FilterChip(
                key: Key('sings:$id'),
                label: const Text('singt'),
                selected: p['sings'] == true,
                onSelected: can ? (v) => _set('sings', v) : null,
              ),
              _Level(l, ch - 1),
              IconButton(
                key: Key('delp:$id'),
                tooltip: 'Entfernen',
                icon: const Icon(Icons.delete_outline, size: 20),
                onPressed: can ? () => _remove(context) : null,
              ),
            ],
          ),
          const SizedBox(height: 6),
          if (r == null)
            const Text(
              'Noch kein Soundcheck',
              style: TextStyle(color: ScColors.textDim, fontSize: 13),
            )
          else ...[
            for (final n in notes)
              Padding(
                padding: const EdgeInsets.only(bottom: 2),
                child: Text(
                  n,
                  style: const TextStyle(color: ScColors.warn, fontSize: 13),
                ),
              ),
            _result(context, r.cast<String, dynamic>(), can),
          ],
        ],
      ),
    );
  }

  Future<void> _remove(BuildContext context) async {
    if (p['result'] != null || '${p['name']}'.isNotEmpty) {
      final ok = await showDialog<bool>(
        context: context,
        builder: (c) => AlertDialog(
          title: Text('„${p['name']}“ entfernen?'),
          content: const Text(
            'Die Einstellung aus dem Soundcheck gilt dann nicht mehr.',
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(c, false),
              child: const Text('Abbrechen'),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(c, true),
              child: const Text('Entfernen'),
            ),
          ],
        ),
      );
      if (ok != true) return;
    }
    l.setCheck((c) => (c['people'] as List).removeWhere((x) => x['id'] == id));
  }

  Widget _result(BuildContext context, Map<String, dynamic> r, bool can) {
    final on = r['active'] == true;
    final strip = (r['strip'] as Map).cast<String, dynamic>();
    final g = (r['gain'] as List?) ?? const [null, null];
    String n(Object? v) =>
        '${v ?? '–'}'.replaceFirst('.', ',').replaceFirst('-', '−');
    return Theme(
      data: Theme.of(context).copyWith(dividerColor: Colors.transparent),
      child: ExpansionTile(
        key: Key('result:$id'),
        tilePadding: EdgeInsets.zero,
        childrenPadding: const EdgeInsets.only(bottom: 8),
        title: Text(
          'Eingestellt ${_when(r['at'] as num)}',
          style: TextStyle(
            fontSize: 14,
            color: on ? ScColors.active : ScColors.textSecondary,
          ),
        ),
        subtitle: Text(
          '${on ? '' : 'ausgeschaltet · '}'
          '${g[1] != null && g[0] != g[1] ? 'Vorverstärker ${n(g[0])} → ${n(g[1])} dB · ' : ''}'
          'lauteste Stelle ${n(r['peak'])} dB · Abstand zum Rauschen ${n(r['snr'])} dB',
          style: const TextStyle(color: ScColors.textSecondary, fontSize: 12),
        ),
        children: [
          SwitchListTile(
            key: Key('ab:$id'),
            dense: true,
            contentPadding: EdgeInsets.zero,
            title: const Text('Einstellung anwenden'),
            subtitle: const Text('Zum Vergleich aus- und einschalten'),
            value: on,
            // auch im Show-Modus: abschalten muss immer gehen
            onChanged: l.connected && !l.standby
                ? (v) => l.send('/soundcheck/ab', [id, v ? 1 : 0])
                : null,
          ),
          for (final (k, name, text) in stripParts(strip))
            SwitchListTile(
              key: Key('$k:$id'),
              dense: true,
              contentPadding: EdgeInsets.zero,
              title: Text(name),
              subtitle: Text(strip[k] == true ? text : 'aus'),
              value: strip[k] == true,
              onChanged: can && on
                  ? (v) => l.send('/soundcheck/tweak', [
                        id,
                        stripJson({...strip, k: v}),
                      ])
                  : null,
            ),
          Align(
            alignment: Alignment.centerLeft,
            child: OutlinedButton(
              key: Key('undo:$id'),
              onPressed: can ? () => l.send('/soundcheck/undo', [id]) : null,
              child: Text(
                wing && g[1] != null
                    ? 'Zurücknehmen, auch am Pult'
                    : 'Zurücknehmen',
              ),
            ),
          ),
        ],
      ),
    );
  }
}

/// Kleiner Pegel: hört man auf dem Eingang etwas?
class _Level extends StatelessWidget {
  final StageLink l;
  final int ch;
  const _Level(this.l, this.ch);
  @override
  Widget build(BuildContext context) => ValueListenableBuilder(
        valueListenable: l.checkLive,
        builder: (_, live, __) {
          final lv = (live['lv'] as List?) ?? const [];
          final db = ch >= 0 && ch < lv.length ? (lv[ch] as num) : -120;
          return Tooltip(
            message: 'Pegel am Eingang (nur bei freigegebenem Soundcheck)',
            child: Container(
              width: 90,
              height: 8,
              margin: const EdgeInsets.only(bottom: 12),
              alignment: Alignment.centerLeft,
              decoration: BoxDecoration(
                color: ScColors.surface2,
                borderRadius: BorderRadius.circular(4),
              ),
              child: FractionallySizedBox(
                widthFactor: ((db + 60) / 60).clamp(0.0, 1.0).toDouble(),
                child: DecoratedBox(
                  decoration: BoxDecoration(
                    color: db > -3
                        ? ScColors.meterHigh
                        : db > -12
                            ? ScColors.meterMid
                            : ScColors.meterLow,
                    borderRadius: BorderRadius.circular(4),
                  ),
                  child: const SizedBox.expand(),
                ),
              ),
            ),
          );
        },
      );
}
