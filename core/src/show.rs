//! Showrunner: Cue-Liste nach QLab-Vorbild. Portiert aus `tools/cues.py`.
//!
//! Unterschied zur Python-Fassung: keine Uhr, keine Aufgaben, keine Dateien. Der Wirt ruft `command`/`tick` mit der
//! aktuellen Zeit auf und holt die Ausgaben mit `take_out` ab. Dadurch läuft die Maschine überall gleich und ist
//! ohne Wartezeiten testbar. Befehle an die Klang-Ebene (`Out::Engine`) behalten die Adressen des alten Pults
//! (`/cue/add`, `/scene/load`, `/obj/<id>/gain` …).

use serde_json::{json, Map, Value};
use std::collections::HashMap;

pub type Cue = Map<String, Value>;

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

const CONT: [&str; 3] = ["none", "continue", "follow"];
const MSC_CMD: [(&str, u8); 11] = [
    ("go", 1), ("stop", 2), ("resume", 3), ("timed_go", 4), ("load", 5), ("set", 6), ("fire", 7), ("all_off", 8),
    ("restore", 9), ("reset", 10), ("go_off", 11),
];

fn common() -> Vec<(&'static str, Value)> {
    vec![
        ("number", json!("")), ("name", json!("")), ("notes", json!("")), ("pre", json!(0.0)), ("cont", json!("none")),
        ("armed", json!(true)), ("color", json!("")), ("group", json!("")), ("tc", json!("")), ("trig", json!("")),
    ]
}

fn defaults(t: &str) -> Option<Vec<(&'static str, Value)>> {
    Some(match t {
        "audio" => vec![("src", json!("")), ("x", json!(0.0)), ("y", json!(-4.0)), ("gain", json!(0.0)),
                        ("fadeIn", json!(0.05)), ("width", json!(0.0))],
        "scene" => vec![("scene", json!("")), ("fade", json!(3.0))],
        "fade" => vec![("target", json!("")), ("obj", json!("")), ("gain", json!(-60.0)), ("time", json!(5.0)),
                       ("stop", json!(true))],
        "stop" => vec![("target", json!("")), ("time", json!(2.0))],
        "engine" => vec![("addr", json!("")), ("args", json!(""))],
        "seq" => vec![("seq", json!(""))],
        "osc" => vec![("patch", json!("")), ("addr", json!("")), ("args", json!(""))],
        "ma3" => vec![("patch", json!("")), ("cmd", json!(""))],
        "midi" => vec![("kind", json!("note_on")), ("ch", json!(1)), ("d1", json!(60)), ("d2", json!(127))],
        "msc" => vec![("dev", json!(127)), ("cmd", json!("go")), ("cue", json!("")), ("list", json!(""))],
        "wait" => vec![("time", json!(5.0))],
        "memo" => vec![],
        "group" => vec![("mode", json!("all"))],
        "start" => vec![("target", json!(""))],
        "goto" => vec![("target", json!(""))],
        _ => return None,
    })
}

pub fn default_settings() -> Value {
    json!({
        "panicTime": 3.0, "patches": [], "midiOut": "", "midiIn": "", "oscIn": 53000,
        "midiMap": {"go": "", "stop": "", "panic": "", "next": "", "prev": ""},
        "mscIn": true, "mtcIn": false
    })
}

fn truthy(v: &Value) -> bool {
    match v {
        Value::Null => false,
        Value::Bool(b) => *b,
        Value::Number(n) => n.as_f64().map(|f| f != 0.0).unwrap_or(false),
        Value::String(s) => !s.is_empty(),
        Value::Array(a) => !a.is_empty(),
        Value::Object(o) => !o.is_empty(),
    }
}

fn to_f64(v: &Value) -> Result<f64, String> {
    if !truthy(v) {
        return Ok(0.0);
    }
    match v {
        Value::Bool(_) => Ok(1.0),
        Value::Number(n) => Ok(n.as_f64().unwrap_or(0.0)),
        Value::String(s) => s.trim().parse::<f64>().map_err(|_| format!("keine Zahl: {s}")),
        _ => Err("keine Zahl".into()),
    }
}

fn to_text(v: &Value) -> String {
    let s = match v {
        Value::Null => String::new(),
        Value::String(s) => s.clone(),
        Value::Bool(b) => (if *b { "True" } else { "False" }).into(),
        other => other.to_string(),
    };
    s.chars().take(2000).collect()
}

/// Unbekannte Felder verwerfen, Typen richten.
pub fn clean_cue(c: &Cue) -> Result<Cue, String> {
    let t = c.get("type").and_then(Value::as_str).unwrap_or("");
    let Some(spec) = defaults(t) else { return Err(format!("Cue-Art unbekannt: {t}")) };
    let id = c.get("id").ok_or("Cue ohne id")?;
    let mut out = Cue::new();
    out.insert("id".into(), json!(to_text(id)));
    out.insert("type".into(), json!(t));
    for (k, d) in common().into_iter().chain(spec) {
        let v = c.get(k).unwrap_or(&d);
        let nv = if d.is_boolean() {
            json!(truthy(v))
        } else if d.is_i64() {
            json!(to_f64(v)?.trunc() as i64)
        } else if d.is_f64() {
            json!(to_f64(v)?)
        } else {
            json!(to_text(v))
        };
        out.insert(k.into(), nv);
    }
    if !CONT.contains(&s(&out, "cont")) {
        out.insert("cont".into(), json!("none"));
    }
    let pre = f(&out, "pre").max(0.0);
    out.insert("pre".into(), json!(pre));
    Ok(out)
}

fn s<'a>(c: &'a Cue, k: &str) -> &'a str {
    c.get(k).and_then(Value::as_str).unwrap_or("")
}
fn f(c: &Cue, k: &str) -> f64 {
    c.get(k).and_then(Value::as_f64).unwrap_or(0.0)
}
fn b(c: &Cue, k: &str) -> bool {
    c.get(k).and_then(Value::as_bool).unwrap_or(false)
}

