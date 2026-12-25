//! Showrunner: Cue-Liste nach QLab-Vorbild. Portiert aus `tools/cues.py`.
//!
//! Unterschied zur Python-Fassung: keine Uhr, keine Aufgaben, keine Dateien. Der Wirt ruft `command`/`tick` mit der
//! aktuellen Zeit auf und holt die Ausgaben mit `take_out` ab. Dadurch läuft die Maschine überall gleich und ist
//! ohne Wartezeiten testbar. Befehle an die Klang-Ebene (`Out::Engine`) behalten die Adressen des alten Pults
//! (`/cue/add`, `/scene/load`, `/obj/<id>/gain` …).

mod check;
mod cue;
mod edit;
mod file;
mod pic;
mod play;

pub use cue::{clean_cue, day_time, default_settings, msc_bytes, normalize, parse_args, tc_frames, Cue};
pub use file::{variant, Saved};
pub use pic::{shape, Kind, PIC};

use crate::player::{segments, Player, Step, SILENT};
use cue::{b, s};
use serde_json::{json, Map, Value};
use std::collections::HashMap;

#[derive(Clone, Debug, PartialEq)]
pub enum Val {
    I(i64),
    F(f64),
    S(String),
}

#[derive(Clone, Debug, PartialEq)]
pub enum Out {
    /// Befehl an die Klang-Ebene
    Engine { addr: String, args: Vec<Val> },
    /// OSC an ein fremdes Gerät (auch grandMA3)
    Osc { host: String, port: u16, addr: String, args: Vec<Val> },
    /// rohe MIDI-Bytes (SysEx mit F0/F7)
    Midi { bytes: Vec<u8> },
    Log { level: String, text: String },
    /// neuer Cue angelegt (id, Marke des Bedienplatzes)
    Added { id: String, tag: String },
    /// Transport-Befehl zum Spiegeln an den Backup-Rechner
    Mirror { addr: String, args: Vec<Val> },
}

enum After {
    Nothing,
    Remove(String),
    FadeDone { stop: bool, target: String, obj: String, own_obj: bool },
}

struct Active {
    id: String,
    serial: u64,
    cue: Cue,
    chain: bool,
    /// "pre" oder "run"
    state: &'static str,
    t0: f64,
    pre: f64,
    /// 0 = sofort fertig, > 0 = Länge, -1 = offen
    dur: f64,
    started: bool,
    /// nächster Schritt fällig; None = läuft, bis jemand anhält
    due: Option<f64>,
    /// in Pause seit (Zeitpunkt, Rest bis zum nächsten Schritt)
    hold: Option<(f64, Option<f64>)>,
    after: After,
    /// Einstieg: so viele Sekunden sind schon vorbei (Laden auf Zeit)
    off: f64,
    /// Einblendzeit statt der des Cues (Überblendung in einer Playlist)
    fade_in: Option<f64>,
    /// Audio-Datei: wo sie steht
    player: Option<Player>,
    /// Sekunden der Originaldatei je Sekunde der gespielten Fassung
    scale: f64,
    /// Gruppe: läuft, bis in ihr nichts mehr läuft
    live: bool,
    list: Option<Playlist>,
    /// Film steht am Ende auf dem letzten Bild
    frozen: bool,
}

/// laufende Playlist-Gruppe
struct Playlist {
    order: Vec<String>,
    k: usize,
}

/// „nächster startet mit“ nach dem Nachlauf
struct Pending {
    at: f64,
    from: f64,
    cue: Cue,
    hold: Option<f64>,
}

/// Devamp mit „nächsten Cue starten“: wartet auf das Ende des Durchgangs
struct Handoff {
    /// Devamp-Cue, dessen Nachfolger startet
    cue: Cue,
    target: String,
}

struct RateFade {
    id: String,
    from: f64,
    to: f64,
    t0: f64,
    sec: f64,
    next: f64,
}

struct MasterFade {
    cue: String,
    from: f64,
    to: f64,
    t0: f64,
    sec: f64,
    steps: u32,
    sent: u32,
}

