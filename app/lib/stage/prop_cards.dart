// Bedienkarten für besondere Klangobjekte im Objekt-Inspektor: Big Ben und Dampflok.
// Gleiche Befehle wie das Browser-Pult (ui/js/inspector.js): /obj/<id>/bigben … und /obj/<id>/loco ….
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../showcontrol/ui/design_system/sc_colors.dart';
import 'fields.dart';
import 'stage_link.dart';
import 'stage_map.dart' show ParamSlider;

const _bbAccent = Color(0xFFC8A24A);

/// Kompakter Umschaltknopf, wie in Pulten üblich: klein, rechteckig, aktiv farbig hinterlegt.
class PultKey extends StatelessWidget {
  final String text;
  final IconData? icon;
  final String tip;
  final bool on;
  final Color color;
  final VoidCallback? onTap;
  final double minWidth;
  const PultKey(this.text,
      {super.key,
      this.tip = '',
      this.on = false,
      this.color = ScColors.warn,
      this.onTap,
      this.minWidth = 36,
      this.icon});

  @override
  Widget build(BuildContext context) {
    final b = Material(
      color: on ? color : ScColors.surface2,
      borderRadius: BorderRadius.circular(3),
      child: InkWell(
        borderRadius: BorderRadius.circular(3),
        onTap: onTap,
        child: Container(
            constraints: BoxConstraints(minWidth: minWidth, minHeight: 28),
            padding: const EdgeInsets.symmetric(horizontal: 8),
            decoration: BoxDecoration(
                borderRadius: BorderRadius.circular(3),
                border:
                    Border.all(color: on ? color : ScColors.divider, width: 1)),
            child: Center(
              widthFactor: 1,
              heightFactor: 1,
              child: icon == null
                  ? Text(text,
                      style: TextStyle(
                          fontSize: 12,
                          fontWeight: on ? FontWeight.w600 : FontWeight.w500,
                          color: onTap == null
                              ? ScColors.textDim
                              : on
                                  ? Colors.black
                                  : ScColors.textPrimary))
                  : Row(mainAxisSize: MainAxisSize.min, children: [
                      Icon(icon,
                          size: 16,
                          color: onTap == null
                              ? ScColors.textDim
                              : on
                                  ? Colors.black
                                  : ScColors.textPrimary),
                      if (text.isNotEmpty) ...[
                        const SizedBox(width: 4),
                        Flexible(
                            child: Text(text,
                                overflow: TextOverflow.ellipsis,
                                maxLines: 1,
                                style: TextStyle(
                                    fontSize: 12,
                                    fontWeight:
                                        on ? FontWeight.w600 : FontWeight.w500,
                                    color: onTap == null
                                        ? ScColors.textDim
                                        : on
                                            ? Colors.black
                                            : ScColors.textPrimary))),
                      ],
                    ]),
            )),
      ),
    );
    return tip.isEmpty
        ? b
        : Tooltip(
            message: tip,
            waitDuration: const Duration(milliseconds: 500),
            child: b);
  }
}

/// Reihe gleich breiter Knöpfe (Segmentschalter)
class PultSeg extends StatelessWidget {
  final List<(String key, String label, String tip)> items;
  final String? value;
  final ValueChanged<String>? onTap;
  final Color color;
  const PultSeg(this.items,
      {super.key, this.value, this.onTap, this.color = ScColors.warn});
  @override
  Widget build(BuildContext context) => Row(children: [
        for (final (i, (k, n, t)) in items.indexed) ...[
          if (i > 0) const SizedBox(width: 3),
          Expanded(
              child: PultKey(n,
                  key: Key('seg:$k'),
                  tip: t,
                  on: k == value,
                  color: color,
                  minWidth: 0,
                  onTap: onTap == null ? null : () => onTap!(k))),
        ]
      ]);
}

