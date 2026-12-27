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

import 'catalog.dart';
import 'media.dart';
import 'soundcheck.dart';
import 'update.dart';
import 'video.dart';
import 'motion.dart';

/// Ein Klangobjekt aus `/state/objs` (17 Felder je Objekt).
class StageObj {
  final String id, src, kind, mode;
  final double x, y, gain, density;
  final bool mute, trig;
  final double width, rev, lpf, hpf, pitch, lfe, doppler;
  const StageObj(this.id, this.src, this.kind, this.mode, this.x, this.y,
      this.gain, this.density, this.mute,
      {this.trig = false,
      this.width = 0,
      this.rev = 1,
      this.lpf = 20000,
      this.hpf = 20,
      this.pitch = 1,
      this.lfe = 0,
      this.doppler = 0});

  bool get isMic => kind == 'mic';

  /// Befehlspfad wie im Browser-Pult: Mikroports unter `/mic/<n>`, sonst `/obj/<id>`
  String get path => isMic ? '/mic/${id.substring(3)}' : '/obj/$id';

  String get srcName {
    if (src.startsWith('in:')) return 'Eingang ${src.substring(3)}';
    return src.replaceFirst('src_', '').replaceFirst('lib:', '');
  }

  /// Wert eines Reglers nach seinem Befehlsnamen (gain, density, width, …)
  double param(String k) => switch (k) {
        'gain' => gain,
        'density' => density,
        'width' => width,
        'rev' => rev,
        'lpf' => lpf,
        'hpf' => hpf,
        'pitch' => pitch,
        'lfe' => lfe,
        'doppler' => doppler,
        _ => 0,
      };
}

/// Lautsprecher aus `/setup/speakers` mit Stand aus `/state/spk`.
class StageSpk {
  final String name, role;
  final double x, y;
  const StageSpk(this.name, this.x, this.y, this.role);
}

/// Zone des Geländes aus `/layout` (area | stage | audience).
class StageZone {
  final String kind, name;
  final double x, y, w, h;
  const StageZone(this.kind, this.name, this.x, this.y, this.w, this.h);
}

/// Laufender Cue aus `/show/state`.
class ActiveCue {
  final String id, state;
  final double el, pre, dur;

  /// in Pause: Klang und Uhr stehen
  final bool hold;

  /// Audio-Datei: Stelle in der Datei (s) und Tempo; −1 = keine Datei
  final double pos, rate;

  /// Playlist: Titel k von n
  final (int, int)? track;
  const ActiveCue(this.id, this.state, this.el, this.pre, this.dur,
      {this.hold = false, this.pos = -1, this.rate = 1, this.track});
}

/// Nachlauf: der Cue nach [id] startet in [of] − [el] Sekunden
class PostWait {
  final String id;
  final double el, of;
  const PostWait(this.id, this.el, this.of);
}

/// Cue-Liste oder Cart (Tafel mit Knöpfen); [id] leer = Hauptliste
class CueList {
  final String id, name;
  final bool cart;
  final int rows, cols;
  const CueList(this.id, this.name,
      {this.cart = false, this.rows = 4, this.cols = 4});
}

/// Befund der Prüfung (`/show/check`) zu einem Cue; [id] leer = betrifft die ganze Show.
class Problem {
  final String id, level, text;
  const Problem(this.id, this.level, this.text);
  bool get isErr => level == 'err';
}

/// Zeile im Protokoll (`/show/entry`): Stufe info | warn | err | cue (Ablauf).
class LogEntry {
  final DateTime at;
  final String level, text;
  const LogEntry(this.at, this.level, this.text);
}

/// Früherer Stand der offenen Show (`/show/versions`).
class ShowVersion {
  final String file;
  final DateTime at;
  final int cues;
  const ShowVersion(this.file, this.at, this.cues);
}

enum LinkStatus { idle, connecting, connected, lost }