pub struct Runner {
    pub doc: Value,
    pub playhead: String,
    pub standby: bool,
    pub master: f64,
    pub tc: String,
    active: Vec<Active>,
    aux: Vec<MasterFade>,
    undo: Vec<String>,
    library: HashMap<String, (String, f64)>,
    tc_last: Option<i64>,
    serial: u64,
    out: Vec<Out>,
    /// Zeitpunkt je Ausgabe (gedachte Zeit, zu der sie fällig war)
    out_t: Vec<f64>,
    clock: f64,
    doc_dirty: bool,
    state_dirty: bool,
    /// Show-Modus: die Cue-Liste ist gegen Änderungen gesperrt, Fahren geht weiter
    pub locked: bool,
    /// Doppel-GO-Schutz in s, wenn die Show nichts anderes einstellt (`settings.goLock`)
    pub go_lock: f64,
    last_go: f64,
    /// Ablauf für das Protokoll: was wann gestartet und angehalten wurde
    journal: Vec<String>,
    redo: Vec<String>,
    pend: Vec<Pending>,
    hand: Vec<Handoff>,
    rates: Vec<RateFade>,
    /// Audio-Dateien der Show: Name → Länge in s
    media: HashMap<String, f64>,
    /// Filme und Bilder unter ihnen
    kinds: HashMap<String, Kind>,
    layers: Vec<pic::Layer>,
    /// geladen mit Einstieg (Cue → s, negativ = vom Ende)
    loaded: HashMap<String, f64>,
    /// nur für diesen Lauf: scharf/unscharf und Ziele, von Cues geändert; nie in der Show-Datei
    arm: HashMap<String, bool>,
    retarget: HashMap<String, String>,
    /// Cues, die schon einmal gelaufen sind (zweite Farbe)
    ran: Vec<String>,
    /// Zufallsgruppen: was in dieser Runde schon dran war
    drawn: HashMap<String, Vec<String>>,
    rng: u64,
    /// Ducking: zuletzt gemeldete Absenkung je Audio-Cue
    ducked: HashMap<String, f64>,
    /// angezeigte Cue-Liste („“ = Hauptliste) und die Zeiger der anderen
    pub cur: String,
    heads: HashMap<String, String>,
    day_last: Option<i64>,
    /// ab dann nachsehen, ob Gruppen leer gelaufen sind
    settle: Option<f64>,
    /// Übergangszeit der letzten Absenkung
    duck_sec: f64,
}

/// So lange blendet die Klang-Ebene einen Klang aus, bevor er in der Pause steht (s)
const HOLD_FADE: f64 = 0.15;

/// So viele Schritte zum selben Zeitpunkt sind kein Ablauf mehr, sondern Cues, die sich im Kreis starten
const LOOP_LIMIT: u32 = 2000;

impl Runner {
    pub fn new() -> Runner {
        let mut r = Runner {
            doc: Value::Null,
            playhead: String::new(),
            standby: false,
            master: 0.0,
            tc: String::new(),
            active: Vec::new(),
            aux: Vec::new(),
            undo: Vec::new(),
            library: HashMap::new(),
            tc_last: None,
            serial: 0,
            out: Vec::new(),
            out_t: Vec::new(),
            clock: 0.0,
            doc_dirty: true,
            state_dirty: true,
            locked: false,
            go_lock: 0.0,
            last_go: f64::NEG_INFINITY,
            journal: Vec::new(),
            redo: Vec::new(),
            pend: Vec::new(),
            hand: Vec::new(),
            rates: Vec::new(),
            media: HashMap::new(),
            kinds: HashMap::new(),
            layers: Vec::new(),
            loaded: HashMap::new(),
            arm: HashMap::new(),
            retarget: HashMap::new(),
            ran: Vec::new(),
            drawn: HashMap::new(),
            rng: 0x9E3779B97F4A7C15,
            ducked: HashMap::new(),
            cur: String::new(),
            heads: HashMap::new(),
            day_last: None,
            settle: None,
            duck_sec: 1.0,
        };
        r.doc = normalize(&json!({}), "show");
        r
    }