// ================================================================ Big Ben
const _bbQ = [
  ('viertel', '¼', 'Viertel nach'),
  ('halb', '½', 'Halb'),
  ('dreiviertel', '¾', 'Dreiviertel'),
  ('voll', 'Voll', 'Volle Stunde mit Stundenschlägen'),
];
const _bbMore = [
  ('jetzt', 'Jetzt', 'Schlägt, was die Uhr gerade zeigt'),
  ('abreise', 'Foggs Abreise', '2. Okt. 1872, 20:45'),
  ('ankunft', 'Rückkehr', '21. Dez. 1872, 20:45'),
  ('mittag', 'Mittag', ''),
  ('mitternacht', 'Mitternacht', ''),
  ('schlaege', 'Nur Stunde', 'Stundenschläge ohne Viertelfolgen'),
  ('uhr', 'Uhr läuft', 'Showzeit läuft mit, schlägt jede Viertelstunde'),
  ('trauer', 'Totengeläut', 'Große Glocke, gedämpft, alle 15 s'),
  ('einzel', 'Einzelschlag', ''),
  ('probe', 'Glockenprobe', 'Alle fünf Glocken nacheinander'),
];
const _bbBells = [
  ('Gis', '1. Viertelglocke · 1,1 t', 16.0),
  ('Fis', '2. Viertelglocke · 1,3 t', 18.0),
  ('E', '3. Viertelglocke · 1,7 t', 20.0),
  ('H', '4. Viertelglocke · 4 t', 23.0),
  ('Big Ben', 'Große Glocke · 13,7 t', 30.0),
];
const _bbModes = [
  ('sampler', 'Aufnahme', 'Echte Einzelschläge mit vollem Ausklang'),
  (
    'hybrid',
    'Hybrid',
    'Echter Hammerschlag + Synthese der gemessenen Teiltöne'
  ),
  ('synth', 'Synthese', 'Reine Modalsynthese aus den gemessenen Teiltönen'),
];
const _bbT = (
  folge: 3.45,
  pause: 8.8,
  schlag: 4.2
); // s bei Tempo 1, wie engine/bigben.scd

/// Auswahl je Objekt, übersteht den Neuaufbau des Inspektors
class _BbSel {
  String a = 'dreiviertel';
  int hr = 8, cnt = 0, hh = 20, mm = 44;
}

final _bbSel = <String, _BbSel>{};

String _pad2(int n) => n.toString().padLeft(2, '0');

String _bbInfo(_BbSel st, double tempo, [DateTime? now]) {
  String dur(double s) {
    s /= tempo;
    return '≈ ${s < 90 ? '${s.round()} s' : '${s ~/ 60}:${_pad2((s % 60).round())} min'}';
  }

  String q(int n, int hs) => '$n ${n > 1 ? 'Folgen' : 'Folge'}'
      '${hs > 0 ? ' + $hs ${hs > 1 ? 'Stundenschläge' : 'Stundenschlag'}' : ''}'
      ' · ${dur(n * _bbT.folge + (hs > 0 ? _bbT.pause + hs * _bbT.schlag : 0))}';
  switch (st.a) {
    case 'jetzt':
      final d = now ?? DateTime.now();
      final k = d.minute ~/ 15;
      return '${_pad2(d.hour)}:${_pad2(d.minute)} Uhr → '
          '${k > 0 ? q(k, 0) : q(4, d.hour % 12 == 0 ? 12 : d.hour % 12)}';
    case 'viertel':
      return q(1, 0);
    case 'halb':
      return q(2, 0);
    case 'dreiviertel':
      return q(3, 0);
    case 'voll':
      return q(4, st.hr);
    case 'schlaege':
      return '${st.hr} ${st.hr > 1 ? 'Schläge' : 'Schlag'} der Großen Glocke · ${dur(st.hr * _bbT.schlag)}';
    case 'abreise':
      return '2. Okt. 1872, 20:45 – Fogg bricht auf · ${q(3, 0)}';
    case 'ankunft':
      return '21. Dez. 1872, 20:45 – zurück im Reform Club · ${q(3, 0)}';
    case 'mittag':
      return '12 Uhr · ${q(4, 12)}';
    case 'mitternacht':
      return 'Mitternacht / Neujahr · ${q(4, 12)}';
    case 'uhr':
      return 'Die Uhr läuft ab ${_pad2(st.hh)}:${_pad2(st.mm)} mit und schlägt jede Viertelstunde – bis Stopp';
    case 'trauer':
      return '${st.cnt > 0 ? '${st.cnt} gedämpfte Schläge' : 'Gedämpfte Schläge bis Stopp'}'
          ', alle ${(15 / tempo).round()} s${st.cnt > 0 ? ' · ${dur(st.cnt * 15)}' : ''}';
    case 'einzel':
      return 'Ein Schlag der Großen Glocke';
    case 'probe':
      return 'Alle fünf Glocken nacheinander · ${dur(15)}';
  }
  return '';
}