/// "1 2.5 hallo 'zwei worte'" -> [1, 2.5, "hallo", "zwei worte"]
pub fn parse_args(text: &str) -> Vec<Val> {
    let parts = shlex(text).unwrap_or_else(|| text.split_whitespace().map(String::from).collect());
    parts
        .into_iter()
        .map(|p| {
            if let Ok(i) = p.parse::<i64>() {
                Val::I(i)
            } else if let Ok(x) = p.parse::<f64>() {
                Val::F(x)
            } else {
                Val::S(p)
            }
        })
        .collect()
}

/// Zerlegen wie eine Shell (einfache und doppelte Anführungszeichen, Rückstrich). None bei offenem Anführungszeichen.
fn shlex(text: &str) -> Option<Vec<String>> {
    let mut out = Vec::new();
    let mut cur = String::new();
    let mut has = false;
    let mut it = text.chars().peekable();
    while let Some(ch) = it.next() {
        match ch {
            '\'' => {
                has = true;
                loop {
                    match it.next()? {
                        '\'' => break,
                        c => cur.push(c),
                    }
                }
            }
            '"' => {
                has = true;
                loop {
                    match it.next()? {
                        '"' => break,
                        '\\' => match it.next()? {
                            c @ ('"' | '\\') => cur.push(c),
                            c => {
                                cur.push('\\');
                                cur.push(c)
                            }
                        },
                        c => cur.push(c),
                    }
                }
            }
            '\\' => {
                has = true;
                cur.push(it.next()?);
            }
            c if c.is_whitespace() => {
                if has {
                    out.push(std::mem::take(&mut cur));
                    has = false;
                }
            }
            c => {
                has = true;
                cur.push(c);
            }
        }
    }
    if has {
        out.push(cur);
    }
    Some(out)
}

/// "hh:mm:ss:ff" -> Bilder bei 25 je Sekunde
pub fn tc_frames(text: &str) -> Option<i64> {
    let t = text.trim();
    let parts: Vec<&str> = t.split(|c| c == ':' || c == ';' || c == '.').collect();
    if parts.len() != 4 || t.matches(':').count() < 2 {
        return None;
    }
    // die ersten beiden Trenner müssen Doppelpunkte sein
    let mut seps = t.chars().filter(|c| matches!(c, ':' | ';' | '.'));
    if seps.next() != Some(':') || seps.next() != Some(':') {
        return None;
    }
    let mut n = [0i64; 4];
    for (i, p) in parts.iter().enumerate() {
        if p.is_empty() || !p.chars().all(|c| c.is_ascii_digit()) {
            return None;
        }
        n[i] = p.parse().ok()?;
    }
    Some(((n[0] * 60 + n[1]) * 60 + n[2]) * 25 + n[3])
}

fn is_plain_number(t: &str) -> bool {
    let mut parts = t.splitn(2, '.');
    let a = parts.next().unwrap_or("");
    let ok = |p: &str| !p.is_empty() && p.chars().all(|c| c.is_ascii_digit());
    ok(a) && parts.next().map(ok).unwrap_or(true)
}