    // ------------------------------------------------------------ Wirt
    /// Klangbibliothek: Inhalt von samples/lib/index.json ({"sounds": {id: {"mode", "seconds", …}}}).
    pub fn set_library(&mut self, index_json: &str) -> Result<(), String> {
        let v: Value = serde_json::from_str(index_json).map_err(|e| e.to_string())?;
        self.library.clear();
        if let Some(m) = v.get("sounds").and_then(Value::as_object) {
            for (k, e) in m {
                let mode = e.get("mode").and_then(Value::as_str).unwrap_or("loop").to_string();
                let dur = e.get("seconds").and_then(Value::as_f64).unwrap_or(0.0);
                self.library.insert(k.clone(), (mode, dur));
            }
        }
        Ok(())
    }

    /// Show öffnen (Inhalt einer Show-Datei). Laufende Cues werden angehalten.
    pub fn open(&mut self, json: &str, name: &str, now: f64) -> Result<(), String> {
        self.clock = now;
        let d: Value = serde_json::from_str(json).map_err(|e| e.to_string())?;
        self.stop_all(Some(0.1), now);
        self.doc = normalize(&d, name);
        self.cur.clear();
        self.heads.clear();
        self.playhead = self.first_id();
        self.undo.clear();
        self.redo.clear();
        // was nur für den Lauf galt, gehört nicht zur neuen Show
        self.arm.clear();
        self.retarget.clear();
        self.loaded.clear();
        self.drawn.clear();
        self.ran.clear();
        self.changed();
        Ok(())
    }

    /// Stand vom Hauptrechner übernehmen (Backup): Zeiger bleibt, wenn es den Cue noch gibt.
    pub fn load_doc(&mut self, json: &str) -> Result<(), String> {
        let d: Value = serde_json::from_str(json).map_err(|e| e.to_string())?;
        let name = d.get("name").and_then(Value::as_str).unwrap_or("show").to_string();
        self.doc = normalize(&d, &name);
        self.fix_heads();
        self.changed();
        Ok(())
    }

    pub fn doc_json(&self) -> String {
        self.doc.to_string()
    }

    /// Früheren Stand derselben Show einspielen; lässt sich rückgängig machen. Laufende Cues laufen weiter.
    pub fn replace_doc(&mut self, json: &str, now: f64) -> Result<(), String> {
        let before = self.doc.to_string();
        let mut d: Value = serde_json::from_str(json).map_err(|e| e.to_string())?;
        d["name"] = self.doc["name"].clone();
        // neue Cues dürfen keine Kennung bekommen, die es im heutigen Stand schon gibt
        let next = d["next"].as_i64().unwrap_or(1).max(self.doc["next"].as_i64().unwrap_or(1));
        d["next"] = json!(next);
        // was läuft und im alten Stand nicht vorkommt, ließe sich danach nicht mehr anhalten
        let keep = |id: &str| d["cues"].as_array().is_some_and(|l| l.iter().any(|c| c["id"].as_str() == Some(id)));
        let gone: Vec<String> = self.active.iter().map(|a| a.id.clone()).filter(|id| !keep(id)).collect();
        for id in gone {
            self.stop(&id, 0.5, now);
        }
        self.load_doc(&d.to_string())?;
        self.push_undo(before);
        Ok(())
    }

    fn push_undo(&mut self, before: String) {
        self.redo.clear();
        self.undo.push(before);
        let n = self.undo.len();
        if n > 60 {
            self.undo.drain(..n - 60);
        }
    }

    /// Einträge fürs Protokoll seit dem letzten Aufruf
    pub fn take_journal(&mut self) -> Vec<String> {
        std::mem::take(&mut self.journal)
    }

    /// „5 „Donner““ – Nummer und Name, wie es im Protokoll steht
    fn title(c: &Cue) -> String {
        let (n, name) = (s(c, "number"), s(c, "name"));
        let name = if name.is_empty() { s(c, "type") } else { name };
        if n.is_empty() { format!("„{name}“") } else { format!("{n} „{name}“") }
    }

    /// Nach einem Neustart: Audio-Cue, dessen Klang aus der Sicherung wiederkam, wieder als laufend führen
    pub fn adopt(&mut self, id: &str, now: f64) -> bool {
        let Some(c) = self.cue(id).cloned() else { return false };
        if self.is_active(id) || s(&c, "type") != "audio" {
            return false;
        }
        let mut a = self.new_active(c, false, now);
        a.dur = -1.0;
        a.started = true;
        self.active.push(a);
        self.state_dirty = true;
        true
    }

    pub fn take_out(&mut self) -> Vec<Out> {
        self.out_t.clear();
        std::mem::take(&mut self.out)
    }

