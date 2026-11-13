// Knotenkatalog des Graphen, wie ihn der Server unter `/catalog` ausliefert (Quelle: core/src/catalog.json).
// Aus ihm baut der Graph-Editor Knoten, Anschlüsse und Felder – die App kennt selbst keine Knotenarten.
import 'dart:convert';

double? _n(Object? v) => v is num ? v.toDouble() : null;

/// Anschluss eines Knotens oder Ziels. Zahlen-Eingänge tragen Vorgabe und Bereich für das Feld im Knoten.
class SockDef {
  final String key, type, name, unit, fmt, group, tip;
  final double? def, min, max;
  final double step;
  final bool log;
  const SockDef(this.key, this.type, this.name,
      {this.def,
      this.min,
      this.max,
      this.step = 0.1,
      this.unit = '',
      this.fmt = '',
      this.group = '',
      this.tip = '',
      this.log = false});

  factory SockDef.from(Map m) =>
      SockDef('${m['k']}', '${m['t']}', '${m['name']}',
          def: _n(m['def']),
          min: _n(m['min']),
          max: _n(m['max']),
          step: _n(m['step']) ?? 0.1,
          unit: '${m['unit'] ?? ''}',
          fmt: '${m['fmt'] ?? ''}',
          group: '${m['group'] ?? ''}',
          tip: '${m['tip'] ?? ''}',
          log: m['log'] == true);

  bool get isNum => type == 'num';
  bool get ranged => min != null && max != null;

  /// Anzeige eines Werts mit Einheit
  String show(double v) => switch (fmt) {
        'db' => '${v.toStringAsFixed(1)} dB',
        'pct' => '${(v * 100).round()} %',
        'hz' => _hz(v),
        'x' => '×${v.toStringAsFixed(2)}',
        'm' => '${v.toStringAsFixed(1)} m',
        's' => '${v.toStringAsFixed(2)} s',
        'ms' => '${(v * 1000).round()} ms',
        _ => unit == 'Hz'
            ? _hz(v)
            : '${trimNum(v)}${unit.isEmpty ? '' : ' $unit'}',
      };
}

String _hz(double v) =>
    v >= 1000 ? '${(v / 1000).toStringAsFixed(1)} kHz' : '${v.round()} Hz';

/// Zahl ohne überflüssige Nachkommastellen (höchstens drei)
String trimNum(double v) {
  var s = v.toStringAsFixed(3);
  if (s.contains('.')) {
    s = s.replaceFirst(RegExp(r'0+$'), '').replaceFirst(RegExp(r'\.$'), '');
  }
  return s == '-0' ? '0' : s;
}

/// Einstellung ohne Anschluss: Zahl, Schalter, Auswahl oder Objekt.
class ParamDef {
  final String key, kind, name, unit;
  final Object? def;
  final double? min, max;
  final double step;
  final Map<String, String> options;
  const ParamDef(this.key, this.kind, this.name, this.def,
      {this.min,
      this.max,
      this.step = 0.1,
      this.unit = '',
      this.options = const {}});

  factory ParamDef.from(Map m) =>
      ParamDef('${m['k']}', '${m['kind']}', '${m['name']}', m['def'],
          min: _n(m['min']),
          max: _n(m['max']),
          step: _n(m['step']) ?? 0.1,
          unit: '${m['unit'] ?? ''}',
          options: {
            for (final e in ((m['options'] as Map?) ?? const {}).entries)
              '${e.key}': '${e.value}'
          });

  /// als Anschluss-Beschreibung, damit dasselbe Zahlenfeld beide zeigen kann
  SockDef get asSock => SockDef(key, 'num', name,
      def: _n(def), min: min, max: max, step: step, unit: unit);
}

class NodeDef {
  final String type, name, cat, tip;
  final List<SockDef> ins, outs;
  final List<ParamDef> params;

  /// bearbeitet jede Stimme einzeln (Klänge behalten ihre Position); sonst mischt der Knoten zu einer Summe
  final bool voices;
  const NodeDef(this.type, this.name, this.cat, this.tip, this.ins, this.outs,
      this.params,
      {this.voices = false});

  factory NodeDef.from(String type, Map m) => NodeDef(
        type,
        '${m['name']}',
        '${m['cat'] ?? ''}',
        '${m['tip'] ?? ''}',
        [
          for (final s in (m['ins'] as List?) ?? const [])
            SockDef.from(s as Map)
        ],
        [
          for (final s in (m['outs'] as List?) ?? const [])
            SockDef.from(s as Map)
        ],
        [
          for (final s in (m['params'] as List?) ?? const [])
            ParamDef.from(s as Map)
        ],
        voices: m['voices'] == true,
      );

  bool get isSound => cat == 'Ton';
  SockDef? input(String k) {
    for (final s in ins) {
      if (s.key == k) return s;
    }
    return null;
  }

  SockDef? output(String k) {
    for (final s in outs) {
      if (s.key == k) return s;
    }
    return null;
  }

  /// Vorgabewerte für einen neuen Knoten
  Map<String, dynamic> get defaults => {
        for (final s in ins)
          if (s.def != null) s.key: s.def,
        for (final p in params)
          if (p.def != null) p.key: p.def,
      };
}

class Catalog {
  final List<String> cats;
  final Map<String, NodeDef> nodes;

  /// feste Ziele: `obj`, `mic`, `room`, `out`, `master`
  final Map<String, NodeDef> targets;
  const Catalog(this.cats, this.nodes, this.targets);

  factory Catalog.parse(String json) {
    final m = jsonDecode(json) as Map<String, dynamic>;
    return Catalog(
      [for (final c in (m['cats'] as List?) ?? const []) '$c'],
      {
        for (final e in ((m['nodes'] as Map?) ?? const {}).entries)
          '${e.key}': NodeDef.from('${e.key}', e.value as Map)
      },
      {
        for (final e in ((m['targets'] as Map?) ?? const {}).entries)
          '${e.key}': NodeDef.from('${e.key}', e.value as Map)
      },
    );
  }
}