double _n(List s, int i, [double d = 0]) {
  if (i >= s.length) return d;
  final v = s[i];
  return v is num
      ? v.toDouble()
      : v is bool
          ? (v ? 1 : 0)
          : double.tryParse('$v') ?? d;
}

class BigBenCard extends StatefulWidget {
  final StageLink l;
  final String id;
  const BigBenCard(this.l, this.id, {super.key});
  @override
  State<BigBenCard> createState() => _BigBenCardState();
}

class _BigBenCardState extends State<BigBenCard> {
  StageLink get l => widget.l;
  String get id => widget.id;
  late final _BbSel st;

  @override
  void initState() {
    super.initState();
    st = _bbSel.putIfAbsent(id, () {
      final s = _BbSel();
      final L = l.bigbens[id];
      if (L != null) {
        s.a = '${L[0]}';
        final h = _n(L, 1).toInt();
        if (s.a == 'trauer') {
          s.cnt = h;
        } else if (s.a == 'uhr') {
          s.hh = h;
          s.mm = _n(L, 2).toInt();
        } else {
          s.hr = h % 12 == 0 ? 12 : h % 12;
        }
      }
      return s;
    });
  }

  void _cmd(List<Object?> args) => l.send('/obj/$id/bigben', args);

  void _play() => _cmd([
        'play',
        st.a,
        st.a == 'trauer'
            ? st.cnt
            : st.a == 'uhr'
                ? st.hh
                : st.hr,
        st.a == 'uhr' ? st.mm : 0
      ]);