    /// Ausgaben mit dem Zeitpunkt, zu dem sie fällig waren (auch wenn `tick` später aufgerufen wurde)
    pub fn take_out_timed(&mut self) -> Vec<(f64, Out)> {
        let t = std::mem::take(&mut self.out_t);
        t.into_iter().zip(std::mem::take(&mut self.out)).collect()
    }

    fn push(&mut self, o: Out) {
        self.out.push(o);
        self.out_t.push(self.clock);
    }

    /// (Show geändert, Laufstand geändert) seit dem letzten Aufruf
    pub fn take_dirty(&mut self) -> (bool, bool) {
        let d = (self.doc_dirty, self.state_dirty);
        self.doc_dirty = false;
        self.state_dirty = false;
        d
    }

    pub fn state_json(&self, now: f64) -> String {
        let act: Vec<Value> = self
            .active
            .iter()
            .map(|a| {
                let t = a.hold.map(|h| h.0).unwrap_or(now);
                let mut j = json!({"id": a.id, "state": a.state, "el": ((t - a.t0) * 100.0).round() / 100.0,
                                   "pre": a.pre, "dur": a.dur});
                if a.hold.is_some() {
                    j["hold"] = json!(true);
                }
                if let Some(p) = &a.player {
                    j["pos"] = json!((p.pos(t) * a.scale * 1000.0).round() / 1000.0);
                    j["rate"] = json!(p.rate * a.scale);
                }
                if let Some(l) = &a.list {
                    j["track"] = json!([l.k + 1, l.order.len()]);
                }
                j
            })
            .collect();
        let mut out = json!({"playhead": self.playhead, "active": act, "standby": self.standby, "tc": self.tc,
                             "undo": self.undo.len()});
        // der Rest nur, wenn es etwas zu sagen gibt
        if !self.redo.is_empty() {
            out["redo"] = json!(self.redo.len());
        }
        if !self.pend.is_empty() {
            let r = |v: f64| (v * 100.0).round() / 100.0;
            out["post"] = self
                .pend
                .iter()
                .map(|p| json!({"id": s(&p.cue, "id"), "el": r(p.hold.unwrap_or(now) - p.from), "of": r(p.at - p.from)}))
                .collect();
        }
        if !self.cur.is_empty() {
            out["list"] = json!(self.cur);
        }
        if !self.heads.is_empty() {
            out["heads"] = json!(self.heads);
        }
        if !self.arm.is_empty() {
            out["arm"] = json!(self.arm);
        }
        if !self.retarget.is_empty() {
            out["retarget"] = json!(self.retarget);
        }
        if !self.loaded.is_empty() {
            out["loaded"] = json!(self.loaded);
        }
        if self.all().any(|c| c.contains_key("color2")) {
            out["ran"] = json!(self.ran);
        }
        out.to_string()
    }

    pub fn is_active(&self, id: &str) -> bool {
        self.active.iter().any(|a| a.id == id)
    }

    /// in Pause?
    pub fn is_held(&self, id: &str) -> bool {
        self.active.iter().any(|a| a.id == id && a.hold.is_some())
    }

    pub fn active_ids(&self) -> Vec<String> {
        self.active.iter().map(|a| a.id.clone()).collect()
    }

    // ------------------------------------------------------------ Zugriff
    fn log(&mut self, text: impl Into<String>, level: &str) {
        self.push(Out::Log { level: level.into(), text: text.into() });
    }
    fn eng(&mut self, addr: impl Into<String>, args: Vec<Val>) {
        self.push(Out::Engine { addr: addr.into(), args });
    }
    fn changed(&mut self) {
        self.doc_dirty = true;
        self.state_dirty = true;
    }
    fn panic_time(&self) -> f64 {
        self.doc["settings"]["panicTime"].as_f64().unwrap_or(3.0)
    }

