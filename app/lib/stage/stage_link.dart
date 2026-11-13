// Verbindung zum Rust-Server (stageserver): WebSocket im Format der Brücke {"addr", "args"}.
// Ersetzt die gRPC-Anbindung an den alten Go-Server. Hält den letzten Stand von Show und Klang,
// damit die Bildschirme nur lesen und Befehle schicken.
import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:http/http.dart' as http;
import 'package:shared_preferences/shared_preferences.dart';
import 'package:web_socket_channel/web_socket_channel.dart';

/// Ein Klangobjekt aus `/state/objs` (17 Felder je Objekt).
class StageObj {
  final String id, src, kind, mode;
  final double x, y, gain, density;
  final bool mute;
  const StageObj(this.id, this.src, this.kind, this.mode, this.x, this.y,
      this.gain, this.density, this.mute);

  /// Befehlspfad wie im Browser-Pult: Mikroports unter `/mic/<n>`, sonst `/obj/<id>`
  String get path => kind == 'mic' ? '/mic/${id.substring(3)}' : '/obj/$id';

  String get srcName {
    if (src.startsWith('in:')) return 'Eingang ${src.substring(3)}';
    return src.replaceFirst('src_', '').replaceFirst('lib:', '');
  }
}

/// Laufender Cue aus `/show/state`.
class ActiveCue {
  final String id, state;
  final double el, pre, dur;
  const ActiveCue(this.id, this.state, this.el, this.pre, this.dur);
}

enum LinkStatus { idle, connecting, connected, lost }

class StageLink extends ChangeNotifier {
  // ---------------------------------------------------------------- Verbindung
  String host = ''; // z. B. 192.168.1.20:8080
  String pin = '';
  LinkStatus status = LinkStatus.idle;
  String? error;
  WebSocketChannel? _ch;
  StreamSubscription? _sub;
  Timer? _retry;
  bool _wanted = false;

  // ---------------------------------------------------------------- Show
  Map<String, dynamic>? doc; // {name, settings, cues}
  String playhead = '';
  List<ActiveCue> active = const [];
  bool standby = false;
  String role = 'main';
  List<String> peers = const [];
  String tc = '';
  DateTime stateAt = DateTime.now();
  List<String> shows = const [];

  // ---------------------------------------------------------------- Klang
  List<StageObj> objs = const [];
  String scene = '';
  double master = 0;
  double cpu = 0;
  List<double> meters = const [];

  /// Meldungen der Show (`/show/log`) für Hinweise auf dem Bildschirm
  final _log = StreamController<(String, String)>.broadcast();
  Stream<(String, String)> get log => _log.stream;

  bool get connected => status == LinkStatus.connected;
  List<Map<String, dynamic>> get cues =>
      ((doc?['cues'] as List?) ?? const []).cast<Map<String, dynamic>>();
  Map<String, dynamic>? cue(String id) {
    for (final c in cues) {
      if (c['id'] == id) return c;
    }
    return null;
  }

  ActiveCue? activeOf(String id) {
    for (final a in active) {
      if (a.id == id) return a;
    }
    return null;
  }

  static const _kHost = 'stage_host', _kPin = 'stage_pin';

  Future<void> loadSaved() async {
    final p = await SharedPreferences.getInstance();
    host = p.getString(_kHost) ?? '';
    pin = p.getString(_kPin) ?? '';
    notifyListeners();
  }

  /// Mit dem Server verbinden: `/cfg` über HTTP liefert den WebSocket-Port.
  Future<void> connect(String h, String p) async {
    host = _normHost(h);
    pin = p.trim();
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(_kHost, host);
    await prefs.setString(_kPin, pin);
    _wanted = true;
    await _open();
  }

  void disconnect() {
    _wanted = false;
    _retry?.cancel();
    _close();
    status = LinkStatus.idle;
    notifyListeners();
  }

  /// Zum anderen Rechner wechseln (Haupt/Backup), Adresse aus `peers`.
  Future<void> hopToPeer() async {
    if (peers.isEmpty) return;
    await connect(peers.first, pin);
  }

  static String _normHost(String h) {
    var s = h.trim().replaceFirst(RegExp(r'^https?://'), '');
    s = s.split('/').first;
    if (!s.contains(':')) s = '$s:8080';
    return s;
  }