  @override
  Widget build(BuildContext context) {
    final locked = !l.connected;
    final L = l.bigbens[id] ?? const [];
    final muffle = _n(L, 3), tempo = _n(L, 4, 1);
    final running = _n(L, 5) != 0;
    final clock = L.length > 6 ? '${L[6]}' : '';
    final mode = L.length > 7 ? '${L[7]}' : 'sampler';
    final noSmp = L.length > 8 && _n(L, 8) == 0;
    final split = _n(L, 9) != 0, orbit = _n(L, 10) != 0;
    final orbitR = _n(L, 11, 8), orbitV = _n(L, 12, 20);
    final hit = l.bbStrike[id];
    final hitBell = hit != null &&
            DateTime.now().difference(hit.$2) <
                const Duration(milliseconds: 600)
        ? hit.$1
        : -1;
    if (hitBell >= 0) {
      Future.delayed(const Duration(milliseconds: 650), () {
        if (mounted) setState(() {});
      });
    }
    final step = (st.a == 'voll' || st.a == 'schlaege')
        ? 'hr'
        : st.a == 'trauer'
            ? 'cnt'
            : null;
    void pick(String a) => setState(() => st.a = a);
    void stepBy(int d) => setState(() {
          if (st.a == 'trauer') {
            st.cnt = (st.cnt + d).clamp(0, 99);
          } else {
            st.hr = (st.hr - 1 + d + 12) % 12 + 1;
          }
        });
    final modeInfo =
        _bbModes.firstWhere((m) => m.$1 == mode, orElse: () => _bbModes[0]);

    return propPanel(Column(
        key: const Key('bigbenCard'),
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          StageHead('Big Ben',
              action: running
                  ? Row(mainAxisSize: MainAxisSize.min, children: [
                      Container(
                          width: 7,
                          height: 7,
                          decoration: const BoxDecoration(
                              color: _bbAccent, shape: BoxShape.circle)),
                      const SizedBox(width: 5),
                      Text(clock.isEmpty ? 'läutet' : clock,
                          key: const Key('bbRunning'),
                          style: const TextStyle(
                              color: _bbAccent,
                              fontSize: 11,
                              fontFeatures: [FontFeature.tabularFigures()])),
                    ])
                  : null),
          // Glocken: antippen schlägt einzeln an, leuchtet beim Schlag der Engine
          Row(crossAxisAlignment: CrossAxisAlignment.end, children: [
            for (final (i, (n, t, px)) in _bbBells.indexed)
              Expanded(
                child: Tooltip(
                  message: '$t – anschlagen',
                  child: InkWell(
                    key: Key('bbBell$i'),
                    borderRadius: BorderRadius.circular(3),
                    onTap: locked ? null : () => _cmd(['strike', i]),
                    child: AnimatedContainer(
                      duration: const Duration(milliseconds: 250),
                      padding: const EdgeInsets.symmetric(vertical: 3),
                      decoration: BoxDecoration(
                          color: hitBell == i
                              ? _bbAccent.withValues(alpha: 0.35)
                              : Colors.transparent,
                          borderRadius: BorderRadius.circular(3)),
                      child: Column(mainAxisSize: MainAxisSize.min, children: [
                        Icon(Icons.notifications,
                            size: px,
                            color: hitBell == i
                                ? _bbAccent
                                : ScColors.textSecondary),
                        Text(n,
                            style: const TextStyle(
                                fontSize: 10, color: ScColors.textSecondary)),
                      ]),
                    ),
                  ),
                ),
              ),
          ]),
          const SizedBox(height: 6),
          PultSeg([for (final q in _bbQ) q],
              value: st.a, color: _bbAccent, onTap: locked ? null : pick),
          const SizedBox(height: 4),
          Wrap(spacing: 3, runSpacing: 3, children: [
            for (final (k, n, t) in _bbMore)
              PultKey(n,
                  key: Key('seg:$k'),
                  tip: t,
                  on: st.a == k,
                  color: _bbAccent,
                  onTap: locked ? null : () => pick(k)),
          ]),
          if (step != null || st.a == 'uhr')
            Padding(
              padding: const EdgeInsets.only(top: 6),
              child: Row(children: [
                if (step != null) ...[
                  Text(step == 'hr' ? 'Stunde' : 'Schläge',
                      style: const TextStyle(
                          color: ScColors.textSecondary, fontSize: 12)),
                  const SizedBox(width: 8),
                  PultKey('−', key: const Key('bbDn'), onTap: () => stepBy(-1)),
                  SizedBox(
                      width: 64,
                      child: Text(
                          step == 'hr'
                              ? '${st.hr} Uhr'
                              : st.cnt > 0
                                  ? '${st.cnt}'
                                  : 'bis Stopp',
                          key: const Key('bbStep'),
                          textAlign: TextAlign.center,
                          style: const TextStyle(
                              fontWeight: FontWeight.w600,
                              fontFeatures: [FontFeature.tabularFigures()]))),
                  PultKey('+', key: const Key('bbUp'), onTap: () => stepBy(1)),
                ],
                if (st.a == 'uhr') ...[
                  const Text('Start',
                      style: TextStyle(
                          color: ScColors.textSecondary, fontSize: 12)),
                  const SizedBox(width: 8),
                  SizedBox(
                      width: 44,
                      child: StageField(
                          key: const Key('bbHH'),
                          value: '${st.hh}',
                          number: true,
                          onCommit: (t) => setState(() => st.hh =
                              (int.tryParse(t.trim()) ?? st.hh).clamp(0, 23)))),
                  const Text(' : '),
                  SizedBox(
                      width: 44,
                      child: StageField(
                          key: const Key('bbMM'),
                          value: _pad2(st.mm),
                          number: true,
                          onCommit: (t) => setState(() => st.mm =
                              (int.tryParse(t.trim()) ?? st.mm).clamp(0, 59)))),
                  const Text(' Uhr',
                      style: TextStyle(
                          color: ScColors.textSecondary, fontSize: 12)),
                ],
              ]),
            ),
          Padding(
            padding: const EdgeInsets.only(top: 6),
            child: Text(_bbInfo(st, tempo == 0 ? 1 : tempo),
                key: const Key('bbInfo'),
                style: const TextStyle(
                    color: ScColors.textSecondary, fontSize: 12)),
          ),
          const SizedBox(height: 6),
          Row(children: [
            Expanded(
              flex: 2,
              child: SizedBox(
                height: 34,
                child: FilledButton(
                  key: const Key('bbGo'),
                  style: FilledButton.styleFrom(
                      backgroundColor: running ? _bbAccent : ScColors.active,
                      foregroundColor: Colors.black,
                      shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(3))),
                  onPressed: locked ? null : _play,
                  child: const Text('LÄUTEN',
                      style: TextStyle(
                          fontWeight: FontWeight.w700, letterSpacing: 1)),
                ),
              ),
            ),
            const SizedBox(width: 4),
            Expanded(
                child: PultKey('Stopp',
                    icon: Icons.stop,
                    key: const Key('bbStop'),
                    tip: 'Schlagwerk anhalten – die Glocken klingen aus',
                    onTap: locked ? null : () => _cmd(['stop']))),
            const SizedBox(width: 4),
            Expanded(
                child: PultKey('Abdämpfen',
                    icon: Icons.volume_off_outlined,
                    key: const Key('bbDamp'),
                    tip: 'Anhalten und die Glocken in einer Sekunde abdämpfen',
                    on: false,
                    onTap: locked ? null : () => _cmd(['damp']))),
          ]),
          const SizedBox(height: 8),
          _row(
              'Klang',
              PultSeg([
                for (final m in _bbModes) m,
              ],
                  value: modeInfo.$1,
                  onTap: locked
                      ? null
                      : (m) {
                          if (noSmp && m != 'synth') return;
                          _cmd(['mode', m]);
                        })),
          if (noSmp)
            const StageNote(
                'Aufnahmen fehlen – tools/bigben_model.py ausführen, dann Engine neu starten.'),
          _row(
              'Glocken',
              PultSeg(const [
                ('0', 'zusammen', 'Alle fünf Glocken kommen aus einem Punkt'),
                (
                  '1',
                  'getrennt',
                  'Jede Glocke wird ein eigenes Objekt auf der Karte und lässt sich einzeln platzieren'
                ),
              ],
                  value: split ? '1' : '0',
                  onTap: locked ? null : (v) => _cmd(['split', int.parse(v)]))),
          _row(
              'Kreisen',
              PultSeg(const [
                ('0', 'aus', ''),
                (
                  '1',
                  'an',
                  'Die fünf Glocken kreisen um die Position des Big-Ben-Objekts (schaltet getrennte Glocken ein)'
                ),
              ],
                  value: orbit ? '1' : '0',
                  onTap: locked
                      ? null
                      : (v) => _cmd(['orbit', int.parse(v), orbitR, orbitV]))),
          if (orbit) ...[
            ParamSlider(
                key: const Key('bbOrbitR'),
                name: 'Radius',
                value: orbitR,
                min: 1,
                max: 40,
                step: 0.5,
                fmt: (v) => '${v.toStringAsFixed(1)} m',
                onChanged:
                    locked ? null : (v) => _cmd(['orbit', 1, v, orbitV])),
            ParamSlider(
                key: const Key('bbOrbitV'),
                name: 'Drehung',
                tip: 'Grad pro Sekunde, negativ = gegen den Uhrzeigersinn',
                value: orbitV,
                min: -90,
                max: 90,
                step: 1,
                fmt: (v) => '${v.round()} °/s',
                onChanged:
                    locked ? null : (v) => _cmd(['orbit', 1, orbitR, v])),
          ],
          ParamSlider(
              key: const Key('bbMuffle'),
              name: 'Gedämpft',
              tip: 'Lederkappe auf dem Hammer',
              value: muffle,
              min: 0,
              max: 1,
              fmt: (v) => '${(v * 100).round()} %',
              onChanged: locked ? null : (v) => _cmd(['muffle', v])),
          ParamSlider(
              key: const Key('bbTempo'),
              name: 'Tempo',
              value: tempo,
              min: 0.5,
              max: 2,
              step: 0.05,
              fmt: (v) => '${v.toStringAsFixed(2)}×',
              onChanged: locked ? null : (v) => _cmd(['tempo', v])),
        ]));
  }
}