    // ------------------------------------------------------------ Befehle
    /// Befehl von Bedienplatz, Fernsteuerung oder Hauptrechner (`mirrored`).
    /// /show/go · fire id · stop [id [fade]] · panic [fade] · playhead id · next · prev · op json · undo · redo
    /// golist Liste · cuelist Liste · load id s · devamp id [ganze Datei] · track id ±1 · reset [id] · key Taste [1|0]
    pub fn command(&mut self, addr: &str, args: &[Val], mirrored: bool, now: f64) {
        self.tick(now);
        self.clock = now;
        const TRANSPORT: [&str; 17] = [
            "/show/go", "/show/fire", "/show/stop", "/show/panic", "/show/playhead", "/show/next", "/show/prev", "/show/pause",
            "/show/lock", "/show/golist", "/show/cuelist", "/show/load", "/show/seek", "/show/devamp", "/show/track", "/show/reset", "/show/pic",
        ];
        if addr == "/show/key" {
            let key = match args.first() {
                Some(Val::S(k)) => k.clone(),
                _ => return,
            };
            return self.on_key(&key, !matches!(args.get(1), Some(Val::I(0)) | Some(Val::F(0.0))), now);
        }
        let text = |v: Option<&Val>| match v {
            Some(Val::S(s)) => s.clone(),
            Some(Val::I(i)) => i.to_string(),
            Some(Val::F(x)) => x.to_string(),
            None => String::new(),
        };
        let num = |v: Option<&Val>| match v {
            Some(Val::I(i)) => Some(*i as f64),
            Some(Val::F(x)) => Some(*x),
            Some(Val::S(s)) => s.parse().ok(),
            None => None,
        };
        if TRANSPORT.contains(&addr) {
            if self.standby && !mirrored {
                return self.log("Backup läuft im Mitlauf – Bedienung am Hauptrechner (oder „Übernehmen“)", "warn");
            }
            if addr == "/show/go" && !mirrored {
                // Der Bedienplatz sagt, welchen Cue er auslösen will: drücken zwei zugleich, zählt nur einer
                let want = text(args.first());
                if !want.is_empty() && want != self.playhead {
                    return self.log("GO ignoriert: der Zeiger stand schon woanders", "warn");
                }
                // zweimal gedrückt oder prellender Taster: der zweite GO zählt nicht
                let lock = self.doc["settings"]["goLock"].as_f64().unwrap_or(self.go_lock).clamp(0.0, 5.0);
                if now - self.last_go < lock {
                    return self.log(format!("Zweites GO nach {:.2} s ignoriert (Doppel-GO-Schutz)", now - self.last_go), "warn");
                }
                self.last_go = now;
            }
            if !mirrored {
                let mut args = if addr == "/show/go" { vec![] } else { args.to_vec() };
                if self.all().any(|c| s(c, "mode") == "random" || c.contains_key("shuffle")) {
                    // der Backup-Rechner soll dasselbe Los ziehen
                    args.push(Val::S(format!("seed:{}", self.rng)));
                }
                self.push(Out::Mirror { addr: addr.into(), args });
            } else if let Some(Val::S(seed)) = args.last() {
                if let Some(n) = seed.strip_prefix("seed:").and_then(|n| n.parse().ok()) {
                    self.rng = n;
                }
            }
            let a0 = text(args.first());
            match addr {
                "/show/go" => self.go(now),
                "/show/fire" => self.fire(&a0, true, now),
                "/show/stop" => {
                    if a0.is_empty() {
                        self.journal.push("Stopp – alle Cues".into());
                        self.stop_all(None, now)
                    } else {
                        if let Some(c) = self.active.iter().find(|a| a.id == a0).map(|a| Self::title(&a.cue)) {
                            self.journal.push(format!("Stopp {c}"));
                        }
                        self.stop(&a0, num(args.get(1)).unwrap_or(0.3), now)
                    }
                }
                "/show/panic" => {
                    self.journal.push("ALLES AUS".into());
                    self.panic(num(args.first()), now)
                }
                "/show/pause" => self.pause(&a0, now),
                "/show/golist" => self.go_in(&a0, now),
                "/show/cuelist" => self.show_list(&a0),
                "/show/load" | "/show/seek" => self.load(&a0, num(args.get(1)).unwrap_or(0.0), now),
                "/show/devamp" => {
                    self.devamp(&a0, num(args.get(1)).unwrap_or(0.0) > 0.0, now);
                }
                "/show/track" => self.skip_track(&a0, num(args.get(1)).unwrap_or(1.0) as i64, now),
                "/show/reset" => self.reset(&a0, now),
                // Bild sofort verstellen, ohne die Show zu ändern: Cue, dann Wert für Wert „x“ 0.2 …
                "/show/pic" => {
                    for kv in args.get(1..).unwrap_or_default().chunks(2) {
                        if let (Some(Val::S(k)), Some(v)) = (kv.first(), num(kv.get(1))) {
                            self.pic_now(&a0, k, v, now);
                        }
                    }
                }
                "/show/lock" => {
                    let on = num(args.first()).map(|v| v > 0.0).unwrap_or(!self.locked);
                    if on != self.locked {
                        self.locked = on;
                        self.log(if on { "Show-Modus an: Cue-Liste ist gesperrt" } else { "Show-Modus aus: Bearbeiten ist frei" }, "info");
                    }
                }
                "/show/playhead" => {
                    if let Some(list) = self.cue(&a0).map(|c| self.list_of(c)) {
                        self.show_list(&list);
                        self.playhead = a0;
                    }
                }
                "/show/next" => {
                    if let Some(n) = self.next_after(&self.playhead) {
                        self.playhead = n;
                    }
                }
                _ => {
                    // vom Listenende zurück, wenn der Zeiger hinter dem letzten Cue steht
                    let pv = if self.playhead.is_empty() { self.last_id() } else { self.prev_before(&self.playhead) };
                    if let Some(p) = pv {
                        self.playhead = p;
                    }
                }
            }
            self.state_dirty = true;
            self.tick(now);
            return;
        }
        if self.standby && !mirrored {
            return self.log("Backup im Mitlauf: Änderungen bitte am Hauptrechner", "warn");
        }
        if self.locked && !mirrored && matches!(addr, "/show/op" | "/show/undo" | "/show/redo") {
            return self.log("Show-Modus: Cue-Liste ist gesperrt. Zum Bearbeiten erst entsperren.", "warn");
        }
        let res = match addr {
            "/show/op" => serde_json::from_str::<Value>(&text(args.first()))
                .map_err(|e| e.to_string())
                .and_then(|o| self.op(&o, now)),
            "/show/undo" => {
                self.undo_last();
                Ok(())
            }
            "/show/redo" => {
                self.redo_last();
                Ok(())
            }
            // Probe eines Ziels aus den Einstellungen: MA3-Kommandozeile, ohne einen Cue anzulegen
            "/show/patchtest" => {
                let (pid, cmd) = (text(args.first()), text(args.get(1)));
                if cmd.trim().is_empty() {
                    Err("MA3-Befehl ist leer".to_string())
                } else {
                    self.patch(&pid).map(|(host, port, prefix)| {
                        let addr = if prefix.is_empty() { "/cmd".to_string() } else { format!("/{prefix}/cmd") };
                        self.log(format!("Probe gesendet an {host}:{port}: {addr} \"{cmd}\""), "info");
                        self.push(Out::Osc { host, port, addr, args: vec![Val::S(cmd)] });
                    })
                }
            }
            other => Err(format!("unbekannter Befehl {other}")),
        };
        if let Err(e) = res {
            self.log(if e.is_empty() { "Fehler".to_string() } else { e }, "err");
        }
    }