class StageLink extends ChangeNotifier
    with MediaLink, VideoLink, CheckLink, UpdateLink {
  // ---------------------------------------------------------------- Verbindung
  @override
  String host = ''; // z. B. 192.168.1.20:8080
  @override
  String pin = '';
  LinkStatus status = LinkStatus.idle;
  String? error;
  WebSocketChannel? _ch;
  StreamSubscription? _sub;
  Timer? _retry, _watch, _soon, _flash;
  bool _wanted = false;

  /// Der Server meldet sich 10-mal je Sekunde. Bleibt er so lange stumm, ist die Verbindung tot, auch wenn das
  /// Betriebssystem das (WLAN weg) erst nach Minuten merkt.
  static const staleAfter = Duration(milliseconds: 2500);
  DateTime _heard = DateTime.now();
  final _same = <String, String>{}; // zuletzt gesehener Stand je Adresse
  bool _first = true; // noch keine Meldung auf dieser Verbindung

  // aus /cfg: Name des Rechners und die Adressen, unter denen er im Netz erreichbar ist
  String serverName = '';
  List<String> addrs = const [];
  int httpPort = 8080;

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
  int undo = 0; // Zahl der rücknehmbaren Änderungen
  int redo = 0;

  /// Liste, in der GO weitergeht ('' = Hauptliste), und Zeiger der anderen Listen
  String list = '';
  Map<String, String> heads = const {};
  List<PostWait> post = const [];

  /// nur für den Lauf: durch Cues scharf/unscharf geschaltet, neues Ziel, auf Zeit geladen (s), schon gelaufen
  Map<String, bool> arm = const {};
  Map<String, String> retarget = const {};
  Map<String, double> loaded = const {};
  Set<String> ran = const {};

  /// Cart, der hier gerade offen ist. Nur an diesem Bedienplatz: GO bleibt bei der Cue-Liste.
  String? cart;
  String get shownList => cart ?? list;

  /// Liste oder Cart zeigen; eine Liste wird damit auch die, in der GO weitergeht
  void showList(String id) {
    if (lists.any((x) => x.id == id && x.cart)) {
      cart = id;
    } else {
      cart = null;
      if (id != list) send('/show/cuelist', [id]);
    }
    notifyListeners();
  }

  /// Gruppen, deren Inhalt an diesem Bedienplatz zugeklappt ist
  final Set<String> folded = {};
  void fold(String id) {
    folded.contains(id) ? folded.remove(id) : folded.add(id);
    notifyListeners();
  }

  /// Show-Modus: Cue-Liste, Szenen und Aufbau sind gegen Änderungen gesperrt, Fahren und Regler gehen weiter
  bool locked = false;

  /// MIDI des Show-Rechners: offener Ausgang und Eingänge
  String midiOut = '';
  List<String> midiIn = const [];
  double _serverT = 0; // Uhr des Servers im letzten Stand

  /// Darf gerade bearbeitet werden?
  bool get canEdit => connected && !standby && !locked;
  bool get canGo => connected && !standby && cue(playhead) != null;

  /// wann zuletzt GO gedrückt wurde (Rückmeldung am Knopf)
  DateTime goAt = DateTime(0);

  /// GO für den Cue, auf dem der Zeiger hier steht. Der Server verwirft es, wenn der Zeiger inzwischen woanders ist
  /// oder das GO wegen schlechter Verbindung zu spät kommt.
  void go() {
    if (!canGo) return;
    goAt = DateTime.now();
    send('/show/go', [playhead, if (_serverT > 0) _serverT]);
    notifyListeners();
    _flash?.cancel();
    _flash = Timer(const Duration(milliseconds: 270), notifyListeners);
  }

  /// Alles, was läuft, anhalten bzw. weiterlaufen lassen ([id]: nur diesen Cue)
  void pause([String id = '']) => send('/show/pause', [if (id.isNotEmpty) id]);
  bool get allHeld => active.isNotEmpty && active.every((a) => a.hold);
  void setLocked(bool on) => send('/show/lock', [on ? 1 : 0]);

  // ---------------------------------------------------------------- Prüfung und Protokoll
  List<Problem> problems = const [];
  List<LogEntry> entries = [];

  /// ungelesene Warnungen und Fehler seit dem letzten Öffnen des Protokolls
  int unread = 0;
  void markRead() {
    if (unread == 0) return;
    unread = 0;
    notifyListeners();
  }

  /// Schlimmster Befund zu einem Cue (Hinweise zählen nicht)
  Problem? problemOf(String id) {
    Problem? w;
    for (final p in problems) {
      if (p.id != id || p.level == 'info') continue;
      if (p.isErr) return p;
      w ??= p;
    }
    return w;
  }

  /// Cue, den die Cue-Ansicht zeigen soll (Sprung aus Prüfung oder Show-Ansicht)
  final ValueNotifier<String> reveal = ValueNotifier('');

  List<ShowVersion> versions = const [];
  void loadVersions() => send('/show/versions');
  void restoreVersion(String file) => send('/show/restore', [file]);

  static LogEntry _entry(List a) => LogEntry(
      DateTime.fromMillisecondsSinceEpoch((a[0] as num).toInt()),
      '${a[1]}',
      '${a[2]}');

  // ---------------------------------------------------------------- Auswahl für den Editor
  /// Klänge (Kennung, Name, Art) aus `/setup/sources`
  List<(String, String, String)> sources = const [];
  List<String> scenes = const [];

  /// Raum-Presets (`/setup/rooms`)
  List<String> rooms = const [];

  /// VST3: Plugin-Liste (`/setup/plugins`: key, name, vendor, category, editor, sidechain) und Stand der Effektketten
  /// (`/state/fx`: je Halter `obj:<id>`, `room`, `ag:<knoten>` eine Liste von Plugins)
  List<Map<String, dynamic>> plugins = const [];
  Map<String, dynamic> fx = const {};

  /// Das Plugin eines Plugin-Knotens (genau eines in seiner Kette)
  Map<String, dynamic>? nodeFx(String id) {
    final c = fx['ag:$id'];
    return c is List && c.isNotEmpty && c.first is Map
        ? (c.first as Map).cast<String, dynamic>()
        : null;
  }

  List<String> seqs = const [];

  /// Marke dieses Bedienplatzes: an ihr erkennt er die selbst angelegten Cues (`/show/added`)
  final String tag = DateTime.now().microsecondsSinceEpoch.toRadixString(36);
  final _added = StreamController<String>.broadcast();
  Stream<String> get added => _added.stream;

  // ---------------------------------------------------------------- Klang
  List<StageObj> objs = const [];
  String scene = '';
  double master = 0;
  double cpu = 0;
  List<double> meters = const [];

  /// neue Pegel: nur die Anzeige der Pegel zeichnet sich neu, nicht die ganze Seite
  final meterTick = ValueNotifier(0);

  // ---------------------------------------------------------------- Bühne
  List<StageSpk> speakers = const [];
  List<double> spkTrim = const [];
  List<bool> spkMute = const [], spkTest = const [];
  List<StageZone> zones = const [];

  /// Hörbezugspunkt des Geländes und Abhörplatz der Kopfhörer-Vorschau (x, y in Metern)
  (double, double) listener = (0, 24);
  (double, double)? monitor;

  /// Objekte, deren Position der Steuergraph bewegt (Verbindung auf `obj:<id>` / `pos`)
  Set<String> driven = const {};

  /// Big-Ben- und Lok-Zustand je Objekt (`/state/bigben`, `/state/loco`), roh wie gesendet
  final Map<String, List> bigbens = {}, locos = {};

  /// zuletzt angeschlagene Glocke je Big-Ben-Objekt: (Glocke, Zeitpunkt) – zum Aufleuchten
  final Map<String, (int, DateTime)> bbStrike = {};

  /// Steuergraph der Szene (Bewegungen). Änderungen über [commitGraph].
  GraphDoc graph = GraphDoc();
  bool _graphReady = false; // erst nach dem ersten Stand vom Server senden
  bool graphBusy = false; // während des Ziehens fremde Stände nicht übernehmen
  int _graphRev = 0;
  Timer? _graphTimer;

  /// Rückgängig für den Graphen – gemeinsam für Graph-Editor und Mischer (Gruppen-Fader)
  final graphUndo = <String>[], graphRedo = <String>[];

  /// Stand vor einer Änderung merken
  void snapGraph() {
    graphUndo.add(graph.toJson());
    if (graphUndo.length > 60) graphUndo.removeAt(0);
    graphRedo.clear();
  }

  /// Geänderten Graphen zeigen und (leicht verzögert, beim Loslassen sofort) an den Server.
  void commitGraph({bool now = false}) {
    driven = graph.driven;
    notifyListeners();
    if (!_graphReady) return;
    _graphTimer?.cancel();
    void push() => send('/graph/set', [graph.toJson(), '$tag:${++_graphRev}']);
    if (now) {
      push();
    } else {
      _graphTimer = Timer(const Duration(milliseconds: 60), push);
    }
  }

  // ---------------------------------------------------------------- Timeline (Endlosschleife des Graphen)
  /// Stand aus `/state/tl` (Sekunden, Länge, läuft) und wann er ankam; [tlNow] rechnet weiter
  double tlT = 0, tlLen = 60;
  bool tlPlaying = false;
  DateTime _tlAt = DateTime.now();

  /// Abspielstelle jetzt (läuft die Schleife, ab der letzten Meldung weitergerechnet)
  double tlNow() {
    if (!tlPlaying || tlLen <= 0) return tlT;
    final dt = DateTime.now().difference(_tlAt).inMicroseconds / 1e6;
    return (tlT + dt) % tlLen;
  }

  void tlPlay(bool on) {
    tlT = tlNow();
    _tlAt = DateTime.now();
    tlPlaying = on;
    send('/tl/play', [on ? 1 : 0]);
    notifyListeners();
  }

  void tlSeek(double t) {
    tlT = t.clamp(0, tlLen).toDouble();
    _tlAt = DateTime.now();
    send('/tl/seek', [tlT]);
    notifyListeners();
  }

  /// Knotenkatalog des Graphen (`/catalog`); null, solange er nicht geladen ist
  Catalog? catalog;

  Future<void> loadCatalog() async {
    try {
      final r = await http
          .get(Uri.parse('http://$host/catalog'))
          .timeout(const Duration(seconds: 3));
      if (r.statusCode != 200) return;
      catalog = Catalog.parse(utf8.decode(r.bodyBytes));
      notifyListeners();
    } catch (_) {}
  }

  /// Raumhall der Szene aus `/state/room`: Name des Presets und die Werte (t60, size, damp, pre, amp)
  String roomName = '';
  Map<String, double> roomP = const {};

  StageObj? obj(String id) {
    for (final o in objs) {
      if (o.id == id) return o;
    }
    return null;
  }

  /// Zonen und Hörbezug vom Server holen (`/layout`); Fehler lassen den alten Stand stehen.
  Future<void> loadLayout() async {
    try {
      final q = pin.isEmpty ? '' : '?pin=${Uri.encodeQueryComponent(pin)}';
      final r = await http
          .get(Uri.parse('http://$host/layout$q'))
          .timeout(const Duration(seconds: 3));
      if (r.statusCode != 200) return;
      setLayout(jsonDecode(r.body) as Map<String, dynamic>);
    } catch (_) {}
  }

  void setLayout(Map<String, dynamic> m) {
    zones = [
      for (final z in (m['zones'] as List?) ?? const [])
        StageZone('${z['kind']}', '${z['name'] ?? ''}', _d(z['x']), _d(z['y']),
            _d(z['w']), _d(z['h']))
    ];
    final li = m['listener'];
    if (li is List && li.length >= 2) listener = (_d(li[0]), _d(li[1]));
    notifyListeners();
  }

  /// Meldungen der Show (`/show/log`) für Hinweise auf dem Bildschirm
  final _log = StreamController<(String, String)>.broadcast();
  Stream<(String, String)> get log => _log.stream;

  bool get connected => status == LinkStatus.connected;

  // Nachschlagewerk zur Show, neu gebaut, sobald eine neue Fassung kommt
  Map? _ixDoc;
  List<Map<String, dynamic>> _cues = const [];
  final _byId = <String, Map<String, dynamic>>{};
  final _byList = <String, List<Map<String, dynamic>>>{};
  List<CueList> _lists = const [];
  void _index() {
    if (identical(_ixDoc, doc)) return;
    _ixDoc = doc;
    _cues = ((doc?['cues'] as List?) ?? const []).cast<Map<String, dynamic>>();
    _byId.clear();
    _byList.clear();
    for (final c in _cues) {
      _byId['${c['id']}'] = c;
    }
    for (final c in _cues) {
      _byList.putIfAbsent(listOf(c), () => []).add(c);
    }
    _lists = [
      const CueList('', 'Hauptliste'),
      for (final x in (doc?['lists'] as List?) ?? const [])
        CueList('${x['id']}', '${x['name'] ?? ''}',
            cart: x['kind'] == 'cart',
            rows: (x['rows'] as num?)?.toInt() ?? 4,
            cols: (x['cols'] as num?)?.toInt() ?? 4)
    ];
  }

  /// alle Cues der Show, über alle Listen
  List<Map<String, dynamic>> get cues {
    _index();
    return _cues;
  }

  Map<String, dynamic>? cue(String id) {
    _index();
    return _byId[id];
  }

  /// Hauptliste, weitere Listen, Carts
  List<CueList> get lists {
    _index();
    return _lists;
  }

  CueList get shown {
    final id = shownList;
    return lists.firstWhere((x) => x.id == id, orElse: () => lists.first);
  }

  List<Map<String, dynamic>> cuesOf(String list) {
    _index();
    return _byList[list] ?? const [];
  }

  /// Cues der gezeigten Liste
  List<Map<String, dynamic>> get listCues => cuesOf(shown.id);

  /// Gruppen über einem Cue, von innen nach außen
  Iterable<Map<String, dynamic>> parents(Map<String, dynamic> c) sync* {
    var g = _byId['${c['group'] ?? ''}'];
    for (var n = 0; g != null && n < 12; n++) {
      yield g;
      g = _byId['${g['group'] ?? ''}'];
    }
  }

  String listOf(Map<String, dynamic> c) {
    var top = c;
    for (final g in parents(c)) {
      top = g;
    }
    return '${top['inlist'] ?? ''}';
  }

  bool inside(Map<String, dynamic> c, String group) =>
      parents(c).any((g) => g['id'] == group);

  /// Wird der Cue von seiner Gruppe gestartet? Dann geht der Zeiger an ihm vorbei.
  bool byGroup(Map<String, dynamic> c) =>
      parents(c).any((g) => g['mode'] != 'first');

  /// scharf? Ein Scharf-/Unscharf-Cue gilt nur für den Lauf und geht vor.
  bool armed(Map<String, dynamic> c) =>
      arm['${c['id']}'] ?? c['armed'] != false;

  ActiveCue? activeOf(String id) {
    for (final a in active) {
      if (a.id == id) return a;
    }
    return null;
  }

  static const _kHost = 'stage_host',
      _kPin = 'stage_pin',
      _kAuto = 'stage_auto';

  Future<void> loadSaved() async {
    final p = await SharedPreferences.getInstance();
    host = p.getString(_kHost) ?? '';
    pin = p.getString(_kPin) ?? '';
    notifyListeners();
    // App mitten in der Show neu gestartet: ohne Zutun wieder verbinden
    if (host.isNotEmpty && p.getBool(_kAuto) == true) await connect(host, pin);
  }

  /// Beim nächsten Start von selbst verbinden? Nur, wenn es zuletzt ging und niemand getrennt hat.
  void _auto(bool on) {
    SharedPreferences.getInstance()
        .then((p) => p.setBool(_kAuto, on), onError: (_) => false);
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
    _auto(false);
    _wanted = false;
    _retry?.cancel();
    _close();
    status = LinkStatus.idle;
    notifyListeners();
  }

  /// Verweis für „Handy verbinden“ (QR-Code): `stagesync://adresse:port?pin=…`
  static String linkUri(String host, String pin) {
    final h = _normHost(host);
    final i = h.lastIndexOf(':');
    return Uri(
            scheme: 'stagesync',
            host: h.substring(0, i),
            port: int.tryParse(h.substring(i + 1)) ?? 8080,
            queryParameters: pin.isEmpty ? null : {'pin': pin})
        .toString();
  }

  /// Verweis aus dem QR-Code lesen → (Adresse:Port, PIN); null, wenn es keiner ist.
  static (String, String)? parseLink(String text) {
    final u = Uri.tryParse(text.trim());
    if (u == null || u.host.isEmpty) return null;
    if (u.scheme != 'stagesync' && u.scheme != 'http') return null;
    return (
      '${u.host}:${u.hasPort ? u.port : 8080}',
      u.queryParameters['pin'] ?? ''
    );
  }

  /// Verweise auf diesen Server für andere Geräte; leer, wenn er nur lokal erreichbar ist.
  List<String> get phoneLinks =>
      [for (final a in addrs) linkUri('$a:$httpPort', pin)];

  /// Andere Show öffnen (Liste in [shows]); der Server schickt danach die neue Show.
  void openShow(String name) => send('/show/open', [name]);

  /// Leere Show anlegen und öffnen; die bisherige wird vorher gesichert.
  void newShow(String name) => send('/show/new', [name]);

  /// Geöffnete Show unter neuem Namen sichern und dort weiterarbeiten.
  void copyShow(String name) => send('/show/saveas', [name]);

  /// Show-Datei löschen (nicht die geöffnete).
  void deleteShow(String name) => send('/show/delete', [name]);

  /// Regel des Servers für Show-Namen; null, wenn der Name geht.
  static String? showNameError(String n) {
    if (n.isEmpty) return 'Name fehlt';
    if (n.length > 40 || !RegExp(r'^[A-Za-z0-9_-]+$').hasMatch(n)) {
      return 'Nur Buchstaben (ohne Umlaute), Ziffern, _ und -, höchstens 40';
    }
    return null;
  }

  // ---------------------------------------------------------------- Einstellungen
  Map<String, dynamic> get settings =>
      (doc?['settings'] as Map?)?.cast<String, dynamic>() ?? const {};
  List<Map<String, dynamic>> get patches => [
        for (final p in (settings['patches'] as List?) ?? const [])
          (p as Map).cast<String, dynamic>()
      ];

  /// Änderung an der Show (add | set | del | move | settings | renumber)
  void op(Map<String, Object?> o) => send('/show/op', [jsonEncode(o)]);

  /// Felder eines Cues ändern
  void setCue(String id, Map<String, Object?> patch) =>
      op({'op': 'set', 'id': id, 'patch': patch});

  void setCues(List<String> ids, Map<String, Object?> patch) => ids.length == 1
      ? setCue(ids.first, patch)
      : op({'op': 'set', 'ids': ids, 'patch': patch});

  /// höchste ganze Cue-Nummer der Show
  int get lastNumber => cues.fold(0, (m, c) {
        final n = double.tryParse('${c['number']}')?.floor() ?? 0;
        return n > m ? n : m;
      });

  /// Je Datei einen Cue anlegen (Ton oder Bild), hinter [after] bzw. im Cart ab Platz [cell]
  void addFileCues(List<String> srcs,
      {String after = '', String? cart, List<int> cells = const []}) {
    if (srcs.isEmpty) return;
    final n = lastNumber;
    op({
      'op': 'paste',
      'after': after,
      if (cart != null) 'list': cart,
      'tag': tag,
      'cues': [
        for (final (i, s) in srcs.indexed)
          {
            'id': 'neu$i',
            'type': hasPicture(s) ? 'video' : 'audio',
            'src': s,
            'route': 'direct',
            'name': mediaTitle(s),
            'number': cart == null ? '${n + 1 + i}' : '',
            if (i < cells.length) 'cell': cells[i],
          }
      ],
    });
  }

  /// Neuen Cue hinter [after] anlegen; die Kennung kommt über [added].
  void addCue(Map<String, Object?> cue, {String after = ''}) =>
      op({'op': 'add', 'cue': cue, 'after': after, 'tag': tag});

  /// Show-Einstellungen ändern (nur die genannten Schlüssel); der Server schickt die Show zurück.
  void setSettings(Map<String, Object?> patch) =>
      op({'op': 'settings', 'patch': patch});

  /// MA3-Befehl zur Probe an ein Ziel schicken, ohne einen Cue anzulegen.
  void testPatch(String id, String cmd) => send('/show/patchtest', [id, cmd]);

  /// Tondatei in die Klangbibliothek des Servers laden. Rückgabe: Kennung (`lib:…`); wirft einen Satz für den Bildschirm.
  Future<String> uploadSound(
      String file, List<int> bytes, String name, String mode) async {
    final http.Response r;
    try {
      r = await http
          .post(
              Uri.parse('http://$host/upload').replace(queryParameters: {
                'file': file,
                'name': name,
                'mode': mode,
                if (pin.isNotEmpty) 'pin': pin
              }),
              body: bytes)
          .timeout(const Duration(minutes: 5));
    } catch (e) {
      throw 'Hochladen abgebrochen: Verbindung zum Server verloren.';
    }
    Map m;
    try {
      m = jsonDecode(utf8.decode(r.bodyBytes)) as Map;
    } catch (_) {
      m = const {};
    }
    if (r.statusCode != 200) {
      throw 'Der Server konnte die Datei nicht übernehmen: ${m['error'] ?? r.statusCode}';
    }
    return '${m['src']}';
  }

  /// Name eines Klangs für die Anzeige
  String soundName(String src) {
    if (src.startsWith('file:')) return src.substring(5);
    for (final s in sources) {
      if (s.$1 == src) return s.$2;
    }
    return src.replaceFirst('src_', '').replaceFirst('lib:', '');
  }

  /// MIDI-Anschlüsse des Show-Rechners: {in: [...], out: [...]}
  Future<Map<String, List<String>>> midiPorts() async {
    try {
      final r = await http
          .get(Uri.parse('http://$host/midiports'))
          .timeout(const Duration(seconds: 3));
      final m = jsonDecode(r.body) as Map<String, dynamic>;
      return {
        for (final k in const ['in', 'out'])
          k: ((m[k] as List?) ?? const []).map((e) => '$e').toList()
      };
    } catch (_) {
      return const {'in': [], 'out': []};
    }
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

  /// Verständlicher Satz statt der Fehlermeldung des Systems
  static String explain(Object e, String host) {
    if (e is String) return e;
    if (e is TimeoutException) {
      return '$host antwortet nicht. Läuft der Server, und ist das Gerät im selben Netz?';
    }
    return 'Unter $host ist kein StageSync-Server erreichbar.';
  }

  /// Endgültig gescheitert (falsche PIN): zurück zur Anmeldung statt endlos neu zu versuchen
  void _giveUp(String why) {
    _auto(false);
    _wanted = false;
    _retry?.cancel();
    _close();
    status = LinkStatus.idle;
    error = why;
    notifyListeners();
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
      if (r.statusCode != 200) throw 'Server antwortet mit ${r.statusCode}';
      final cfg = jsonDecode(r.body) as Map<String, dynamic>;
      if (cfg['pin'] == true && pin.isEmpty) {
        return _giveUp('Dieser Server verlangt eine PIN.');
      }
      final ws = (cfg['ws'] as num?)?.toInt() ?? 8765;
      serverName = cfg['name'] as String? ?? '';
      addrs = ((cfg['addrs'] as List?) ?? const []).cast<String>();
      httpPort = (cfg['http'] as num?)?.toInt() ?? 8080;
      final hostOnly = host.substring(0, host.lastIndexOf(':'));
      final ch = WebSocketChannel.connect(Uri.parse('ws://$hostOnly:$ws'));
      await ch.ready.timeout(const Duration(seconds: 3));
      _ch = ch;
      if (pin.isNotEmpty) ch.sink.add(jsonEncode({'pin': pin}));
      _sub =
          ch.stream.listen(_onText, onDone: _onLost, onError: (_) => _onLost());
      status = LinkStatus.connected;
      _auto(true);
      error = null;
      _heard = DateTime.now();
      _first = true;
      _same.clear();
      _watch = Timer.periodic(const Duration(milliseconds: 500), (_) {
        // beim Verbinden darf der Server länger brauchen (lädt gerade Klänge)
        final max = _first ? const Duration(seconds: 10) : staleAfter;
        if (DateTime.now().difference(_heard) > max) {
          error = 'Der Server antwortet nicht mehr.';
          _close();
          _onLost();
        }
      });
    } catch (e) {
      error = explain(e, host);
      status = LinkStatus.lost;
      _scheduleRetry();
    }
    notifyListeners();
  }

  void _close() {
    _graphReady = false;
    _graphTimer?.cancel();
    _watch?.cancel();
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
  @override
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
    _heard = DateTime.now();
    _first = false;
    // der Server wiederholt den Stand 10-mal je Sekunde: nur Neues einarbeiten
    final addr = m['addr'] as String? ?? '';
    if (addr.startsWith('/state/') && addr != '/state/tl') {
      final bb = addr == '/state/bigben' || addr == '/state/loco';
      final key = bb && a.isNotEmpty ? '$addr ${a[0]}' : addr;
      if (_same[key] == data) return;
      _same[key] = data;
    }
    // viele Meldungen je Sekunde: höchstens 10-mal je Sekunde neu zeichnen (die eigenen Regler zeichnen sich selbst)
    if (handle(addr, a)) {
      _soon ??= Timer(const Duration(milliseconds: 90), () {
        _soon = null;
        notifyListeners();
      });
    }
  }

  /// Eine Meldung einarbeiten; true, wenn sich die Anzeige ändert. Öffentlich für Tests.
  @visibleForTesting
  bool handle(String addr, List a) {
    if (videoMsg(addr, a) case final r?) return r;
    if (checkMsg(addr, a) case final r?) return r;
    if (updateMsg(addr, a) case final r?) return r;
    switch (addr) {
      case '/show/doc':
        doc = jsonDecode(a[0] as String) as Map<String, dynamic>;
        if (cart != null && !lists.any((x) => x.id == cart)) cart = null;
        return true;
      case '/show/state':
        final s = jsonDecode(a[0] as String) as Map<String, dynamic>;
        // die Uhr des Servers läuft immer; steht sonst alles still, gibt es nichts neu zu zeichnen
        _serverT = _d(s.remove('t') ?? 0);
        final text = jsonEncode(s);
        if (_same[addr] == text) return false;
        _same[addr] = text;
        playhead = s['playhead'] as String? ?? '';
        locked = s['locked'] == true;
        final out = (s['out'] as Map?) ?? const {};
        midiOut = '${out['midiOut'] ?? ''}';
        midiIn = ((out['midiIn'] as List?) ?? const []).cast<String>();
        standby = s['standby'] == true;
        role = s['role'] as String? ?? 'main';
        tc = s['tc'] as String? ?? '';
        undo = (s['undo'] as num?)?.toInt() ?? 0;
        peers = ((s['peers'] as List?) ?? const []).cast<String>();
        active = ((s['active'] as List?) ?? const []).map((e) {
          final x = e as Map<String, dynamic>;
          return ActiveCue(x['id'] as String, x['state'] as String? ?? 'run',
              _d(x['el']), _d(x['pre']), _d(x['dur']),
              hold: x['hold'] == true,
              pos: x['pos'] == null ? -1 : _d(x['pos']),
              rate: x['rate'] == null ? 1 : _d(x['rate']),
              track: switch (x['track']) {
                [num k, num n] => (k.toInt(), n.toInt()),
                _ => null
              });
        }).toList();
        redo = (s['redo'] as num?)?.toInt() ?? 0;
        list = '${s['list'] ?? ''}';
        heads = {
          for (final e in ((s['heads'] as Map?) ?? const {}).entries)
            '${e.key}': '${e.value}'
        };
        post = [
          for (final p in (s['post'] as List?) ?? const [])
            PostWait('${p['id']}', _d(p['el']), _d(p['of']))
        ];
        arm = {
          for (final e in ((s['arm'] as Map?) ?? const {}).entries)
            '${e.key}': e.value == true
        };
        retarget = {
          for (final e in ((s['retarget'] as Map?) ?? const {}).entries)
            '${e.key}': '${e.value}'
        };
        loaded = {
          for (final e in ((s['loaded'] as Map?) ?? const {}).entries)
            '${e.key}': _d(e.value)
        };
        ran = {for (final x in (s['ran'] as List?) ?? const []) '$x'};
        stateAt = DateTime.now();
        return true;
      case '/auth/fail':
        _giveUp('Die PIN ist falsch.');
        return false;
      case '/show/check':
        problems = [
          for (final p in jsonDecode(a[0] as String) as List)
            Problem('${p['id']}', '${p['level']}', '${p['text']}')
        ];
        return true;
      case '/show/entries':
        entries = [
          for (final e in jsonDecode(a[0] as String) as List) _entry(e as List)
        ];
        return true;
      case '/show/entry':
        final e = _entry(a);
        entries.add(e);
        if (entries.length > 500) entries.removeRange(0, 100);
        if (e.level == 'err' || e.level == 'warn') unread++;
        return true;
      case '/show/media':
        setMedia(jsonDecode(a[0] as String) as List);
        return true;
      case '/show/versions':
        versions = [
          for (final v in jsonDecode(a[0] as String) as List)
            ShowVersion(
                '${v['file']}',
                DateTime.fromMillisecondsSinceEpoch((v['at'] as num).toInt()),
                (v['cues'] as num).toInt())
        ];
        return true;
      case '/show/list':
        shows = a.map((e) => e.toString()).toList();
        return true;
      case '/show/added':
        if (a.length >= 2 && a[1] == tag) _added.add(a[0].toString());
        return false;
      case '/setup/sources':
        sources = [
          for (var i = 0; i + 2 < a.length; i += 3)
            (a[i].toString(), a[i + 1].toString(), a[i + 2].toString())
        ];
        return true;
      case '/setup/rooms':
        rooms = a.map((e) => e.toString()).toList();
        return true;
      case '/setup/scenes':
        scenes = a.map((e) => e.toString()).toList();
        return true;
      case '/setup/plugins':
        try {
          plugins = [
            for (final p in jsonDecode(a[0] as String) as List)
              (p as Map).cast<String, dynamic>()
          ];
        } catch (_) {
          return false;
        }
        return true;
      case '/state/tl':
        // nur Laufen/Länge lösen ein Neuzeichnen aus; die Stelle rechnet [tlNow] weiter
        final was = (tlPlaying, tlLen);
        tlT = gnum(a[0]);
        tlLen = gnum(a[1], 60);
        tlPlaying = gnum(a[2]) > 0;
        _tlAt = DateTime.now();
        return was != (tlPlaying, tlLen);
      case '/state/fx':
        try {
          fx = (jsonDecode(a[0] as String) as Map).cast<String, dynamic>();
        } catch (_) {
          return false;
        }
        return true;
      case '/setup/seqs':
        seqs = a.map((e) => e.toString()).toList();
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
              _d(a[i + 7]) != 0,
              trig: _d(a[i + 8]) != 0,
              width: _d(a[i + 9]),
              rev: _d(a[i + 10]),
              lpf: _d(a[i + 11]),
              hpf: _d(a[i + 12]),
              pitch: _d(a[i + 13]),
              lfe: _d(a[i + 14]),
              doppler: _d(a[i + 16])));
        }
        objs = out;
        return true;
      case '/state/bigben':
        if (a.length >= 14) bigbens[a[0].toString()] = a.sublist(1);
        return true;
      case '/state/loco':
        if (a.length >= 14) locos[a[0].toString()] = a.sublist(1);
        return true;
      case '/bigben/strike':
        if (a.length >= 2) {
          bbStrike[a[0].toString()] = (_d(a[1]).toInt(), DateTime.now());
        }
        return true;
      case '/state/meta':
        final was = (scene, master, monitor);
        scene = a.isNotEmpty ? a[0].toString() : '';
        master = a.length > 2 ? _d(a[2]) : master;
        if (a.length > 5) monitor = (_d(a[4]), _d(a[5]));
        cpu = a.length > 6 ? _d(a[6]) : cpu;
        // die Rechenlast schwankt ständig: sie wird mit der Uhr zusammen neu gezeichnet
        return was != (scene, master, monitor);
      case '/setup/speakers':
        speakers = [
          for (var i = 0; i + 3 < a.length; i += 4)
            StageSpk(a[i].toString(), _d(a[i + 1]), _d(a[i + 2]),
                a[i + 3].toString())
        ];
        loadLayout(); // die Zonen gehören zum selben Layout
        return true;
      case '/state/spk':
        final n = a.length ~/ 3;
        spkTrim = [for (var i = 0; i < n; i++) _d(a[i])];
        spkMute = [for (var i = n; i < 2 * n; i++) _d(a[i]) != 0];
        spkTest = [for (var i = 2 * n; i < 3 * n; i++) _d(a[i]) != 0];
        return true;
      case '/graph/state':
        final from = a.length > 1 ? '${a[1]}' : '';
        if (from.startsWith('$tag:')) {
          _graphReady = true; // eigenes Echo
          return false;
        }
        if (graphBusy) return false;
        try {
          graph = GraphDoc.parse(a[0] as String);
        } catch (_) {
          return false;
        }
        _graphReady = true;
        driven = graph.driven;
        return true;
      case '/state/room':
        try {
          final m = jsonDecode(a[0] as String) as Map<String, dynamic>;
          roomName = '${m['name'] ?? ''}';
          roomP = {
            for (final e in ((m['p'] as Map?) ?? const {}).entries)
              '${e.key}': _d(e.value)
          };
        } catch (_) {
          return false;
        }
        return true;
      case '/meters':
        meters = a.map(_d).toList();
        meterTick.value++;
        return false;
    }
    return false;
  }

  static double _d(Object? v) =>
      v is num ? v.toDouble() : double.tryParse('$v') ?? 0;

  @override
  void dispose() {
    _wanted = false;
    _retry?.cancel();
    _soon?.cancel();
    _flash?.cancel();
    _close();
    reveal.dispose();
    meterTick.dispose();
    _log.close();
    _added.close();
    super.dispose();
  }
}

final stageLinkProvider =
    ChangeNotifierProvider<StageLink>((ref) => StageLink()..loadSaved());