Widget _row(String label, Widget child) => Padding(
      padding: const EdgeInsets.symmetric(vertical: 2),
      child: Row(children: [
        SizedBox(
            width: 84,
            child: Text(label, style: const TextStyle(fontSize: 13))),
        Expanded(child: child),
      ]),
    );

// ================================================================ Dampflok
const _locoSl = [
  ('reg', 'Regler', 0.0, 1.0, 0.01),
  ('cutoff', 'Füllung', 0.1, 1.0, 0.01),
  ('brake', 'Bremse', 0.0, 1.0, 0.01),
  ('target', 'Soll', 0.0, 90.0, 1.0),
  ('sampleMix', 'Sample', 0.0, 1.0, 0.01),
];
// Index im Zustand nach der id: speed reg cutoff brake cocks safety injector physics track dir target sampleMix nbufs
const _locoIdx = {
  'speed': 0,
  'reg': 1,
  'cutoff': 2,
  'brake': 3,
  'cocks': 4,
  'safety': 5,
  'injector': 6,
  'physics': 7,
  'track': 8,
  'dir': 9,
  'target': 10,
  'sampleMix': 11,
  'nbufs': 12,
};
const _locoTg = [
  ('physics', 'Physik'),
  ('track', 'Strecke'),
  ('cocks', 'Zyl.-Hähne'),
  ('safety', 'Sich.-Ventil'),
  ('injector', 'Injektor'),
];