    // ------------------------------------------------------------ Eingänge
    /// Fernsteuerung (OSC, MIDI, MSC): go stop panic next prev · start/stopcue/playhead <Cue-Nummer>
    pub fn on_remote(&mut self, what: &str, arg: &str, now: f64) {
        if ["go", "stop", "panic", "next", "prev", "pause"].contains(&what) {
            return self.command(&format!("/show/{what}"), &[], false, now);
        }
        let Some(id) = self.by_number(arg).map(|c| s(c, "id").to_string()) else {
            return self.log(format!("Fernsteuerung: Cue {arg} gibt es nicht"), "warn");
        };
        let addr = match what {
            "start" => "/show/fire",
            "stopcue" => "/show/stop",
            "pausecue" => "/show/pause",
            "load" => "/show/load",
            "playhead" => "/show/playhead",
            _ => return,
        };
        self.command(addr, &[Val::S(id)], false, now);
    }

    /// Fernsteuerung per OSC mit QLab-Adressen: /go /stop /panic /next /prev · /cue/<nr>/start|go|stop · /playhead/<nr>
    pub fn on_osc(&mut self, addr: &str, now: f64) {
        let p: Vec<&str> = addr.split('/').filter(|x| !x.is_empty()).collect();
        match p.as_slice() {
            [w] if ["go", "stop", "panic", "next", "prev", "pause"].contains(w) => self.on_remote(w, "", now),
            ["cue", n, a] if ["start", "go", "stop", "pause", "load"].contains(a) => {
                let what = match *a {
                    "stop" => "stopcue",
                    "pause" => "pausecue",
                    "load" => "load",
                    _ => "start",
                };
                self.on_remote(what, n, now)
            }
            ["playhead", n] => self.on_remote("playhead", n, now),
            _ => {}
        }
    }