  Future<void> _open() async {
    _retry?.cancel();
    _close();
    status = status == LinkStatus.connected
        ? LinkStatus.lost
        : LinkStatus.connecting;
    notifyListeners();
    try {
      final q = pin.isEmpty ? '' : '?pin=${Uri.encodeQueryComponent(pin)}';
      final r = await http
          .get(Uri.parse('http://$host/cfg$q'))
          .timeout(const Duration(seconds: 3));
      if (r.statusCode == 403) throw 'PIN fehlt oder ist falsch';
      if (r.statusCode != 200) throw 'Server antwortet mit ${r.statusCode}';
      final cfg = jsonDecode(r.body) as Map<String, dynamic>;
      final ws = (cfg['ws'] as num?)?.toInt() ?? 8765;
      final hostOnly = host.substring(0, host.lastIndexOf(':'));
      final ch = WebSocketChannel.connect(Uri.parse('ws://$hostOnly:$ws'));
      await ch.ready.timeout(const Duration(seconds: 3));
      _ch = ch;
      if (pin.isNotEmpty) ch.sink.add(jsonEncode({'pin': pin}));
      _sub =
          ch.stream.listen(_onText, onDone: _onLost, onError: (_) => _onLost());
      status = LinkStatus.connected;
      error = null;
    } catch (e) {
      error = e.toString();
      status = LinkStatus.lost;
      _scheduleRetry();
    }
    notifyListeners();
  }

  void _close() {
    _sub?.cancel();
    _sub = null;
    _ch?.sink.close();
    _ch = null;
  }

  void _onLost() {
    if (status == LinkStatus.idle) return;
    status = LinkStatus.lost;
    notifyListeners();
    _scheduleRetry();
  }

  void _scheduleRetry() {
    if (!_wanted) return;
    _retry?.cancel();
    _retry = Timer(const Duration(seconds: 1), _open);
  }

  /// Befehl an den Server
  void send(String addr, [List<Object?> args = const []]) {
    final ch = _ch;
    if (ch == null || !connected) return;
    ch.sink.add(jsonEncode({'addr': addr, 'args': args}));
  }

  // ---------------------------------------------------------------- Eingang
  void _onText(dynamic data) {
    if (data is! String) return;
    final Map<String, dynamic> m;
    try {
      m = jsonDecode(data) as Map<String, dynamic>;
    } catch (_) {
      return;
    }
    final a = (m['args'] as List?) ?? const [];
    if (handle(m['addr'] as String? ?? '', a)) notifyListeners();
  }

  /// Eine Meldung einarbeiten; true, wenn sich die Anzeige ändert. Öffentlich für Tests.
  @visibleForTesting
  bool handle(String addr, List a) {
    switch (addr) {
      case '/show/doc':
        doc = jsonDecode(a[0] as String) as Map<String, dynamic>;
        return true;
      case '/show/state':
        final s = jsonDecode(a[0] as String) as Map<String, dynamic>;
        playhead = s['playhead'] as String? ?? '';
        standby = s['standby'] == true;
        role = s['role'] as String? ?? 'main';
        tc = s['tc'] as String? ?? '';
        peers = ((s['peers'] as List?) ?? const []).cast<String>();
        active = ((s['active'] as List?) ?? const []).map((e) {
          final x = e as Map<String, dynamic>;
          return ActiveCue(x['id'] as String, x['state'] as String? ?? 'run',
              _d(x['el']), _d(x['pre']), _d(x['dur']));
        }).toList();
        stateAt = DateTime.now();
        return true;
      case '/show/list':
        shows = a.map((e) => e.toString()).toList();
        return true;
      case '/show/log':
        if (a.length >= 2) _log.add((a[0].toString(), a[1].toString()));
        return false;
      case '/state/objs':
        final out = <StageObj>[];
        for (var i = 0; i + 16 < a.length; i += 17) {
          out.add(StageObj(
              a[i].toString(),
              a[i + 1].toString(),
              a[i + 2].toString(),
              a[i + 15].toString(),
              _d(a[i + 3]),
              _d(a[i + 4]),
              _d(a[i + 5]),
              _d(a[i + 6]),
              _d(a[i + 7]) != 0));
        }
        objs = out;
        return true;
      case '/state/meta':
        scene = a.isNotEmpty ? a[0].toString() : '';
        master = a.length > 2 ? _d(a[2]) : master;
        cpu = a.length > 6 ? _d(a[6]) : cpu;
        return true;
      case '/meters':
        meters = a.map(_d).toList();
        return true;
    }
    return false;
  }

  static double _d(Object? v) =>
      v is num ? v.toDouble() : double.tryParse('$v') ?? 0;

  @override
  void dispose() {
    _wanted = false;
    _retry?.cancel();
    _close();
    _log.close();
    super.dispose();
  }
}

final stageLinkProvider =
    ChangeNotifierProvider<StageLink>((ref) => StageLink()..loadSaved());