class LocoCard extends StatelessWidget {
  final StageLink l;
  final String id;
  const LocoCard(this.l, this.id, {super.key});

  @override
  Widget build(BuildContext context) {
    final locked = !l.connected;
    final L = l.locos[id] ?? const [];
    double v(String k) => _n(L, _locoIdx[k]!);
    void cmd(String k, Object v) => l.send('/obj/$id/loco', [k, v]);
    final physics = v('physics') != 0;
    return propPanel(Column(
        key: const Key('locoCard'),
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          StageHead('Dampflok',
              action: Text(
                  overflow: TextOverflow.ellipsis,
                  physics
                      ? 'Regler/Bremse bestimmen das Tempo'
                      : 'Tempo von Hand',
                  style: const TextStyle(
                      color: ScColors.textSecondary, fontSize: 11))),
          Row(
              crossAxisAlignment: CrossAxisAlignment.baseline,
              textBaseline: TextBaseline.alphabetic,
              children: [
                Text((v('speed') * 3.6).toStringAsFixed(0),
                    key: const Key('locoKmh'),
                    style: const TextStyle(
                        fontSize: 28,
                        fontWeight: FontWeight.w700,
                        fontFeatures: [FontFeature.tabularFigures()])),
                const Text(' km/h',
                    style: TextStyle(color: ScColors.textSecondary)),
              ]),
          for (final (k, n, a, b, s) in _locoSl)
            if (k != 'sampleMix' || v('nbufs') > 0)
              Opacity(
                opacity: k == 'target' && physics ? 0.45 : 1,
                child: ParamSlider(
                    key: Key('loco:$k'),
                    name: n,
                    value: k == 'target' ? v(k) * 3.6 : v(k),
                    min: a,
                    max: b,
                    step: s,
                    fmt: (x) => k == 'target'
                        ? '${x.round()} km/h'
                        : '${(x * 100).round()} %',
                    onChanged: locked
                        ? null
                        : (x) => cmd(k, k == 'target' ? x / 3.6 : x)),
              ),
          const SizedBox(height: 4),
          Wrap(spacing: 3, runSpacing: 3, children: [
            for (final (k, n) in _locoTg)
              PultKey(n,
                  key: Key('loco:$k'),
                  on: v(k) != 0,
                  onTap: locked ? null : () => cmd(k, v(k) != 0 ? 0 : 1)),
            PultKey('Richtung',
                icon: v('dir') >= 0 ? Icons.arrow_forward : Icons.arrow_back,
                key: const Key('loco:dir'),
                tip: 'Fahrtrichtung auf der Strecke',
                onTap: locked
                    ? null
                    : () => cmd('dir', -(v('dir') == 0 ? 1 : v('dir')))),
            _Whistle(l, id, enabled: !locked),
          ]),
        ]));
  }
}

/// Pfeife: halten pfeift, loslassen hört auf
class _Whistle extends StatefulWidget {
  final StageLink l;
  final String id;
  final bool enabled;
  const _Whistle(this.l, this.id, {required this.enabled});
  @override
  State<_Whistle> createState() => _WhistleState();
}

class _WhistleState extends State<_Whistle> {
  bool _on = false;
  void _set(bool on) {
    if (on == _on || !widget.enabled) return;
    setState(() => _on = on);
    widget.l.send('/obj/${widget.id}/whistle', [on ? 1 : 0]);
    if (on) HapticFeedback.selectionClick();
  }

  @override
  void dispose() {
    if (_on) widget.l.send('/obj/${widget.id}/whistle', [0]);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => Listener(
        key: const Key('loco:whistle'),
        onPointerDown: (_) => _set(true),
        onPointerUp: (_) => _set(false),
        onPointerCancel: (_) => _set(false),
        child: PultKey('Pfeife (halten)',
            icon: Icons.campaign_outlined,
            on: _on,
            onTap: widget.enabled ? () {} : null),
      );
}

/// Abgesetzte Fläche für eine Bedienkarte, damit sie sich vom übrigen Inspektor abhebt
Widget propPanel(Widget child) => Container(
      margin: const EdgeInsets.only(top: 10),
      padding: const EdgeInsets.fromLTRB(8, 0, 8, 8),
      decoration: BoxDecoration(
          color: const Color(0xFF181818),
          borderRadius: BorderRadius.circular(4),
          border: Border.all(color: ScColors.divider)),
      child: child,
    );