/// MSC-SysEx ohne F0/F7: 7F <Gerät> 02 <Format 01 = Licht> <Befehl> <Cue> 00 <Liste>
pub fn msc_bytes(dev: i64, cmd: &str, cue: &str, list: &str) -> Option<Vec<u8>> {
    let code = MSC_CMD.iter().find(|(n, _)| *n == cmd)?.1;
    let mut d = vec![0x7F, (dev & 0x7F) as u8, 0x02, 0x01, code];
    if !cue.is_empty() {
        d.extend(cue.bytes().filter(u8::is_ascii));
        if !list.is_empty() {
            d.push(0);
            d.extend(list.bytes().filter(u8::is_ascii));
        }
    }
    Some(d)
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
}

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
        self.playhead = self.first_id();
        self.undo.clear();
        self.changed();
        Ok(())
    }

    /// Stand vom Hauptrechner übernehmen (Backup): Zeiger bleibt, wenn es den Cue noch gibt.
    pub fn load_doc(&mut self, json: &str) -> Result<(), String> {
        let d: Value = serde_json::from_str(json).map_err(|e| e.to_string())?;
        let name = d.get("name").and_then(Value::as_str).unwrap_or("show").to_string();
        self.doc = normalize(&d, &name);
        if self.cue(&self.playhead).is_none() {
            self.playhead = self.first_id();
        }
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
        self.serial += 1;
        self.active.push(Active { id: id.into(), serial: self.serial, cue: c, chain: false, state: "run", t0: now, pre: 0.0,
                                  dur: -1.0, started: true, due: None, hold: None, after: After::Nothing });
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
                j
            })
            .collect();
        json!({"playhead": self.playhead, "active": act, "standby": self.standby, "tc": self.tc,
               "undo": self.undo.len()})
        .to_string()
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
    fn cues(&self) -> &Vec<Value> {
        self.doc["cues"].as_array().expect("cues")
    }
    fn cues_mut(&mut self) -> &mut Vec<Value> {
        self.doc["cues"].as_array_mut().expect("cues")
    }
    fn first_id(&self) -> String {
        self.cues().first().map(|c| c["id"].as_str().unwrap_or("").to_string()).unwrap_or_default()
    }
    pub fn cue(&self, id: &str) -> Option<&Cue> {
        self.cues().iter().filter_map(Value::as_object).find(|c| s(c, "id") == id)
    }
    fn by_number(&self, num: &str) -> Option<&Cue> {
        self.cues().iter().filter_map(Value::as_object).find(|c| s(c, "number") == num)
    }
    fn index(&self, id: &str) -> Option<usize> {
        self.cues().iter().position(|c| c["id"].as_str() == Some(id))
    }
    fn children(&self, gid: &str) -> Vec<Cue> {
        self.cues().iter().filter_map(Value::as_object).filter(|c| s(c, "group") == gid).cloned().collect()
    }
    fn in_all_group(&self, c: &Cue) -> bool {
        let g = s(c, "group");
        !g.is_empty() && self.cue(g).map(|g| s(g, "type") == "group" && s(g, "mode") == "all").unwrap_or(false)
    }
    /// Nächster Cue in Listenreihenfolge; Kinder einer „alle zugleich“-Gruppe werden übersprungen.
    fn next_after(&self, id: &str) -> Option<String> {
        let i = self.index(id)?;
        self.cues()[i + 1..]
            .iter()
            .filter_map(Value::as_object)
            .find(|c| !self.in_all_group(c))
            .map(|c| s(c, "id").to_string())
    }
    fn prev_before(&self, id: &str) -> Option<String> {
        let i = self.index(id).unwrap_or(0);
        self.cues()[..i]
            .iter()
            .rev()
            .filter_map(Value::as_object)
            .find(|c| !self.in_all_group(c))
            .map(|c| s(c, "id").to_string())
    }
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

    // ------------------------------------------------------------ Bearbeiten
    /// Änderung an der Show: add | set | del | move | settings | renumber
    pub fn op(&mut self, o: &Value, now: f64) -> Result<(), String> {
        self.clock = now;
        let before = self.doc.to_string();
        let keep = (self.doc.clone(), self.playhead.clone());
        let r = self.op_inner(o, now);
        match r {
            Ok(true) => {
                self.push_undo(before);
                self.changed();
                Ok(())
            }
            Ok(false) => Ok(()),
            Err(e) => {
                self.doc = keep.0;
                self.playhead = keep.1;
                Err(e)
            }
        }
    }

    fn op_inner(&mut self, o: &Value, now: f64) -> Result<bool, String> {
        let kind = o.get("op").and_then(Value::as_str).unwrap_or("");
        let ids_of = |o: &Value| -> Vec<String> {
            o.get("ids")
                .and_then(Value::as_array)
                .map(|a| a.iter().filter_map(Value::as_str).map(String::from).collect())
                .unwrap_or_default()
        };
        match kind {
            "add" => {
                let mut c = o.get("cue").and_then(Value::as_object).cloned().unwrap_or_default();
                let next = self.doc["next"].as_i64().unwrap_or(1);
                c.insert("id".into(), json!(format!("c{next}")));
                self.doc["next"] = json!(next + 1);
                if !c.get("number").map(truthy).unwrap_or(false) {
                    let max = self
                        .cues()
                        .iter()
                        .filter_map(|x| x["number"].as_str())
                        .filter(|n| is_plain_number(n))
                        .filter_map(|n| n.parse::<f64>().ok())
                        .fold(0.0, f64::max);
                    c.insert("number".into(), json!(((max as i64) + 1).to_string()));
                }
                let mut c = clean_cue(&c)?;
                let after = o.get("after").and_then(Value::as_str).unwrap_or("");
                let i = self.index(after);
                if let Some(i) = i {
                    if s(&c, "group").is_empty() {
                        // hinter einer Gruppe: hinein, sonst auf die Ebene des Vorgängers
                        let p = self.cues()[i].as_object().unwrap();
                        let g = if s(p, "type") == "group" { s(p, "id") } else { s(p, "group") }.to_string();
                        c.insert("group".into(), json!(g));
                    }
                }
                let id = s(&c, "id").to_string();
                let at = i.map(|i| i + 1).unwrap_or(self.cues().len());
                self.cues_mut().insert(at, Value::Object(c));
                if self.playhead.is_empty() {
                    self.playhead = id.clone();
                }
                let tag = o.get("tag").map(to_text).unwrap_or_default();
                self.push(Out::Added { id, tag });
            }
            "set" => {
                let id = o.get("id").and_then(Value::as_str).unwrap_or("");
                let Some(i) = self.index(id) else { return Err("Cue gibt es nicht mehr".into()) };
                let old = self.cues()[i].as_object().unwrap().clone();
                let mut merged = old.clone();
                if let Some(p) = o.get("patch").and_then(Value::as_object) {
                    for (k, v) in p {
                        merged.insert(k.clone(), v.clone());
                    }
                }
                merged.insert("id".into(), old["id"].clone());
                merged.insert("type".into(), old["type"].clone());
                let mut new = clean_cue(&merged)?;
                let g = s(&new, "group").to_string();
                if g == s(&new, "id") || (!g.is_empty() && self.cue(&g).is_none()) {
                    new.insert("group".into(), json!(""));
                }
                self.cues_mut()[i] = Value::Object(new);
            }
            "del" => {
                let ids = ids_of(o);
                for id in &ids {
                    self.stop(id, 0.3, now);
                }
                if ids.contains(&self.playhead) {
                    let mut nx = self.next_after(&self.playhead);
                    while let Some(n) = &nx {
                        if !ids.contains(n) {
                            break;
                        }
                        nx = self.next_after(n);
                    }
                    self.playhead = nx.unwrap_or_default();
                }
                self.cues_mut().retain(|c| !ids.iter().any(|i| c["id"].as_str() == Some(i)));
                for c in self.cues_mut() {
                    if ids.iter().any(|i| c["group"].as_str() == Some(i)) {
                        c["group"] = json!("");
                    }
                }
            }
            "move" => {
                // {"ids": [...], "before": id | ""}  ("" = ans Ende); eine Gruppe nimmt ihre Kinder mit
                let mut ids: Vec<String> = ids_of(o).into_iter().filter(|i| self.cue(i).is_some()).collect();
                for gid in ids.clone() {
                    for k in self.children(&gid) {
                        let kid = s(&k, "id").to_string();
                        if !ids.contains(&kid) {
                            ids.push(kid);
                        }
                    }
                }
                let before = o.get("before").and_then(Value::as_str).unwrap_or("");
                if ids.iter().any(|i| i == before) {
                    return Ok(false);
                }
                let is_moving = |c: &Value| ids.iter().any(|i| c["id"].as_str() == Some(i));
                let mut moving: Vec<Value> = self.cues().iter().filter(|c| is_moving(c)).cloned().collect();
                let rest: Vec<Value> = self.cues().iter().filter(|c| !is_moving(c)).cloned().collect();
                let i = rest.iter().position(|c| c["id"].as_str() == Some(before)).unwrap_or(rest.len());
                if let Some(g) = o.get("group") {
                    let g = g.as_str().unwrap_or("");
                    let ok = self.cue(g).is_some() && !ids.iter().any(|i| i == g);
                    for c in moving.iter_mut() {
                        let cg = c["group"].as_str().unwrap_or("").to_string();
                        if !ids.contains(&cg) {
                            c["group"] = json!(if ok { g } else { "" });
                        }
                    }
                }
                let mut all = rest[..i].to_vec();
                all.extend(moving);
                all.extend_from_slice(&rest[i..]);
                *self.cues_mut() = all;
            }
            "settings" => {
                let mut st = self.doc["settings"].as_object().cloned().unwrap_or_default();
                if let Some(p) = o.get("patch").and_then(Value::as_object) {
                    for (k, v) in p {
                        st.insert(k.clone(), v.clone());
                    }
                }
                let pt = to_f64(st.get("panicTime").unwrap_or(&Value::Null))?.max(0.0);
                st.insert("panicTime".into(), json!(pt));
                let oi = to_f64(st.get("oscIn").unwrap_or(&Value::Null))?.trunc() as i64;
                st.insert("oscIn".into(), json!(oi));
                let mut pats: Vec<Value> = Vec::new();
                for p in st.get("patches").and_then(Value::as_array).cloned().unwrap_or_default() {
                    let raw = p.get("id").map(to_text).unwrap_or_default();
                    let mut pid: String = raw.chars().filter(|c| c.is_ascii_alphanumeric() || *c == '_').collect();
                    if pid.is_empty() {
                        pid = format!("p{}", pats.len() + 1);
                    }
                    let port = match p.get("port") {
                        Some(v) if truthy(v) => to_f64(v)?.trunc() as i64,
                        _ => 8000,
                    };
                    let cut = |v: Option<&Value>, d: &str, n: usize| -> String {
                        v.map(to_text).unwrap_or_else(|| d.to_string()).chars().take(n).collect()
                    };
                    let prefix: String =
                        cut(p.get("prefix"), "", 2000).trim_matches('/').chars().take(40).collect();
                    pats.push(json!({"id": pid, "name": cut(p.get("name"), &pid, 40),
                                     "host": cut(p.get("host"), "127.0.0.1", 80), "port": port, "prefix": prefix}));
                }
                st.insert("patches".into(), Value::Array(pats));
                let mm = st.get("midiMap").and_then(Value::as_object).cloned().unwrap_or_default();
                let mut map = Map::new();
                for k in ["go", "stop", "panic", "next", "prev"] {
                    let v: String = mm.get(k).map(to_text).unwrap_or_default().chars().take(30).collect();
                    map.insert(k.into(), json!(v));
                }
                st.insert("midiMap".into(), Value::Object(map));
                self.doc["settings"] = Value::Object(st);
            }
            "renumber" => {
                let skip: Vec<bool> =
                    self.cues().iter().map(|c| self.in_all_group(c.as_object().unwrap())).collect();
                let mut n = 1;
                for (c, sk) in self.cues_mut().iter_mut().zip(skip) {
                    if !sk {
                        c["number"] = json!(n.to_string());
                        n += 1;
                    }
                }
            }
            other => return Err(format!("unbekannte Änderung {other}")),
        }
        Ok(true)
    }

    pub fn undo_last(&mut self) {
        let Some(snap) = self.undo.pop() else { return };
        let d: Value = serde_json::from_str(&snap).unwrap_or(Value::Null);
        let name = self.doc["name"].as_str().unwrap_or("show").to_string();
        self.doc = normalize(&d, &name);
        if self.cue(&self.playhead).is_none() {
            self.playhead = self.first_id();
        }
        self.changed();
    }

    // ------------------------------------------------------------ Befehle
    /// Befehl von Bedienplatz, Fernsteuerung oder Hauptrechner (`mirrored`).
    /// /show/go · fire id · stop [id [fade]] · panic [fade] · playhead id · next · prev · op json · undo
    pub fn command(&mut self, addr: &str, args: &[Val], mirrored: bool, now: f64) {
        self.tick(now);
        self.clock = now;
        const TRANSPORT: [&str; 9] = ["/show/go", "/show/fire", "/show/stop", "/show/panic", "/show/playhead", "/show/next",
                                      "/show/prev", "/show/pause", "/show/lock"];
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
                let args = if addr == "/show/go" { vec![] } else { args.to_vec() };
                self.push(Out::Mirror { addr: addr.into(), args });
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
                "/show/lock" => {
                    let on = num(args.first()).map(|v| v > 0.0).unwrap_or(!self.locked);
                    if on != self.locked {
                        self.locked = on;
                        self.log(if on { "Show-Modus an: Cue-Liste ist gesperrt" } else { "Show-Modus aus: Bearbeiten ist frei" }, "info");
                    }
                }
                "/show/playhead" => {
                    if self.cue(&a0).is_some() {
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
                    let pv = if self.playhead.is_empty() {
                        self.cues()
                            .iter()
                            .rev()
                            .filter_map(Value::as_object)
                            .find(|c| !self.in_all_group(c))
                            .map(|c| s(c, "id").to_string())
                    } else {
                        self.prev_before(&self.playhead)
                    };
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
        if self.locked && !mirrored && matches!(addr, "/show/op" | "/show/undo") {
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

    // ------------------------------------------------------------ Abspielen
    pub fn go(&mut self, now: f64) {
        let Some(c) = self.cue(&self.playhead).cloned() else { return };
        let id = s(&c, "id").to_string();
        self.fire(&id, true, now);
        let mut last = c.clone();
        if s(&c, "type") == "group" && s(&c, "mode") == "first" {
            if let Some(k) = self.children(&id).into_iter().next() {
                last = k;
            }
        }
        if s(&c, "type") == "goto" {
            return;
        }
        let mut nx = self.next_after(s(&last, "id"));
        // Kette aus „weiter“/„folgt“ überspringen
        while let Some(n) = nx.clone() {
            if s(&last, "cont") == "none" {
                break;
            }
            last = self.cue(&n).cloned().unwrap();
            nx = self.next_after(&n);
        }
        self.playhead = nx.unwrap_or_default();
        self.state_dirty = true;
    }

    pub fn fire(&mut self, id: &str, chain: bool, now: f64) {
        let Some(c) = self.cue(id).cloned() else { return };
        if self.is_active(id) {
            // erneut auslösen = neu starten
            self.stop(id, 0.05, now);
        }
        let pre = f(&c, "pre");
        self.serial += 1;
        self.active.push(Active {
            id: id.to_string(),
            serial: self.serial,
            cue: c,
            chain,
            state: if pre > 0.0 { "pre" } else { "run" },
            t0: now,
            pre,
            dur: 0.0,
            started: false,
            due: Some(now + pre),
            hold: None,
            after: After::Nothing,
        });
        self.state_dirty = true;
    }

    /// Alles ausführen, was bis `now` fällig ist – in zeitlicher Reihenfolge.
    pub fn tick(&mut self, now: f64) {
        let (mut last, mut same) = (f64::NEG_INFINITY, 0u32);
        loop {
            // früheste fällige Aufgabe; bei Gleichstand die ältere
            let mut best: Option<(f64, u64, bool)> = None;
            for a in &self.active {
                if let Some(d) = a.due {
                    if d <= now && best.map(|b| (d, a.serial) < (b.0, b.1)).unwrap_or(true) {
                        best = Some((d, a.serial, false));
                    }
                }
            }
            for m in &self.aux {
                let d = m.t0 + m.sent as f64 * m.sec / m.steps as f64;
                if m.sent < m.steps && d <= now && best.map(|b| d < b.0).unwrap_or(true) {
                    best = Some((d, 0, true));
                }
            }
            let Some((t, serial, is_fade)) = best else { break };
            same = if t == last { same + 1 } else { 0 };
            last = t;
            if same > LOOP_LIMIT {
                let c = self.active.iter().find(|a| a.serial == serial).map(|a| Self::title(&a.cue)).unwrap_or_default();
                self.active.retain(|a| a.due.is_none_or(|d| d > t));
                self.state_dirty = true;
                self.clock = t;
                self.log(format!("Cue {c} startet sich im Kreis – abgebrochen"), "err");
                break;
            }
            if is_fade {
                self.fade_step(t);
            } else {
                self.step(serial, t);
            }
        }
    }

    fn fade_step(&mut self, t: f64) {
        self.clock = t;
        let Some(i) = self
            .aux
            .iter()
            .position(|m| m.sent < m.steps && (m.t0 + m.sent as f64 * m.sec / m.steps as f64) == t)
        else {
            return;
        };
        let m = &mut self.aux[i];
        m.sent += 1;
        let v = m.from + (m.to - m.from) * m.sent as f64 / m.steps as f64;
        let v = (v * 100.0).round() / 100.0;
        if m.sent >= m.steps {
            self.aux.remove(i);
        }
        self.master = v;
        self.eng("/master/gain", vec![Val::F(v)]);
    }

    fn step(&mut self, serial: u64, t: f64) {
        self.clock = t;
        let Some(i) = self.active.iter().position(|a| a.serial == serial) else { return };
        let c = self.active[i].cue.clone();
        let chain = self.active[i].chain;
        if !self.active[i].started {
            {
                let a = &mut self.active[i];
                a.started = true;
                a.state = "run";
                a.t0 = t;
                a.due = None;
            }
            if b(&c, "armed") && s(&c, "type") != "goto" {
                self.journal.push(format!("Cue {}", Self::title(&c)));
            }
            let res = if b(&c, "armed") { self.action(&c, t) } else { Ok((Some(0.0), After::Nothing)) };
            self.state_dirty = true;
            match res {
                Err(e) => {
                    // ein kaputter Cue darf die Show nicht anhalten
                    self.log(format!("Cue {} „{}“: {}", s(&c, "number"), s(&c, "name"), e), "err");
                    self.finish(serial, &c, chain, t, false);
                }
                Ok((dur, after)) => {
                    if let Some(a) = self.active.iter_mut().find(|a| a.serial == serial) {
                        a.dur = dur.unwrap_or(-1.0);
                        a.after = after;
                        a.due = match dur {
                            Some(d) if d > 0.0 => Some(t + d),
                            _ => None,
                        };
                    }
                    if chain && s(&c, "cont") == "continue" {
                        self.chain(&c, t);
                    }
                    if matches!(dur, Some(d) if d <= 0.0) {
                        self.finish(serial, &c, chain, t, true);
                    }
                }
            }
        } else {
            self.finish(serial, &c, chain, t, true);
        }
    }

    /// Cue ist zu Ende: Nacharbeit, aus der Liste der laufenden nehmen, „folgt danach“ auslösen.
    /// Wurde der Cue inzwischen angehalten, passiert nichts mehr.
    fn finish(&mut self, serial: u64, c: &Cue, chain: bool, t: f64, run_after: bool) {
        let Some(i) = self.active.iter().position(|a| a.serial == serial) else { return };
        if run_after {
            let after = std::mem::replace(&mut self.active[i].after, After::Nothing);
            match after {
                After::Nothing => {}
                After::Remove(obj) => self.eng(format!("/obj/{obj}/remove"), vec![Val::F(0.2)]),
                After::FadeDone { stop, target, obj, own_obj } => {
                    if stop {
                        if !target.is_empty() && self.is_active(&target) {
                            self.stop(&target, 0.2, t);
                        } else if own_obj {
                            self.eng(format!("/obj/{obj}/remove"), vec![Val::F(0.2)]);
                        }
                    }
                }
            }
        }
        if let Some(i) = self.active.iter().position(|a| a.serial == serial) {
            self.active.remove(i);
        }
        self.state_dirty = true;
        if chain && s(c, "cont") == "follow" {
            self.chain(c, t);
        }
    }

    fn chain(&mut self, c: &Cue, t: f64) {
        if self.in_all_group(c) {
            return;
        }
        if let Some(n) = self.next_after(s(c, "id")) {
            self.fire(&n, true, t);
        }
    }

    fn obj_of(id: &str) -> String {
        format!("cue_{id}")
    }

    /// (Modus, Dauer in s) eines Klangs aus der Bibliothek.
    fn sound(&self, src: &str) -> Result<(String, Option<f64>), String> {
        let Some(sid) = src.strip_prefix("lib:") else { return Ok(("synth".into(), None)) };
        match self.library.get(sid) {
            Some((m, d)) => Ok((m.clone(), Some(*d))),
            None => Err(format!("Klang „{sid}“ fehlt in der Bibliothek")),
        }
    }

    fn target_obj(&self, c: &Cue) -> String {
        if !s(c, "obj").is_empty() {
            return s(c, "obj").to_string();
        }
        match self.cue(s(c, "target")) {
            Some(t) if s(t, "type") == "audio" => Self::obj_of(s(t, "id")),
            _ => String::new(),
        }
    }

    fn patch(&self, pid: &str) -> Result<(String, u16, String), String> {
        let p = self.doc["settings"]["patches"]
            .as_array()
            .and_then(|a| a.iter().find(|p| p["id"].as_str() == Some(pid)))
            .ok_or_else(|| {
                format!("Ziel „{}“ ist nicht eingerichtet (Show → Einstellungen → Ziele)",
                        if pid.is_empty() { "–" } else { pid })
            })?;
        Ok((
            p["host"].as_str().unwrap_or("127.0.0.1").to_string(),
            p["port"].as_i64().unwrap_or(8000) as u16,
            p["prefix"].as_str().unwrap_or("").to_string(),
        ))
    }

    /// Führt den Cue aus. Rückgabe (Dauer | None = offen, Nacharbeit).
    fn action(&mut self, c: &Cue, t: f64) -> Result<(Option<f64>, After), String> {
        let id = s(c, "id").to_string();
        let none = Ok((Some(0.0), After::Nothing));
        match s(c, "type") {
            "audio" => {
                let src = s(c, "src");
                if src.is_empty() {
                    return Err("kein Klang gewählt".into());
                }
                let (mode, dur) = self.sound(src)?;
                let obj = Self::obj_of(&id);
                self.eng("/cue/add", vec![
                    Val::S(obj.clone()), Val::S(src.into()), Val::F(f(c, "x")), Val::F(f(c, "y")), Val::F(f(c, "gain")),
                    Val::F(f(c, "fadeIn")), Val::F(f(c, "width")),
                ]);
                if mode == "oneshot" {
                    return Ok((Some(dur.unwrap_or(0.0)), After::Remove(obj)));
                }
                Ok((None, After::Nothing))
            }
            "scene" => {
                if s(c, "scene").is_empty() {
                    return Err("keine Szene gewählt".into());
                }
                self.eng("/scene/load", vec![Val::S(s(c, "scene").into()), Val::F(f(c, "fade"))]);
                Ok((Some(f(c, "fade")), After::Nothing))
            }
            "fade" => {
                let obj = self.target_obj(c);
                let time = f(c, "time");
                if obj == "master" {
                    let steps = ((time * 20.0) as i64).max(1) as u32;
                    self.aux.retain(|m| m.cue != id);
                    self.aux.push(MasterFade { cue: id, from: self.master, to: f(c, "gain"), t0: t, sec: time, steps,
                                               sent: 0 });
                    return Ok((Some(time), After::Nothing));
                }
                if obj.is_empty() {
                    return Err("Fade ohne Ziel".into());
                }
                self.eng(format!("/obj/{obj}/gain"), vec![Val::F(f(c, "gain")), Val::F(time)]);
                Ok((Some(time), After::FadeDone {
                    stop: b(c, "stop"),
                    target: s(c, "target").into(),
                    obj,
                    own_obj: !s(c, "obj").is_empty(),
                }))
            }
            "stop" => {
                let time = f(c, "time");
                if !s(c, "target").is_empty() {
                    self.stop(s(c, "target"), time, t);
                } else {
                    for k in self.active_ids() {
                        if k != id {
                            self.stop(&k, time, t);
                        }
                    }
                }
                none
            }
            "engine" => {
                if !s(c, "addr").starts_with('/') {
                    return Err("Adresse muss mit / beginnen".into());
                }
                self.eng(s(c, "addr"), parse_args(s(c, "args")));
                none
            }
            "seq" => {
                self.eng("/seq/run", vec![Val::S(s(c, "seq").into())]);
                none
            }
            // Ausgaben an fremde Geräte – im Mitlauf (Backup) unterdrückt, damit nichts doppelt ankommt
            "osc" | "ma3" | "midi" | "msc" if self.standby => none,
            "osc" => {
                if !s(c, "addr").starts_with('/') {
                    return Err("OSC-Adresse muss mit / beginnen".into());
                }
                let (host, port, _) = self.patch(s(c, "patch"))?;
                self.push(Out::Osc { host, port, addr: s(c, "addr").into(), args: parse_args(s(c, "args")) });
                none
            }
            "ma3" => {
                if s(c, "cmd").trim().is_empty() {
                    return Err("MA3-Befehl ist leer".into());
                }
                let (host, port, prefix) = self.patch(s(c, "patch"))?;
                let addr = if prefix.is_empty() { "/cmd".to_string() } else { format!("/{prefix}/cmd") };
                self.push(Out::Osc { host, port, addr, args: vec![Val::S(s(c, "cmd").into())] });
                none
            }
            "midi" => {
                let i = |k: &str| c.get(k).and_then(Value::as_i64).unwrap_or(0);
                let ch = (i("ch") - 1).clamp(0, 15) as u8;
                let (d1, d2) = ((i("d1") & 0x7F) as u8, (i("d2") & 0x7F) as u8);
                let bytes = match s(c, "kind") {
                    "note_on" => vec![0x90 | ch, d1, d2],
                    "note_off" => vec![0x80 | ch, d1, d2],
                    "cc" => vec![0xB0 | ch, d1, d2],
                    "pc" => vec![0xC0 | ch, d1],
                    k => return Err(format!("MIDI-Art unbekannt: {k}")),
                };
                self.push(Out::Midi { bytes });
                none
            }
            "msc" => {
                let dev = c.get("dev").and_then(Value::as_i64).unwrap_or(127);
                let data = msc_bytes(dev, s(c, "cmd"), s(c, "cue"), s(c, "list"))
                    .ok_or_else(|| format!("MSC-Befehl unbekannt: {}", s(c, "cmd")))?;
                let mut bytes = vec![0xF0];
                bytes.extend(data);
                bytes.push(0xF7);
                self.push(Out::Midi { bytes });
                none
            }
            "wait" => Ok((Some(f(c, "time")), After::Nothing)),
            "group" => {
                let kids = self.children(&id);
                if s(c, "mode") == "first" {
                    if let Some(k) = kids.first() {
                        self.fire(s(k, "id"), true, t);
                    }
                    return none;
                }
                for k in &kids {
                    self.fire(s(k, "id"), false, t);
                }
                Ok((self.group_wait(&kids), After::Nothing))
            }
            "start" => {
                if self.cue(s(c, "target")).is_some() {
                    self.fire(s(c, "target"), true, t);
                }
                none
            }
            "goto" => {
                if self.cue(s(c, "target")).is_some() {
                    self.playhead = s(c, "target").to_string();
                }
                none
            }
            _ => none,
        }
    }

    /// Länge einer „alle zugleich“-Gruppe: längstes Kind, offen sobald ein Kind offen läuft.
    fn group_wait(&self, kids: &[Cue]) -> Option<f64> {
        let mut total: f64 = 0.0;
        for k in kids {
            let mut d = match s(k, "type") {
                "wait" | "fade" => f(k, "time"),
                "scene" => f(k, "fade"),
                _ => 0.0,
            };
            if s(k, "type") == "audio" && b(k, "armed") {
                let (mode, sd) = self.sound(s(k, "src")).unwrap_or(("oneshot".into(), Some(0.0)));
                if mode != "oneshot" {
                    return None;
                }
                d = sd.unwrap_or(0.0);
            }
            total = total.max(f(k, "pre") + d);
        }
        Some(total)
    }

    pub fn stop(&mut self, id: &str, fade: f64, now: f64) {
        let Some(i) = self.active.iter().position(|a| a.id == id) else { return };
        self.active.remove(i);
        self.aux.retain(|m| m.cue != id);
        if let Some(c) = self.cue(id).cloned() {
            match s(&c, "type") {
                "audio" => self.eng(format!("/obj/{}/remove", Self::obj_of(id)), vec![Val::F(fade.max(0.02))]),
                "seq" => self.eng("/seq/stop", vec![Val::S(s(&c, "seq").into())]),
                "group" => {
                    for k in self.children(id) {
                        self.stop(s(&k, "id"), fade, now);
                    }
                }
                _ => {}
            }
        }
        self.state_dirty = true;
    }

    /// Pause ein/aus. Ohne `id`: alles, was läuft, anhalten – ist schon alles in Pause, alles weiterlaufen lassen.
    /// Angehalten werden Klänge, Wartezeiten und Vorläufe; begonnene Blenden und Szenenwechsel laufen zu Ende.
    pub fn pause(&mut self, id: &str, now: f64) {
        let can = |a: &Active| a.state == "pre" || !matches!(s(&a.cue, "type"), "fade" | "scene");
        let mut ids: Vec<String> = if id.is_empty() { self.active_ids() } else { vec![id.to_string()] };
        for g in ids.clone() {
            if self.cue(&g).is_some_and(|c| s(c, "type") == "group") {
                ids.extend(self.children(&g).iter().map(|k| s(k, "id").to_string()));
            }
        }
        let hit: Vec<u64> = self.active.iter().filter(|a| ids.contains(&a.id) && can(a)).map(|a| a.serial).collect();
        if hit.is_empty() {
            return;
        }
        let hold = self.active.iter().any(|a| hit.contains(&a.serial) && a.hold.is_none());
        let mut objs = Vec::new();
        for a in self.active.iter_mut().filter(|a| hit.contains(&a.serial) && a.hold.is_some() != hold) {
            if hold {
                a.hold = Some((now, a.due.map(|d| d - now)));
                a.due = None;
            } else if let Some((since, rest)) = a.hold.take() {
                a.t0 += now - since;
                a.due = rest.map(|r| now + r);
            }
            if a.started && s(&a.cue, "type") == "audio" {
                objs.push(Self::obj_of(&a.id));
            }
        }
        for o in objs {
            self.eng(format!("/obj/{o}/pause"), vec![Val::I(hold as i64)]);
        }
        let what = if id.is_empty() { "alles".into() } else { self.cue(id).map(Self::title).unwrap_or_default() };
        self.journal.push(format!("{} {what}", if hold { "Pause" } else { "Weiter" }));
        self.state_dirty = true;
    }

    // ------------------------------------------------------------ Prüfung
    /// Was an der Cue-Liste nicht funktionieren wird: [{"id", "level": "err"|"warn"|"info", "text"}].
    /// `scenes`/`seqs`: vorhandene Szenen und Abläufe.
    pub fn check(&self, scenes: &[String], seqs: &[String]) -> Vec<Value> {
        let mut out: Vec<Value> = Vec::new();
        let set = &self.doc["settings"];
        let has = |k: &str| set[k].as_str().is_some_and(|x| !x.trim().is_empty());
        let mut seen: HashMap<String, usize> = HashMap::new();
        for c in self.cues().iter().filter_map(Value::as_object) {
            *seen.entry(s(c, "number").to_string()).or_default() += 1;
        }
        for c in self.cues().iter().filter_map(Value::as_object) {
            let id = s(c, "id");
            let mut add = |level: &str, text: String| out.push(json!({"id": id, "level": level, "text": text}));
            let target = |what: &str| -> Option<String> {
                let t = s(c, "target");
                if t.is_empty() {
                    Some(format!("{what} ohne Ziel-Cue"))
                } else if self.cue(t).is_none() {
                    Some("Ziel-Cue gibt es nicht mehr".into())
                } else {
                    None
                }
            };
            let e: Option<String> = match s(c, "type") {
                "audio" if s(c, "src").is_empty() => Some("kein Klang gewählt".into()),
                "audio" => self.sound(s(c, "src")).err(),
                "scene" if s(c, "scene").is_empty() => Some("keine Szene gewählt".into()),
                "scene" if !scenes.iter().any(|x| x == s(c, "scene")) => Some(format!("Szene „{}“ fehlt", s(c, "scene"))),
                "fade" if !s(c, "obj").is_empty() => None,
                "fade" => target("Blende").or_else(|| {
                    self.target_obj(c).is_empty().then(|| "Blende geht nur auf Audio-Cues, Objekte oder Master".into())
                }),
                "stop" if s(c, "target").is_empty() => None,
                "stop" => target("Stopp"),
                "start" if s(c, "target") == id => Some("startet sich selbst".into()),
                "start" => target("Start"),
                "goto" => target("Sprung"),
                "engine" if !s(c, "addr").starts_with('/') => Some("Adresse muss mit / beginnen".into()),
                "seq" if s(c, "seq").is_empty() => Some("kein Ablauf gewählt".into()),
                "seq" if !seqs.iter().any(|x| x == s(c, "seq")) => Some(format!("Ablauf „{}“ fehlt", s(c, "seq"))),
                "osc" if !s(c, "addr").starts_with('/') => Some("OSC-Adresse muss mit / beginnen".into()),
                "osc" => self.patch(s(c, "patch")).err(),
                "ma3" if s(c, "cmd").trim().is_empty() => Some("MA3-Befehl ist leer".into()),
                "ma3" => self.patch(s(c, "patch")).err(),
                "midi" | "msc" if !has("midiOut") => Some("kein MIDI-Ausgang gewählt (Einstellungen)".into()),
                _ => None,
            };
            if let Some(e) = e {
                add(if b(c, "armed") { "err" } else { "info" }, e);
            }
            if !b(c, "armed") {
                add("info", "deaktiviert – wird übersprungen".into());
            }
            if s(c, "type") == "group" && self.children(id).is_empty() {
                add("warn", "Gruppe ist leer".into());
            }
            if !s(c, "number").is_empty() && seen[s(c, "number")] > 1 {
                add("warn", format!("Nummer {} gibt es mehrfach", s(c, "number")));
            }
            if !s(c, "tc").is_empty() {
                if tc_frames(s(c, "tc")).is_none() {
                    add("warn", "Timecode-Marke nicht lesbar (hh:mm:ss:ff)".into());
                } else if !set["mtcIn"].as_bool().unwrap_or(false) {
                    add("warn", "hat eine Timecode-Marke, aber Timecode-Empfang ist aus".into());
                }
            }
            if !s(c, "trig").is_empty() && !has("midiIn") {
                add("warn", "hat einen MIDI-Auslöser, aber kein MIDI-Eingang ist gewählt".into());
            }
        }
        out
    }

    /// Alle Cues anhalten; die Soundscape-Szene bleibt stehen.
    pub fn stop_all(&mut self, fade: Option<f64>, now: f64) {
        let fade = fade.unwrap_or_else(|| self.panic_time());
        for id in self.active_ids() {
            self.stop(&id, fade, now);
        }
    }

    /// Alles aus: Cues, Abläufe und Szene ausblenden – die Mikroports bleiben offen.
    pub fn panic(&mut self, fade: Option<f64>, now: f64) {
        let fade = fade.unwrap_or_else(|| self.panic_time());
        self.stop_all(Some(fade), now);
        self.eng("/seq/stop", vec![]);
        self.eng("/panic", vec![Val::F(fade), Val::I(1)]);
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
            ["cue", n, a] if ["start", "go", "stop"].contains(a) => {
                self.on_remote(if *a == "stop" { "stopcue" } else { "start" }, n, now)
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

/// Show-Datei in die gültige Form bringen: Einstellungen ergänzen, kaputte und doppelte Cues verwerfen.
pub fn normalize(d: &Value, name: &str) -> Value {
    let mut st = default_settings().as_object().cloned().unwrap();
    if let Some(given) = d.get("settings").and_then(Value::as_object) {
        for (k, v) in given {
            st.insert(k.clone(), v.clone());
        }
    }
    let mut mm = default_settings()["midiMap"].as_object().cloned().unwrap();
    if let Some(given) = st.get("midiMap").and_then(Value::as_object) {
        for (k, v) in given {
            mm.insert(k.clone(), v.clone());
        }
    }
    st.insert("midiMap".into(), Value::Object(mm));
    let mut cues: Vec<Value> = Vec::new();
    let mut seen: Vec<String> = Vec::new();
    for c in d.get("cues").and_then(Value::as_array).cloned().unwrap_or_default() {
        let Some(c) = c.as_object().and_then(|c| clean_cue(c).ok()) else { continue };
        let id = s(&c, "id").to_string();
        if !seen.contains(&id) {
            seen.push(id);
            cues.push(Value::Object(c));
        }
    }
    let next = d.get("next").and_then(|n| n.as_f64()).map(|n| n as i64).unwrap_or(cues.len() as i64 + 1);
    json!({"name": name, "next": next, "settings": st, "cues": cues})
}