    /// MIDI-Auslöser eines einzelnen Cues, z. B. "note 1 60".
    pub fn on_trigger(&mut self, key: &str, now: f64) {
        let norm = |t: &str| t.split_whitespace().collect::<Vec<_>>().join(" ").to_lowercase();
        let ids: Vec<String> = self
            .cues()
            .iter()
            .filter_map(Value::as_object)
            .filter(|c| !s(c, "trig").is_empty() && norm(s(c, "trig")) == key)
            .map(|c| s(c, "id").to_string())
            .collect();
        for id in ids {
            self.command("/show/fire", &[Val::S(id)], false, now);
        }
    }

    /// Taste am Bedienplatz: Cues mit dieser Taste auslösen, beim Loslassen anhalten, wenn sie es so wollen
    fn on_key(&mut self, key: &str, down: bool, now: f64) {
        let hit: Vec<(String, bool, bool)> = self
            .all()
            .filter(|c| !key.is_empty() && s(c, "key").eq_ignore_ascii_case(key))
            .map(|c| (s(c, "id").to_string(), b(c, "release"), s(c, "second") == "devamp"))
            .collect();
        for (id, release, devamp) in hit {
            if down {
                // gehaltene Taste: Wiederholungen des Betriebssystems sind kein zweites Auslösen
                if !(release && self.is_active(&id)) {
                    self.command("/show/fire", &[Val::S(id)], false, now);
                }
            } else if release && self.is_active(&id) {
                self.command(if devamp { "/show/devamp" } else { "/show/stop" }, &[Val::S(id)], false, now);
            }
        }
    }

    /// Uhrzeit (Sekunden seit Mitternacht, Wochentag 1 = Montag): Cues mit Uhrzeit starten
    pub fn on_clock(&mut self, day: i64, weekday: u32, now: f64) {
        let Some(last) = self.day_last.replace(day) else { return };
        let last = if last > 86_390 && day < 10 { -1 } else { last };
        if self.standby || day <= last || day - last > 5 {
            return; // Uhr gestellt oder Rechner geschlafen: nichts nachholen
        }
        let wd = weekday.to_string();
        let ids: Vec<String> = self
            .all()
            .filter(|c| day_time(s(c, "wall")).is_some_and(|t| last < t && t <= day))
            .filter(|c| s(c, "days").is_empty() || s(c, "days").contains(&wd))
            .map(|c| s(c, "id").to_string())
            .collect();
        for id in ids {
            self.command("/show/fire", &[Val::S(id)], false, now);
        }
    }

    /// Eingehender Timecode: Cues mit Timecode-Marke starten, sobald die Marke überschritten wird.
    pub fn on_timecode(&mut self, frames: i64, text: &str, now: f64) {
        let last = self.tc_last.replace(frames);
        self.tc = text.to_string();
        self.state_dirty = true;
        let Some(last) = last else { return };
        if frames < last || frames - last > 50 {
            return; // Sprung/Neustart: nichts nachholen
        }
        let ids: Vec<String> = self
            .cues()
            .iter()
            .filter_map(Value::as_object)
            .filter(|c| tc_frames(s(c, "tc")).map(|f| last < f && f <= frames).unwrap_or(false))
            .map(|c| s(c, "id").to_string())
            .collect();
        for id in ids {
            self.command("/show/fire", &[Val::S(id)], false, now);
        }
    }
}

impl Default for Runner {
    fn default() -> Self {
        Self::new()
    }
}

impl From<&str> for Val {
    fn from(s: &str) -> Val {
        Val::S(s.into())
    }
}
