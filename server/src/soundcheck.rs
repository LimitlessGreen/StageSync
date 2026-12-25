//! Soundcheck, den ein Darsteller allein macht: am Handy oder Tablet (`ui/soundcheck.html`) seinen Namen antippen, dann
//! führt die Seite durch Stille, normales, lautes und leises Sprechen (auf Wunsch Gesang). Der Server hört mit, stellt den
//! Vorverstärker (WING, `wing.rs`), rechnet den Kanalzug aus (`stagecore::voice`) und setzt ihn – in StageSync oder im Pult.
//!
//! Währenddessen ist der Mikroport auf der Bühne stumm. Nichts wird endgültig überschrieben: der Kanalzug lässt sich
//! abschalten, der ganze Soundcheck zurücknehmen. Bricht jemand ab oder legt das Handy weg, steht alles wie vorher; das
//! gilt auch nach einem Absturz (`held` in der Datei). Die Aufnahme wird nach dem Auswerten gelöscht.
//!
//! Daten: `<data>/soundcheck.json`. Der Wirt ruft `tick`, reicht Pegel (`/inmeters`) herein und führt die `Do` aus.

use crate::wing::{num, Ask, Wing};
use serde_json::{json, Value};
use stagecore::osc::{self, Arg};
use stagecore::show::Val;
use stagecore::voice::{plan, Strip, Take, Takes, Target};
use std::collections::HashMap;
use std::path::{Path, PathBuf};
use std::sync::mpsc::{channel, Receiver};
use std::sync::Mutex;
use std::time::Instant;

/// Knoten und Puffer in scsynth, weit weg von denen des Kerns
const N_METER: i32 = 900_000_000;
const N_REC: i32 = 900_000_001;
const BUF: i32 = 2040;
/// So lange darf das Handy schweigen, bevor alles zurückgestellt wird (s)
const GONE: f64 = 20.0;
/// So lange passt der Server nach dem Öffnen auf Rückkopplungen auf (s)
const GUARD: f64 = 10.0;
/// Vorverstärker des WING (dB)
const PRE: (f64, f64) = (-3.0, 45.5);
const CLIP: f64 = -0.3;

pub const TEXT: &str = "Einst stritten sich Nordwind und Sonne, wer von ihnen beiden wohl der Stärkere wäre, als ein Wanderer, \
der in einen warmen Mantel gehüllt war, des Weges daherkam. Sie wurden einig, dass derjenige für den Stärkeren gelten sollte, \
der den Wanderer zwingen würde, seinen Mantel abzunehmen.";

/// Was der Wirt tun soll
#[derive(Debug)]
pub enum Do {
    /// Befehl an die Klang-Ebene
    Cmd(String, Vec<Val>),
    /// Nachricht an scsynth, so viele Sekunden später
    Osc(f64, Vec<u8>),
    Log(&'static str, String),
    Save,
}

/// Verbindung zu den HTTP-Threads: fertiger Zustand hinaus, Tastendrücke herein
#[derive(Default)]
pub struct Web {
    state: Mutex<(String, Value)>,
    inbox: Mutex<Vec<(String, String, String)>>,
    seen: Mutex<HashMap<String, Instant>>,
}

impl Web {
    /// Zustand für das Gerät `who`, wenn der Schlüssel stimmt
    pub fn view(&self, key: &str, who: &str) -> Option<Value> {
        let mut v = {
            let s = self.state.lock().unwrap();
            if s.0.is_empty() {
                return Some(json!({"open": false, "people": [], "run": null})); // Server startet noch
            }
            if s.0 != key {
                return None;
            }
            s.1.clone()
        };
        let mine = !who.is_empty() && v["run"]["who"] == who;
        if mine {
            self.seen.lock().unwrap().insert(who.to_string(), Instant::now());
            v["run"].as_object_mut().unwrap().remove("who");
        } else {
            v["run"] = Value::Null;
        }
        Some(v)
    }

    pub fn act(&self, key: &str, who: &str, what: &str, id: &str) -> bool {
        if self.state.lock().unwrap().0 != key || key.is_empty() || who.is_empty() || who.len() > 40 {
            return false;
        }
        let mut b = self.inbox.lock().unwrap();
        if b.len() < 50 {
            b.push((who.to_string(), what.to_string(), id.to_string()));
        }
        true
    }

    fn quiet(&self, who: &str) -> f64 {
        self.seen.lock().unwrap().get(who).map_or(0.0, |t| t.elapsed().as_secs_f64())
    }
}

// ---------------------------------------------------------------- Einrichtung
#[derive(Clone, Debug, Default, PartialEq)]
struct Person {
    id: String,
    name: String,
    /// Mikroport in StageSync, Eingang der Tonkarte (ab 1), Kanal im Pult (0 = keiner)
    mic: i64,
    ch: i64,
    desk: i64,
    sings: bool,
    text: String,
    result: Value,
}

#[derive(Clone, Debug)]
struct Conf {
    open: bool,
    key: String,
    wing: bool,
    host: String,
    /// Kanalzug im Pult statt in StageSync
    in_desk: bool,
    target: Target,
    text: String,
    people: Vec<Person>,
    /// was gerade verstellt ist und zurückmuss
    held: Value,
}

fn short(v: &Value, max: usize) -> String {
    v.as_str().unwrap_or("").chars().filter(|c| !c.is_control() || *c == '\n').take(max).collect::<String>().trim().to_string()
}

fn new_key() -> String {
    let n = std::time::SystemTime::now().duration_since(std::time::UNIX_EPOCH).map(|d| d.as_nanos() as u64).unwrap_or(1);
    // zufällig genug, damit niemand den Schlüssel rät: Zeit und Zufall des Betriebssystems (RandomState)
    use std::hash::{BuildHasher, Hasher};
    let mut h = std::collections::hash_map::RandomState::new().build_hasher();
    h.write_u64(n);
    format!("{:012x}", h.finish() & 0xffff_ffff_ffff)
}

impl Conf {
    fn from_json(v: &Value) -> Conf {
        let int = |v: &Value, lo: i64, hi: i64, def: i64| v.as_f64().map_or(def, |x| x as i64).clamp(lo, hi);
        let mut people: Vec<Person> = Vec::new();
        for (i, p) in v["people"].as_array().into_iter().flatten().take(60).enumerate() {
            let mut id: String = short(&p["id"], 20).chars().filter(|c| c.is_ascii_alphanumeric()).collect();
            while id.is_empty() || people.iter().any(|q| q.id == id) {
                id.push_str(&format!("p{i}"));
            }
            let mic = int(&p["mic"], 1, 99, i as i64 + 1);
            people.push(Person { id, name: short(&p["name"], 40), mic, ch: int(&p["ch"], 1, 12, mic.min(12)), desk: int(&p["desk"], 0, 40, 0),
                                 sings: p["sings"] == true, text: short(&p["text"], 1500), result: p["result"].clone() });
        }
        let t = &v["target"];
        let d = Target::default();
        Conf { open: v["open"] == true, key: Some(short(&v["key"], 40)).filter(|k| k.len() >= 8).unwrap_or_else(new_key),
               wing: v["desk"]["kind"] == "wing", host: short(&v["desk"]["host"], 100), in_desk: v["desk"]["strip"] == "desk",
               target: Target { peak: t["peak"].as_f64().unwrap_or(d.peak).clamp(-24.0, -3.0), level: t["level"].as_f64().unwrap_or(d.level).clamp(-40.0, -16.0) },
               text: Some(short(&v["text"], 1500)).filter(|t| !t.is_empty()).unwrap_or_else(|| TEXT.into()), people, held: v["held"].clone() }
    }

    fn json(&self) -> Value {
        json!({"open": self.open, "key": self.key, "text": self.text, "target": {"peak": self.target.peak, "level": self.target.level},
               "desk": {"kind": if self.wing { "wing" } else { "none" }, "host": self.host, "strip": if self.in_desk { "desk" } else { "stage" }},
               "people": self.people.iter().map(|p| json!({"id": p.id, "name": p.name, "mic": p.mic, "ch": p.ch, "desk": p.desk,
                         "sings": p.sings, "text": p.text, "result": p.result})).collect::<Vec<_>>(), "held": self.held})
    }
}

/// Kanalzug als Einstellungen des WING-Kanals `n`
fn wing_strip(n: i64, s: &Strip) -> Vec<Ask> {
    let mut v = Vec::new();
    let mut set = |k: &str, x: Val| v.push(Ask::Set(format!("/ch/{n}/{k}"), x));
    let f = |x: f64| Val::F((x * 10.0).round() / 10.0);
    let on = |b: bool| Val::I(b as i64);
    let t = |x: &str| Val::S(x.into());
    // das Pult holt höchstens 12 dB nach dem Kompressor auf: der Rest geht davor, die Schwellen wandern mit
    let rest = (s.makeup - 12.0).max(0.0) + (s.makeup + 6.0).min(0.0);
    set("in/set/trim", f((s.trim + rest).clamp(-18.0, 18.0)));
    set("flt/lcf", f(s.lc));
    set("flt/lcs", t("24"));
    set("flt/lc", on(s.on));
    set("eq/mdl", t("STD"));
    set("eq/leq", t("SHV"));
    set("eq/lf", f(s.ls.0));
    set("eq/lg", f(s.ls.1));
    for (i, p) in s.pk.iter().enumerate() {
        set(&format!("eq/{}f", i + 1), f(p.0));
        set(&format!("eq/{}g", i + 1), f(p.1));
        set(&format!("eq/{}q", i + 1), Val::F(p.2.clamp(0.44, 10.0)));
    }
    set("eq/heq", t("SHV"));
    set("eq/hf", f(s.hs.0));
    set("eq/hg", f(s.hs.1));
    set("eq/on", on(s.on && s.eq_on));
    // ein Platz für beides: scharfe S-Laute stören mehr als etwas Rauschen
    if s.ds_on {
        set("gate/mdl", t("DS902"));
        set("gate/f", f(s.ds.0.clamp(800.0, 8000.0)));
        set("gate/range", f(s.ds.2.clamp(3.0, 12.0)));
        set("gate/mode", t("HF"));
    } else if s.gate_on {
        set("gate/mdl", t("GATE"));
        set("gate/thr", f(s.gate.0 + rest));
        set("gate/range", f(s.gate.1.max(3.0)));
        set("gate/ratio", t("1:2"));
        set("gate/att", f(5.0));
        set("gate/hld", f(80.0));
        set("gate/rel", f(300.0));
    }
    set("gate/on", on(s.on && (s.ds_on || s.gate_on)));
    let r = ["1.1", "1.2", "1.3", "1.5", "1.7", "2.0", "2.5", "3.0", "3.5", "4.0", "5.0", "6.0", "8.0"].into_iter()
        .min_by(|a, b| { let d = |x: &str| (x.parse::<f64>().unwrap() - s.comp.1).abs(); d(a).total_cmp(&d(b)) }).unwrap();
    set("dyn/mdl", t("COMP"));
    set("dyn/thr", f((s.comp.0 + rest).clamp(-60.0, 0.0)));
    set("dyn/ratio", t(r));
    set("dyn/det", t("RMS"));
    set("dyn/mix", f(100.0));
    set("dyn/auto", on(false));
    set("dyn/att", f(15.0));
    set("dyn/hld", f(10.0));
    set("dyn/rel", f(200.0));
    set("dyn/gain", f(s.makeup.clamp(-6.0, 12.0)));
    set("dyn/on", on(s.on && s.comp_on));
    v
}

const NODES: [&str; 4] = ["flt", "eq", "gate", "dyn"];

/// Pult-Kanal so stellen, wie er in `was` steht; `gain`/`strip`: welche Teile
fn put_back(was: &Value, gain: bool, strip: bool) -> Vec<Ask> {
    let mut v = Vec::new();
    let Some(n) = was["n"].as_i64() else { return v };
    if let (true, Some(a), Some(g)) = (gain, was["gaddr"].as_str(), was["gain"].as_f64()) {
        v.push(Ask::Set(a.into(), Val::F(g)));
    }
    if strip {
        for k in NODES {
            let Some(t) = was["nodes"][k].as_str() else { continue };
            // erst das Modell: davon hängt ab, welche Werte es gibt
            if let Some(m) = t.split(',').find_map(|x| x.strip_prefix("mdl=")).filter(|_| k != "flt") {
                v.push(Ask::Set(format!("/ch/{n}/{k}/mdl"), Val::S(m.into())));
            }
            v.push(Ask::Node(format!("/ch/{n}/{k}"), t.trim_end_matches(',').into()));
        }
        if let Some(t) = was["trim"].as_f64() {
            v.push(Ask::Set(format!("/ch/{n}/in/set/trim"), Val::F(t)));
        }
    }
    if let Some(m) = was["mute"].as_i64() {
        v.push(Ask::Set(format!("/ch/{n}/mute"), Val::I(m)));
    }
    v
}

// ---------------------------------------------------------------- Ablauf
#[derive(Clone, Copy, PartialEq, Debug)]
enum Step {
    /// Pult: Quelle des Kanals suchen, Stand merken
    Desk,
    Desk2,
    Signal,
    Noise,
    Normal,
    Ready,
    Loud,
    Soft,
    Sing,
    /// zu laut: Vorverstärker zurück, dann noch einmal
    Cool,
    /// Aufnahme schließen und auswerten
    Read,
    Gain,
    Plan,
    Put,
    Verify,
    Done,
    Help,
}

/// ein Abschnitt der Aufnahme: von, bis (Zeit des Wirts), Vorverstärker dabei
#[derive(Clone, Copy)]
struct Mark(f64, f64, f64);

type Audio = HashMap<&'static str, Vec<f32>>;

enum Work {
    Read(Result<(Audio, Takes), String>),
    Plan(Strip),
}

struct Run {
    who: String,
    person: Person,
    step: Step,
    since: f64,
    say: String,
    hint: String,
    /// was nach „Weiter“ in der Hilfe kommt
    resume: Step,
    fill: f64,
    gap: f64,
    /// in diesem Schritt: höchste Spitze, höchster Effektivwert, niedrigster (dB)
    peak: f64,
    rms: f64,
    low: f64,
    tries: u32,
    /// Grundpegel laut Anzeige
    floor: f64,
    normal: f64,
    loud: f64,
    /// seit wann ein anderer Eingang spricht
    other: Option<(usize, f64)>,
    rec: Option<(f64, PathBuf)>,
    /// `recMic` läuft
    rolling: bool,
    marks: HashMap<&'static str, Mark>,
    /// Vorverstärker: jetzt; `None` = nicht fernbedienbar
    gain: Option<f64>,
    gaddr: String,
    was: Value,
    job: Option<u64>,
    work: Option<Receiver<Work>>,
    audio: std::sync::Arc<Audio>,
    takes: Option<Takes>,
    /// Vorverstärker, auf den sich `takes` beziehen
    base: f64,
    strip: Strip,
    notes: Vec<String>,
    tip: String,
}

struct Guard {
    mic: i64,
    ch: usize,
    until: f64,
    lim: f64,
    since: Option<f64>,
}

pub struct Soundcheck {
    conf: Conf,
    pub wing: Wing,
    dir: PathBuf,
    /// Pegel je Eingang (dB): Spitze, Effektivwert, höchste und niedrigste der letzten Sekunden
    lv: Vec<(f64, f64, f64, f64)>,
    t_lv: f64,
    run: Option<Run>,
    guard: Option<Guard>,
    metering: bool,
    out: Vec<Do>,
    recs: i32,
    /// Aufnahmen löschen, sobald scsynth sie geschlossen hat
    trash: Vec<(f64, PathBuf)>,
    now: f64,
    /// Aufträge ans Pult, auf deren Ergebnis niemand wartet: Nummer, Meldung danach, was sonst von Hand zu tun ist
    loose: Vec<(u64, String, String)>,
    locked: bool,
    standby: bool,
}

fn db(x: f64) -> f64 {
    20.0 * x.max(1e-6).log10()
}
fn r1(x: f64) -> f64 {
    (x * 10.0).round() / 10.0
}

/// Abschnitte aus der (24 Bit, ein Kanal) Aufnahme von scsynth
fn read_rec(file: &Path, t0: f64, marks: &HashMap<&'static str, Mark>) -> Result<Audio, String> {
    let b = std::fs::read(file).map_err(|e| format!("Aufnahme fehlt: {e}"))?;
    let at = b.windows(4).take(4096).position(|w| w == b"data").ok_or("Aufnahme ist leer")? + 8;
    let all: Vec<f32> = b[at..].chunks_exact(3).map(|c| i32::from_le_bytes([0, c[0], c[1], c[2]]) as f32 / 2147483648.0).collect();
    marks.iter().map(|(k, m)| {
        let i = |t: f64| (((t - t0).max(0.0) * 48000.0) as usize).min(all.len());
        let x = all[i(m.0)..i(m.1)].to_vec();
        if x.len() < 24000 { Err(format!("Aufnahme „{k}“ ist zu kurz")) } else { Ok((*k, x)) }
    }).collect()
}

impl Soundcheck {
    pub fn new(data: &Path) -> Soundcheck {
        let v: Value = std::fs::read_to_string(data.join("soundcheck.json")).ok().and_then(|t| serde_json::from_str(&t).ok()).unwrap_or(json!({}));
        let conf = Conf::from_json(&v);
        let dir = data.join("state");
        // Reste eines abgebrochenen Soundchecks: Stimmen bleiben nicht liegen
        for f in std::fs::read_dir(&dir).into_iter().flatten().flatten() {
            if f.file_name().to_string_lossy().starts_with("soundcheck_") {
                std::fs::remove_file(f.path()).ok();
            }
        }
        let wing = Wing::new(if conf.wing { &conf.host } else { "" });
        Soundcheck { conf, wing, dir, lv: vec![(-120.0, -120.0, -120.0, -120.0); 12], t_lv: 0.0, run: None, guard: None, metering: false,
                     out: Vec::new(), recs: 0, trash: Vec::new(), now: 0.0, loose: Vec::new(), locked: false, standby: false }
    }

    fn cmd(&mut self, addr: String, v: Val) {
        self.out.push(Do::Cmd(addr, vec![v]));
    }
    fn log(&mut self, level: &'static str, text: String) {
        self.out.push(Do::Log(level, text));
    }

    /// Kanalzug dieses Mikroports an die Klang-Ebene
    fn send_strip(&mut self, mic: i64) {
        let s = self.conf.people.iter().find(|p| p.mic == mic && p.result["active"] == true && p.result["where"] != "desk")
            .map_or(json!({"on": false}), |p| p.result["strip"].clone());
        self.cmd(format!("/mic/{mic}/strip"), Val::S(s.to_string()));
    }

    fn send_strips(&mut self) {
        let mut mics: Vec<i64> = self.conf.people.iter().filter(|p| p.result.is_object()).map(|p| p.mic).collect();
        mics.sort();
        mics.dedup();
        for m in mics {
            self.send_strip(m);
        }
    }

    /// scsynth ist (wieder) da: Kanalzüge schicken; was beim Absturz verstellt war, zurückstellen
    pub fn engine_ready(&mut self) {
        self.metering = false;
        if self.run.is_some() {
            self.finish_run(false, "Ton-Engine wurde neu gestartet");
        }
        self.send_strips();
        self.release(true);
    }

    pub fn conf_json(&self) -> String {
        self.conf.json().to_string()
    }

    /// Für die Bedienplätze: Einrichtung, Ergebnisse, Verbindung zum Pult
    pub fn app_json(&self, now: f64) -> Value {
        let mut v = self.conf.json();
        v.as_object_mut().unwrap().remove("held");
        v["wing"] = json!({"up": self.wing.up(now), "info": self.wing.info});
        v
    }

    /// Laufender Soundcheck und Pegel der Darsteller (dB), oft
    pub fn live_json(&self) -> Value {
        let lv: Vec<i64> = self.lv.iter().map(|l| l.0.round() as i64).collect();
        let run = self.run.as_ref().map(|r| json!({"id": r.person.id, "step": format!("{:?}", r.step).to_lowercase(), "say": r.say, "hint": r.hint}));
        json!({"run": run, "lv": lv})
    }

    pub fn check(&self, now: f64) -> Vec<Value> {
        let mut v = Vec::new();
        if self.conf.wing && !self.conf.host.is_empty() && self.conf.open && !self.wing.up(now) {
            v.push(json!({"id": "", "level": "err", "text": format!("Soundcheck: Pult {} antwortet nicht", self.conf.host)}));
        }
        v
    }

    // ------------------------------------------------------------ Befehle der Bedienplätze
    pub fn command(&mut self, what: &str, args: &[Val]) {
        let text = |i: usize| match args.get(i) { Some(Val::S(s)) => s.clone(), _ => String::new() };
        let on = |i: usize| args.get(i).and_then(num).unwrap_or(0.0) > 0.0;
        let id = text(0);
        // abschalten muss auch in der Vorstellung gehen
        if self.locked && matches!(what, "set" | "tweak" | "undo" | "key") {
            return self.log("warn", "Show-Modus: Ändern ist gesperrt. Zum Bearbeiten erst entsperren.".into());
        }
        match what {
            "set" => {
                let Ok(v) = serde_json::from_str::<Value>(&id) else { return };
                let mut c = Conf::from_json(&v);
                // Ergebnisse, Schlüssel und Freigabe gehören dem Server
                (c.open, c.key, c.held) = (self.conf.open, self.conf.key.clone(), self.conf.held.clone());
                let mut drop: Vec<i64> = self.conf.people.iter().filter(|p| p.result.is_object()).map(|p| p.mic).collect();
                for p in &mut c.people {
                    let old = self.conf.people.iter().find(|o| o.id == p.id);
                    // anderes Mikrofon: die alte Einstellung gilt dafür nicht
                    p.result = old.filter(|o| (o.mic, o.ch, o.desk) == (p.mic, p.ch, p.desk)).map_or(Value::Null, |o| o.result.clone());
                }
                if let Some(r) = &self.run {
                    if !c.people.contains(&r.person) {
                        self.finish_run(false, "Die Technik hat etwas geändert");
                    }
                }
                self.conf = c;
                drop.retain(|m| !self.conf.people.iter().any(|p| p.mic == *m && p.result.is_object()));
                for m in drop {
                    self.send_strip(m);
                }
                self.send_strips();
                self.wing.connect(if self.conf.wing { &self.conf.host } else { "" });
            }
            "open" => {
                if self.locked && on(0) {
                    return self.log("warn", "Show-Modus: Soundcheck ist gesperrt. Erst entsperren.".into());
                }
                self.conf.open = on(0);
                if !self.conf.open && self.run.is_some() {
                    self.finish_run(false, "Der Soundcheck wurde geschlossen");
                }
            }
            "key" => self.conf.key = new_key(),
            "cancel" => self.finish_run(false, "Die Technik hat abgebrochen"),
            "ab" | "tweak" => {
                let Some(i) = self.conf.people.iter().position(|p| p.id == id && p.result.is_object()) else { return };
                let mic = self.conf.people[i].mic;
                if what == "ab" {
                    self.conf.people[i].result["active"] = json!(on(1));
                } else if let Ok(v) = serde_json::from_str::<Value>(&text(1)) {
                    self.conf.people[i].result["strip"] = Strip::from_json(&v).json();
                }
                self.activate(i, mic);
            }
            // ganzen Soundcheck zurücknehmen, auch den Vorverstärker
            "undo" => {
                let Some(i) = self.conf.people.iter().position(|p| p.id == id && p.result.is_object()) else { return };
                let (p, now_desk) = (self.conf.people[i].clone(), self.conf.people[i].result["where"] == "desk");
                self.conf.people[i].result = p.result["prev"].clone();
                let was = &p.result["was"];
                let a = put_back(was, true, now_desk);
                self.desk_job(a, format!("{}: Pult zurückgestellt", p.name));
                self.send_strip(p.mic);
                self.log("info", format!("Soundcheck von {} zurückgenommen", p.name));
            }
            _ => return,
        }
        self.out.push(Do::Save);
    }

    /// Ergebnis von Person `i` ein- oder ausschalten; ein Mikroport gehört immer nur einem
    fn activate(&mut self, i: usize, mic: i64) {
        let r = self.conf.people[i].result.clone();
        let on = r["active"] == true;
        if on {
            for (k, p) in self.conf.people.iter_mut().enumerate() {
                if k != i && p.mic == mic && p.result.is_object() {
                    p.result["active"] = json!(false);
                }
            }
        }
        self.send_strip(mic);
        if r["where"] == "desk" {
            let n = self.conf.people[i].desk;
            let a = if on { wing_strip(n, &Strip::from_json(&r["strip"])) } else {
                let mut was = r["was"].clone();
                was["mute"] = Value::Null;
                put_back(&was, false, true)
            };
            self.desk_job(a, String::new());
        }
    }

    fn desk_job(&mut self, a: Vec<Ask>, done: String) {
        if !a.is_empty() && self.conf.wing {
            let hand: Vec<String> = a.iter().filter_map(|a| match a {
                Ask::Set(k, v) if k.ends_with("/g") => Some(format!("Vorverstärker {} auf {:.1} dB", &k[7..k.len() - 2], num(v)?)),
                Ask::Set(k, Val::I(0)) if k.ends_with("/mute") => Some(format!("Kanal {} wieder öffnen", &k[4..k.len() - 5])),
                _ => None,
            }).collect();
            let hand = if hand.is_empty() { String::new() } else { format!(" – bitte am Pult von Hand: {}", hand.join(", ")) };
            let id = self.wing.ask(a);
            self.loose.push((id, done, hand));
        }
    }

    // ------------------------------------------------------------ Takt
    /// Pegel aller Eingänge: Spitze, Effektivwert, Spitze, …
    pub fn levels(&mut self, v: &[f64], now: f64) {
        let dt = (now - self.t_lv).clamp(0.0, 0.2);
        self.t_lv = now;
        for (l, p) in self.lv.iter_mut().zip(v.chunks_exact(2)) {
            let (peak, rms) = (db(p[0]), db(p[1]));
            // gleitende Spanne der letzten Sekunden; vorher war Ruhe → neu beginnen
            *l = if l.1 < -119.0 { (peak, rms, rms, rms) } else { (peak, rms, rms.max(l.2 - 6.0 * dt), rms.min(l.3 + 10.0 * dt)) };
        }
        self.guard_step(now);
        self.listen(dt, now);
    }

    fn guard_step(&mut self, now: f64) {
        let Some(g) = &mut self.guard else { return };
        if now > g.until {
            self.guard = None;
            return;
        }
        let rms = self.lv[g.ch].1;
        if rms < g.lim {
            g.since = None;
        } else if now - *g.since.get_or_insert(now) > 0.6 {
            let mic = g.mic;
            self.guard = None;
            self.cmd(format!("/mic/{mic}/mute"), Val::I(1));
            self.log("err", format!("Mikroport {mic} pfeift nach dem Soundcheck – stumm geschaltet. Fader zurücknehmen, dann wieder öffnen."));
            if let Some(r) = self.run.as_mut().filter(|r| r.step == Step::Done) {
                r.say = "Es hat gepfiffen".into();
                r.hint = "Dein Mikro ist jetzt stumm. Sag bitte der Tontechnik Bescheid.".into();
            }
        }
    }

    pub fn tick(&mut self, now: f64, locked: bool, standby: bool, web: &Web, muted: &dyn Fn(i64) -> Option<bool>) -> Vec<Do> {
        (self.now, self.locked, self.standby) = (now, locked, standby);
        self.trash.retain(|(t, f)| *t > now || std::fs::remove_file(f).is_err_and(|e| e.kind() != std::io::ErrorKind::NotFound));
        if !standby {
            self.wing.poll(now);
        }
        for (id, done, hand) in std::mem::take(&mut self.loose) {
            match self.wing.take(id) {
                None => self.loose.push((id, done, hand)),
                Some(Err(e)) => self.log("err", format!("Soundcheck: {e}{hand}")),
                Some(Ok(_)) if !done.is_empty() => self.log("info", done),
                Some(Ok(_)) => {}
            }
        }
        if self.conf.open && (locked || standby) {
            if self.run.is_some() {
                self.finish_run(false, "Die Vorstellung beginnt");
            }
            if locked && !standby {
                self.conf.open = false;
                self.out.push(Do::Save);
                self.log("info", "Show-Modus: Soundcheck geschlossen".into());
            }
        }
        let inbox = std::mem::take(&mut *web.inbox.lock().unwrap());
        if self.conf.open && !standby {
            for (who, what, id) in inbox {
                self.press(&who, &what, &id, now, web, muted);
            }
        }
        if let Some(r) = &self.run {
            if web.quiet(&r.who) > GONE {
                if r.step == Step::Done {
                    self.run = None;
                } else {
                    let n = r.person.name.clone();
                    self.finish_run(false, "");
                    self.log("info", format!("Soundcheck von {n} abgebrochen: Handy ist weg"));
                }
            }
        }
        self.advance(now);
        let want = (self.conf.open && !standby) || self.run.is_some() || self.guard.is_some();
        if want != self.metering {
            self.metering = want;
            self.out.push(Do::Osc(0.0, if want {
                osc::msg("/s_new", &[Arg::S("micMeter"), Arg::I(N_METER), Arg::I(1), Arg::I(0)])
            } else {
                osc::msg("/n_free", &[Arg::I(N_METER)])
            }));
        }
        *web.state.lock().unwrap() = (self.conf.key.clone(), self.view());
        std::mem::take(&mut self.out)
    }

    fn view(&self) -> Value {
        let open = self.conf.open && !self.locked && !self.standby;
        let run = self.run.as_ref().map(|r| {
            let l = self.lv[(r.person.ch - 1) as usize];
            let order = [Step::Signal, Step::Noise, Step::Normal, Step::Loud, Step::Soft, Step::Sing, Step::Plan];
            let at = match r.step {
                Step::Desk | Step::Desk2 => Step::Signal,
                Step::Ready | Step::Cool => Step::Loud,
                Step::Read | Step::Gain | Step::Put | Step::Verify | Step::Done => Step::Plan,
                Step::Help => r.resume,
                s => s,
            };
            let steps: Vec<Step> = order.into_iter().filter(|s| *s != Step::Sing || r.person.sings).collect();
            let speak = matches!(r.step, Step::Normal | Step::Loud | Step::Soft | Step::Verify);
            json!({"who": r.who, "name": r.person.name, "step": format!("{:?}", r.step).to_lowercase(), "say": r.say, "hint": r.hint,
                   "tip": r.tip, "level": ((l.0 + 60.0) / 60.0).clamp(0.0, 1.0), "fill": r.fill.clamp(0.0, 1.0),
                   "at": steps.iter().position(|s| *s == at).unwrap_or(0), "of": steps.len(),
                   "text": if speak { if r.person.text.is_empty() { self.conf.text.as_str() } else { r.person.text.as_str() } } else { "" },
                   "next": match r.step { Step::Ready => "Ich bin bereit", Step::Help => "Weiter", _ => "" }})
        });
        json!({"open": open, "busy": self.run.as_ref().map(|r| r.person.name.clone()), "run": run,
               "people": if open { self.conf.people.iter().filter(|p| !p.name.is_empty())
                   .map(|p| json!({"id": p.id, "name": p.name, "at": p.result["at"]})).collect::<Vec<_>>() } else { vec![] }})
    }

    fn press(&mut self, who: &str, what: &str, id: &str, now: f64, web: &Web, muted: &dyn Fn(i64) -> Option<bool>) {
        let mine = self.run.as_ref().is_some_and(|r| r.who == who);
        match what {
            "start" => {
                if self.run.as_ref().is_some_and(|r| r.who != who && r.step != Step::Done) {
                    return; // einer nach dem anderen; die Seite zeigt, wer dran ist
                }
                if mine {
                    self.finish_run(false, "");
                }
                let Some(p) = self.conf.people.iter().find(|p| p.id == id).cloned() else { return };
                web.seen.lock().unwrap().insert(who.into(), Instant::now());
                self.start(who, p, now, muted);
            }
            "cancel" if mine => self.finish_run(false, ""),
            "next" if mine => {
                let r = self.run.as_mut().unwrap();
                match r.step {
                    Step::Ready => self.go(Step::Loud, now),
                    Step::Help => {
                        let s = r.resume;
                        self.go(s, now);
                    }
                    _ => {}
                }
            }
            "help" if mine => {
                let r = self.run.as_ref().unwrap();
                let t = format!("{} braucht Hilfe beim Soundcheck (Mikroport {})", r.person.name, r.person.mic);
                self.log("warn", t);
            }
            _ => {}
        }
    }

    fn start(&mut self, who: &str, p: Person, now: f64, muted: &dyn Fn(i64) -> Option<bool>) {
        self.guard = None;
        self.release(true); // von einem früheren Lauf darf nichts übrig sein
        let stage = muted(p.mic);
        let desk = self.conf.wing && p.desk > 0;
        self.log("info", format!("Soundcheck: {} (Mikroport {})", p.name, p.mic));
        // erst merken, dann verstellen: so findet auch ein Neustart zurück
        self.conf.held = json!({"mic": p.mic, "mute": stage});
        self.out.push(Do::Save);
        if stage.is_some() {
            self.cmd(format!("/mic/{}/mute", p.mic), Val::I(1));
        }
        self.run = Some(Run { who: who.into(), person: p.clone(), step: Step::Signal, since: now, say: String::new(), hint: String::new(),
            resume: Step::Signal, fill: 0.0, gap: 0.0, peak: -120.0, rms: -120.0, low: 0.0, tries: 0, floor: -70.0, normal: -120.0, loud: -120.0, other: None,
            rec: None, rolling: false, marks: HashMap::new(), gain: None, gaddr: String::new(), was: Value::Null, job: None, work: None,
            audio: Default::default(), takes: None, base: 0.0, strip: Strip::default(), notes: Vec::new(), tip: String::new() });
        self.go(if desk { Step::Desk } else { Step::Signal }, now);
    }

    /// Stummschaltung (und mit `all` alles andere im Pult) zurückstellen
    fn release(&mut self, all: bool) {
        let h = std::mem::take(&mut self.conf.held);
        if !h.is_object() {
            return;
        }
        if let (Some(m), Some(on)) = (h["mic"].as_i64(), h["mute"].as_bool()) {
            self.cmd(format!("/mic/{m}/mute"), Val::I(on as i64));
        }
        let a = put_back(&h["desk"], all, all);
        self.desk_job(a, String::new());
        self.out.push(Do::Save);
    }

    /// Lauf beenden. `ok`: Einstellungen bleiben, sonst alles wie vorher
    fn finish_run(&mut self, ok: bool, why: &str) {
        let Some(mut r) = self.run.take() else { return };
        self.stop_rec(&mut r);
        if r.step == Step::Done {
            return;
        }
        if let Some((_, f)) = r.rec.take() {
            self.trash.push((self.now + 1.5, f));
        }
        self.release(!ok);
        if !ok {
            self.send_strip(r.person.mic);
            if !why.is_empty() {
                self.log("info", format!("Soundcheck von {} abgebrochen: {why}", r.person.name));
            }
        }
    }

    fn start_rec(&mut self, now: f64) {
        self.recs += 1;
        let buf = BUF + self.recs % 8;
        let f = self.dir.join(format!("soundcheck_{}.wav", self.recs));
        let path = std::fs::canonicalize(&self.dir).unwrap_or(self.dir.clone()).join(f.file_name().unwrap());
        let ch = self.run.as_ref().unwrap().person.ch - 1;
        self.out.push(Do::Osc(0.0, osc::msg("/b_alloc", &[Arg::I(buf), Arg::I(32768), Arg::I(1)])));
        self.out.push(Do::Osc(0.05, osc::msg("/b_write", &[Arg::I(buf), Arg::S(&path.to_string_lossy()), Arg::S("wav"), Arg::S("int24"), Arg::I(0), Arg::I(0), Arg::I(1)])));
        self.out.push(Do::Osc(0.25, osc::msg("/s_new", &[Arg::S("recMic"), Arg::I(N_REC + self.recs), Arg::I(1), Arg::I(0),
                                                         Arg::S("ch"), Arg::F(ch as f32), Arg::S("buf"), Arg::F(buf as f32)])));
        let r = self.run.as_mut().unwrap();
        r.rec = Some((now + 0.25 + crate::LEAD, f));
        r.rolling = true;
        r.marks.clear();
    }

    /// Aufnahme anhalten; nach 0,6 s ist die Datei fertig
    fn stop_rec(&mut self, r: &mut Run) {
        if std::mem::take(&mut r.rolling) {
            let buf = BUF + self.recs % 8;
            self.out.push(Do::Osc(0.0, osc::msg("/n_free", &[Arg::I(N_REC + self.recs)])));
            self.out.push(Do::Osc(0.3, osc::msg("/b_close", &[Arg::I(buf)])));
            self.out.push(Do::Osc(0.5, osc::msg("/b_free", &[Arg::I(buf)])));
        }
    }

    fn help(&mut self, say: &str, hint: String, resume: Step, now: f64) {
        let r = self.run.as_mut().unwrap();
        let t = format!("Soundcheck {} (Mikroport {}): {say} – {hint}", r.person.name, r.person.mic);
        (r.step, r.since, r.resume, r.say, r.hint) = (Step::Help, now, resume, say.into(), hint);
        self.log("warn", t);
    }

    /// Schritt beginnen
    fn go(&mut self, step: Step, now: f64) {
        let r = self.run.as_mut().unwrap();
        let name = r.person.name.clone();
        let from = r.step;
        (r.step, r.since, r.fill, r.gap, r.peak, r.rms, r.low, r.other) = (step, now, 0.0, 0.0, -120.0, -120.0, 0.0, None);
        let (say, hint) = match step {
            Step::Desk | Step::Desk2 => ("Einen Moment …".into(), String::new()),
            Step::Signal => (format!("Hallo {name}!"), "Setz dein Mikro so auf wie in der Vorstellung und sag ein paar Worte.".into()),
            Step::Noise => ("Jetzt kurz ganz still sein".into(), "Einfach stehen bleiben und nichts sagen.".into()),
            Step::Normal => ("Lies das bitte vor".into(), "So, wie du auf der Bühne normal sprichst.".into()),
            Step::Ready if from == Step::Loud => ("Trau dich, noch lauter!".into(), "So laut wie an deiner lautesten Stelle im Stück.".into()),
            Step::Ready if from == Step::Cool => ("Das war richtig laut".into(), "Ich habe Platz gemacht. Bitte noch einmal genauso laut.".into()),
            Step::Ready => ("Gleich wird es laut".into(), "Sprich so laut wie an deiner lautesten Stelle im Stück. Ruhig rufen, wenn du dort rufst.".into()),
            Step::Loud => ("Jetzt laut!".into(), "So laut wie an deiner lautesten Stelle.".into()),
            Step::Soft => ("Und jetzt leise".into(), "Wie an deiner leisesten Stelle, aber nicht flüstern, wenn du es im Stück nicht tust.".into()),
            Step::Sing => ("Sing etwas".into(), "Am besten ein Stück aus deiner lautesten Nummer.".into()),
            Step::Cool | Step::Read | Step::Gain | Step::Plan | Step::Put => ("Ich stelle dein Mikro ein …".into(), "Das dauert ein paar Sekunden.".into()),
            Step::Verify => ("Noch einmal laut".into(), "Zur Kontrolle, so laut wie vorhin.".into()),
            Step::Done => (format!("Fertig, {name}!"), "Dein Mikro ist eingestellt. Lass es genau so sitzen.".into()),
            Step::Help => return,
        };
        (r.say, r.hint) = (say, hint);
        if step == Step::Desk {
            let n = r.person.desk;
            let a = ["conn/grp", "conn/in", "set/altsrc", "conn/altgrp", "conn/altin"].map(|k| Ask::Get(format!("/ch/{n}/in/{k}")));
            r.job = Some(self.wing.ask(a.to_vec()));
        }
        if step == Step::Signal {
            r.tries = 0;
        }
        if step == Step::Noise && r.rec.is_none() {
            self.start_rec(now);
        }
        if step == Step::Read {
            self.run.as_mut().unwrap().tries = 0;
            let mut r = self.run.take().unwrap();
            self.stop_rec(&mut r);
            self.run = Some(r);
        }
    }

    /// Abschnitt der Aufnahme festhalten, der mit dem laufenden Schritt entstanden ist
    fn mark(&mut self, k: &'static str, now: f64) {
        let r = self.run.as_mut().unwrap();
        r.marks.insert(k, Mark(r.since + 0.15, now, r.gain.unwrap_or(0.0)));
    }

    /// neue Pegel im laufenden Schritt auswerten
    fn listen(&mut self, dt: f64, now: f64) {
        let Some(r) = &mut self.run else { return };
        let me = (r.person.ch - 1) as usize;
        let (peak, rms, ..) = self.lv[me];
        if now - r.since < 0.15 {
            return; // die Spitzenanzeige hängt noch am vorigen Schritt
        }
        r.peak = r.peak.max(peak);
        r.rms = r.rms.max(rms);
        r.low = r.low.min(rms);
        let over = match r.step { Step::Soft => 5.0, _ => 10.0 };
        let on = rms > (r.floor + over).max(-68.0);
        r.gap = if on { 0.0 } else { r.gap + dt };
        // kurze Pausen zwischen Wörtern zählen als Sprechen
        let talk = r.gap < 0.3 && now - r.since > 0.3;
        let (t, limit) = (now - r.since, 45.0);
        let need = match r.step { Step::Normal => 9.0, Step::Loud | Step::Soft => 5.0, Step::Sing => 8.0, Step::Verify => 3.0, _ => 0.0 };
        if need > 0.0 && talk {
            r.fill += dt / need;
        }
        // zu laut: gleich handeln, nicht erst am Ende
        if matches!(r.step, Step::Normal | Step::Loud | Step::Soft | Step::Sing) && peak > CLIP {
            if let Some(g) = r.gain.filter(|g| *g > PRE.0 + 3.0) {
                let to = (g - 12.0).max(PRE.0);
                let a = r.gaddr.clone();
                r.resume = if matches!(r.step, Step::Soft | Step::Loud) { Step::Ready } else { r.step };
                let back = r.resume;
                self.go(Step::Cool, now);
                let id = self.wing.ask(vec![Ask::Set(a, Val::F(to))]);
                let r = self.run.as_mut().unwrap();
                (r.job, r.resume) = (Some(id), back);
            } else {
                self.help("Dein Mikro übersteuert", "Bitte hol kurz die Tontechnik: Vorverstärker etwa 12 dB zurück, oder am Sender die Empfindlichkeit verringern. Danach tippe auf Weiter.".into(),
                          Step::Signal, now);
                self.restart_rec();
            }
            return;
        }
        match r.step {
            Step::Signal => {
                // Sprache schwankt; Rauschen oder Brummen bleibt gleich
                let speaks = |l: &(f64, f64, f64, f64)| l.2 > -58.0 && l.2 - l.3 > 9.0 && l.1 > l.2 - 25.0;
                if speaks(&self.lv[me]) {
                    r.fill += dt / 1.2;
                    r.other = None;
                } else {
                    let loud = (0..self.lv.len()).filter(|k| *k != me && speaks(&self.lv[*k]) && self.lv[*k].2 > self.lv[me].2 + 12.0)
                        .max_by(|a, b| self.lv[*a].2.total_cmp(&self.lv[*b].2));
                    match (loud, r.other) {
                        (Some(k), Some((o, s))) if k == o && now - s > 1.5 => {
                            r.say = "Du sprichst in ein anderes Mikro".into();
                            r.hint = match self.conf.people.iter().find(|p| p.ch as usize == k + 1) {
                                Some(p) => format!("Ich höre dich auf dem Mikro von {}. Tauscht bitte die Sender.", p.name),
                                None => format!("Ich höre dich auf Eingang {} statt {}. Hol bitte die Tontechnik.", k + 1, me + 1),
                            };
                        }
                        (Some(k), o) if o.is_none_or(|o| o.0 != k) => r.other = Some((k, now)),
                        (None, _) if t > 9.0 => {
                            r.say = "Ich höre dich noch nicht".into();
                            r.hint = "Ist der Sender an und nicht stumm? Steckt das Mikrofon fest? Sprich einfach weiter.".into();
                        }
                        _ => {}
                    }
                }
                if r.fill >= 1.0 {
                    self.go(Step::Noise, now);
                }
            }
            Step::Noise => {
                r.fill = t / 4.5;
                // die erste halbe Sekunde ist noch das letzte Wort
                if t < 0.8 {
                    (r.rms, r.low) = (-120.0, 0.0);
                } else if t >= 4.5 {
                    if r.rms > r.low + 15.0 && r.rms > -58.0 && r.tries < 2 {
                        r.tries += 1;
                        self.go(Step::Noise, now);
                        let r = self.run.as_mut().unwrap();
                        r.say = "Da war noch etwas zu hören".into();
                        r.hint = "Bitte noch einmal ganz still sein.".into();
                    } else {
                        r.floor = (r.low + 3.0).min(r.rms);
                        r.tries = 0;
                        r.since += 0.65;
                        self.mark("noise", now);
                        self.go(Step::Normal, now);
                    }
                }
            }
            Step::Normal if r.fill >= 1.0 => {
                r.normal = r.rms;
                self.mark("normal", now);
                self.go(Step::Ready, now);
            }
            Step::Loud if r.fill >= 1.0 => {
                if r.rms < r.normal + 3.0 && r.tries == 0 {
                    r.tries = 1;
                    return self.go(Step::Ready, now);
                }
                r.loud = r.rms;
                self.mark("loud", now);
                self.go(Step::Soft, now);
            }
            Step::Soft if r.fill >= 1.0 => {
                let sings = r.person.sings;
                self.mark("soft", now);
                self.go(if sings { Step::Sing } else { Step::Read }, now);
            }
            Step::Sing if r.fill >= 1.0 => {
                r.loud = r.loud.max(r.rms);
                self.mark("sing", now);
                self.go(Step::Read, now);
            }
            Step::Verify if r.fill >= 1.0 || t > 20.0 => {
                let (g, peak) = (r.gain.unwrap_or(0.0), r.peak);
                if peak > -3.0 && r.tries < 2 {
                    // lauter als vorhin: Vorverstärker um das Zuviel zurück
                    r.tries += 1;
                    let to = g + self.conf.target.peak - peak;
                    return self.set_gain(to, now);
                }
                self.done(now);
            }
            Step::Normal | Step::Loud | Step::Soft | Step::Sing if t > limit => {
                self.help("Ich höre dich kaum", "Prüf bitte, ob das Mikro richtig sitzt und der Sender an ist. Danach tippe auf Weiter.".into(), Step::Signal, now);
                self.restart_rec();
            }
            _ => {}
        }
    }

    /// Aufnahme verwerfen; `Noise` beginnt eine neue
    fn restart_rec(&mut self) {
        let Some(mut r) = self.run.take() else { return };
        self.stop_rec(&mut r);
        if let Some((_, f)) = r.rec.take() {
            self.trash.push((self.now + 1.5, f));
        }
        self.run = Some(r);
    }

    /// Vorverstärker steht jetzt auf `g`: bisher gemessene Pegel mitnehmen
    fn new_gain(&mut self, v: &HashMap<String, Val>) {
        let r = self.run.as_mut().unwrap();
        let (Some(g), Some(old)) = (v.get(&r.gaddr).and_then(num), r.gain) else { return };
        for x in [&mut r.floor, &mut r.normal, &mut r.loud] {
            *x += g - old;
        }
        r.gain = Some(g);
    }

    fn set_gain(&mut self, to: f64, now: f64) {
        let a = Ask::Set(self.run.as_ref().unwrap().gaddr.clone(), Val::F(to.clamp(PRE.0, PRE.1)));
        self.go(Step::Gain, now);
        let id = self.wing.ask(vec![a]);
        self.run.as_mut().unwrap().job = Some(id);
    }

    /// Schritte, die auf Pult, Datei oder Rechnung warten
    fn advance(&mut self, now: f64) {
        let Some(r) = &mut self.run else { return };
        let n = r.person.desk;
        let got = r.job.and_then(|id| self.wing.take(id));
        if got.is_some() {
            r.job = None;
        }
        match r.step {
            Step::Desk => match got {
                None => {}
                Some(Err(e)) => self.no_desk(&e, now),
                Some(Ok(v)) => {
                    let s = |k: &str| match v.get(&format!("/ch/{n}/in/{k}")) { Some(Val::S(s)) => s.clone(), _ => String::new() };
                    let i = |k: &str| v.get(&format!("/ch/{n}/in/{k}")).and_then(num).unwrap_or(0.0) as i64;
                    let (grp, no) = if i("set/altsrc") > 0 { (s("conn/altgrp"), i("conn/altin")) } else { (s("conn/grp"), i("conn/in")) };
                    if !["LCL", "A", "B", "C"].contains(&grp.as_str()) || no < 1 {
                        return self.no_desk(&format!("Kanal {n} hängt an keinem Vorverstärker ({grp} {no})"), now);
                    }
                    r.gaddr = format!("/io/in/{grp}/{no}/g");
                    let mut a = vec![Ask::Get(r.gaddr.clone()), Ask::Get(format!("/ch/{n}/in/set/trim")), Ask::Get(format!("/ch/{n}/mute"))];
                    a.extend(NODES.map(|k| Ask::Dump(format!("/ch/{n}/{k}"))));
                    r.job = Some(self.wing.ask(a));
                    r.step = Step::Desk2;
                }
            },
            Step::Desk2 => match got {
                None => {}
                Some(Err(e)) => self.no_desk(&e, now),
                Some(Ok(v)) => {
                    let g = v.get(&r.gaddr).and_then(num);
                    let val = |k: &str| v.get(&format!("/ch/{n}/{k}"));
                    let nodes: serde_json::Map<String, Value> = NODES.iter()
                        .filter_map(|k| match val(k) { Some(Val::S(t)) => Some((k.to_string(), json!(t))), _ => None }).collect();
                    let in_desk = self.conf.in_desk;
                    r.gain = g;
                    r.was = json!({"n": n, "gaddr": r.gaddr, "gain": g, "trim": val("in/set/trim").and_then(num), "nodes": nodes});
                    let mut desk = r.was.clone();
                    // Kanalzug im Pult: dann kommt das Signal dahinter an und wird ohne ihn gemessen. Sonst den Kanal stumm:
                    // so kommt der Darsteller auch nicht über das Pult auf die Anlage.
                    let a: Vec<Ask> = if in_desk {
                        let mut a: Vec<Ask> = ["flt/lc", "eq/on", "gate/on", "dyn/on"].iter().map(|k| Ask::Set(format!("/ch/{n}/{k}"), Val::I(0))).collect();
                        a.push(Ask::Set(format!("/ch/{n}/in/set/trim"), Val::F(0.0)));
                        a
                    } else {
                        desk["mute"] = json!(val("mute").and_then(num).unwrap_or(0.0) as i64);
                        desk["nodes"] = Value::Null;
                        desk["trim"] = Value::Null;
                        vec![Ask::Set(format!("/ch/{n}/mute"), Val::I(1))]
                    };
                    self.conf.held["desk"] = desk;
                    self.out.push(Do::Save);
                    self.desk_job(a, String::new());
                    self.go(Step::Signal, now);
                }
            },
            Step::Cool => {
                if let Some(a) = got {
                    let back = r.resume;
                    match a {
                        Ok(v) => {
                            self.new_gain(&v);
                            self.go(back, now);
                        }
                        Err(e) => {
                            self.help("Das Pult antwortet nicht", format!("Bitte hol kurz die Tontechnik ({e})."), Step::Signal, now);
                            self.restart_rec();
                        }
                    }
                }
            }
            Step::Read if r.work.is_none() && now - r.since > 0.9 => {
                let (t0, f) = r.rec.clone().unwrap();
                let (marks, (tx, rx)) = (r.marks.clone(), channel());
                r.base = r.gain.unwrap_or(0.0);
                let base = r.base;
                std::thread::spawn(move || {
                    let a = read_rec(&f, t0, &marks);
                    std::fs::remove_file(&f).ok();
                    tx.send(Work::Read(a.and_then(|a| {
                        // alles auf den Vorverstärker umrechnen, wie er jetzt steht
                        let up = |k: &str| base - marks[k].2;
                        let noise = Take::silence(a.get("noise").ok_or("Stille fehlt")?).shift(up("noise"));
                        let take = |k: &'static str| a.get(k).map(|x| Take::analyse(x, Some(&noise.shift(-up(k)))).shift(up(k)));
                        let part = |k: &'static str| take(k).ok_or(format!("„{k}“ fehlt"));
                        let t = Takes { normal: part("normal")?, loud: part("loud")?, soft: part("soft")?, sing: take("sing"), noise: noise.clone() };
                        Ok((a, t))
                    }))).ok();
                });
                r.work = Some(rx);
            }
            Step::Read => {
                let Some(Ok(Work::Read(w))) = r.work.as_ref().map(|w| w.try_recv()) else {
                    if now - r.since > 30.0 {
                        self.fail("Auswertung dauert zu lange", now);
                    }
                    return;
                };
                r.work = None;
                match w {
                    Err(e) => self.fail(&e, now),
                    Ok((_, t)) if t.normal.active < 2.0 || t.loud.active < 1.0 => {
                        self.help("Ich habe dich kaum verstanden", "Prüf bitte, ob das Mikro richtig sitzt. Danach tippe auf Weiter, dann noch einmal von vorn.".into(), Step::Signal, now);
                        self.run.as_mut().unwrap().rec = None;
                    }
                    Ok((a, t)) => {
                        r.audio = a.into();
                        let want = t.gain(&self.conf.target);
                        r.takes = Some(t);
                        match r.gain {
                            // Kleinigkeiten lohnen kein Verstellen
                            Some(g) if want.abs() >= 1.5 => self.set_gain(g + want, now),
                            _ => self.make_plan(now),
                        }
                    }
                }
            }
            Step::Gain => match got {
                None => {}
                Some(Err(e)) => {
                    self.log("err", format!("Soundcheck: Vorverstärker nicht gestellt: {e}"));
                    self.make_plan(now);
                }
                Some(Ok(v)) => {
                    self.new_gain(&v);
                    self.make_plan(now);
                }
            },
            Step::Plan => {
                let Some(Ok(Work::Plan(s))) = r.work.as_ref().map(|w| w.try_recv()) else { return };
                r.work = None;
                r.strip = s;
                if self.conf.in_desk && r.gain.is_some() {
                    let a = wing_strip(n, &r.strip);
                    r.job = Some(self.wing.ask(a));
                    r.step = Step::Put;
                } else {
                    self.check_loud(now);
                }
            }
            Step::Put => match got {
                None => {}
                Some(Err(e)) => self.fail(&format!("Pult nicht eingestellt: {e}"), now),
                Some(Ok(v)) => {
                    // was das Pult anders verstanden hat, soll die Technik wissen
                    let off: Vec<String> = wing_strip(n, &r.strip).into_iter().filter_map(|a| match a {
                        Ask::Set(k, Val::F(w)) => v.get(&k).and_then(num).filter(|x| (x - w).abs() > 0.6 + w.abs() * 0.06).map(|x| format!("{k} = {x:.1} statt {w:.1}")),
                        Ask::Set(k, Val::S(w)) => v.get(&k).filter(|x| **x != Val::S(w.clone()) && num(x) != w.parse().ok()).map(|x| format!("{k} = {x:?} statt {w}")),
                        _ => None,
                    }).collect();
                    if !off.is_empty() {
                        r.notes.push(format!("Pult weicht ab: {}", off.join(", ")));
                    }
                    self.check_loud(now);
                }
            },
            _ => {}
        }
    }

    /// Pult nicht steuerbar: der Soundcheck geht trotzdem, nur der Vorverstärker bleibt, wie er ist
    fn no_desk(&mut self, why: &str, now: f64) {
        self.log("warn", format!("Soundcheck ohne Pult: {why}"));
        let r = self.run.as_mut().unwrap();
        r.gain = None;
        r.notes.push(format!("Vorverstärker nicht gestellt: {why}"));
        self.go(Step::Signal, now);
    }

    fn fail(&mut self, why: &str, now: f64) {
        self.log("err", format!("Soundcheck: {why}"));
        self.run.as_mut().unwrap().rec = None;
        self.help("Das hat leider nicht geklappt", "Tippe auf Weiter, dann fangen wir noch einmal an.".into(), Step::Signal, now);
    }

    fn make_plan(&mut self, now: f64) {
        self.go(Step::Plan, now);
        let target = self.conf.target;
        let r = self.run.as_mut().unwrap();
        let up = r.gain.map_or(0.0, |g| g - r.base);
        let (t, a, marks) = (r.takes.clone().unwrap(), r.audio.clone(), r.marks.clone());
        let base = r.base;
        let (tx, rx) = channel();
        std::thread::spawn(move || {
            let t = Takes { noise: t.noise.shift(up), normal: t.normal.shift(up), loud: t.loud.shift(up), soft: t.soft.shift(up), sing: t.sing.map(|s| s.shift(up)) };
            let trim = r1(t.gain(&target).clamp(-24.0, 24.0));
            let g = |k: &str| up + base - marks[k].2;
            tx.send(Work::Plan(plan(&t, trim, &target, Some((&a["normal"], g("normal"), &a["loud"], g("loud")))))).ok();
        });
        r.work = Some(rx);
    }

    /// lauter gestellt: noch einmal laut sprechen lassen, sonst fertig
    fn check_loud(&mut self, now: f64) {
        let r = self.run.as_ref().unwrap();
        // nur wenn der Vorverstärker aufgedreht wurde, kann jetzt etwas übersteuern, was vorher nicht übersteuert hat
        if r.gain.is_some_and(|g| g > r.base + 3.0) { self.go(Step::Verify, now) } else { self.done(now) }
    }

    fn done(&mut self, now: f64) {
        let target = self.conf.target;
        let r = self.run.as_mut().unwrap();
        let t = r.takes.clone().unwrap();
        let up = r.gain.map_or(0.0, |g| g - r.base);
        let snr = t.normal.loud - t.noise.loud;
        let miss = t.gain(&target) - up;
        if r.gain.is_none() && miss.abs() > 10.0 {
            r.notes.push(format!("Vorverstärker am Pult um etwa {:+.0} dB verstellen, dann noch einmal", miss));
        } else if miss > 6.0 {
            r.notes.push(format!("Vorverstärker ist am Anschlag, {miss:.0} dB kommen digital dazu"));
        }
        if t.loud.flat + t.normal.flat > 0 {
            r.notes.push("Verzerrt schon vor dem Vorverstärker: Empfindlichkeit am Sender verringern".into());
        }
        if t.normal.drops + t.loud.drops + t.soft.drops > 0 {
            r.notes.push("Aussetzer in der Übertragung: Funkstrecke, Stecker und Akku prüfen".into());
        }
        if t.noise.hum > -6.0 && t.noise.loud > -65.0 {
            r.notes.push("Netzbrummen auf dem Eingang".into());
        }
        if snr < 18.0 {
            r.notes.push(format!("Wenig Abstand zum Rauschen ({snr:.0} dB): Mikrofon näher an den Mund, Umgebung leiser"));
            r.tip = "Ich höre viel Raum um dich herum. Setz das Mikro etwas näher an den Mund und mach es noch einmal.".into();
        }
        let id = r.person.id.clone();
        let old = self.conf.people.iter().find(|p| p.id == id).map(|p| p.result.clone()).unwrap_or(Value::Null);
        // nur einen Stand zurück; dessen Vorgänger wird nicht mehr gebraucht
        let mut prev = old;
        if let Some(o) = prev.as_object_mut() {
            o.remove("prev");
        }
        let wing = self.conf.in_desk && r.gain.is_some();
        let res = json!({"at": chrono::Local::now().timestamp_millis(), "active": true, "where": if wing { "desk" } else { "stage" },
            "strip": r.strip.json(), "was": r.was, "gain": [r.was["gain"], r.gain.map(r1)], "notes": r.notes,
            "peak": r1(t.stage_peak() + up), "level": r1(t.normal.loud + up), "snr": r1(snr), "f0": t.normal.f0.round(), "prev": prev});
        let (mic, ch, name) = (r.person.mic, (r.person.ch - 1) as usize, r.person.name.clone());
        let lim = r.loud + 6.0;
        let notes = r.notes.clone();
        r.audio = Default::default();
        r.rec = None;
        let Some(i) = self.conf.people.iter().position(|p| p.id == id) else { return };
        self.conf.people[i].result = res;
        for (k, p) in self.conf.people.iter_mut().enumerate() {
            if k != i && p.mic == mic && p.result.is_object() {
                p.result["active"] = json!(false);
            }
        }
        self.send_strip(mic); // erst der Kanalzug, dann wieder auf
        self.release(false);
        self.guard = Some(Guard { mic, ch, until: now + GUARD, lim, since: None });
        self.log("info", format!("Soundcheck fertig: {name} (Mikroport {mic})"));
        for n in notes {
            self.log("warn", format!("{name}: {n}"));
        }
        self.out.push(Do::Save);
        self.go(Step::Done, now);
    }

    /// Backup: Einrichtung und Ergebnisse vom Hauptrechner
    pub fn mirror(&mut self, json: &str) {
        let Ok(v) = serde_json::from_str::<Value>(json) else { return };
        self.conf = Conf::from_json(&v);
        self.wing.connect(if self.conf.wing { &self.conf.host } else { "" });
        self.send_strips();
        self.out.push(Do::Save);
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::wing::fake;
    use std::time::Duration;

    /// Silben mit Obertönen, Pegel im Mittel um −20 dBFS
    fn voice(sec: f64) -> Vec<f32> {
        let mut r = 1u32;
        (0..(sec * 48000.0) as usize).map(|i| {
            let t = i as f64 / 48000.0;
            r = r.wrapping_mul(1664525).wrapping_add(1013904223);
            let hiss = (r >> 8) as f64 / (1 << 23) as f64 - 1.0;
            let env = (t * 3.5 * std::f64::consts::PI).sin().abs().powf(0.7) * (0.75 + 0.25 * (t * 0.9).sin());
            let v: f64 = (1..40).map(|k| (t * 150.0 * k as f64 * std::f64::consts::TAU).sin() / (k as f64).powf(1.3)).sum();
            ((v + hiss * 0.1) * env * 0.12) as f32
        }).collect()
    }

    /// Darsteller, Mikrofon, Pult und scsynth in einem: spricht, was der Schritt verlangt
    struct Sim {
        sc: Soundcheck,
        web: Web,
        now: f64,
        voice: Vec<f32>,
        hist: Vec<f32>,
        rec: Option<(f64, String)>,
        cmds: Vec<(String, Val)>,
        logs: Vec<(String, String)>,
        saves: usize,
        gain: Option<(fake::Mem, f64)>,
        /// Pegel je Schritt (dB über `voice`), Eingang, auf dem gesprochen wird
        lv: [f64; 3],
        on: usize,
        noise: f32,
        k: usize,
        muted: bool,
        dir: PathBuf,
    }

    impl Sim {
        fn new(name: &str, conf: Value) -> Sim {
            let dir = std::env::temp_dir().join(format!("stagesync-check-{}-{name}", std::process::id()));
            std::fs::remove_dir_all(&dir).ok();
            std::fs::create_dir_all(dir.join("state")).unwrap();
            let mut c = conf;
            c["open"] = json!(true);
            c["key"] = json!("schluessel");
            std::fs::write(dir.join("soundcheck.json"), c.to_string()).unwrap();
            Sim { sc: Soundcheck::new(&dir), web: Web::default(), now: 0.0, voice: voice(20.0), hist: vec![], rec: None, cmds: vec![], logs: vec![],
                  saves: 0, gain: None, lv: [0.0, 8.0, -8.0], on: 0, noise: 0.0004, k: 0, muted: false, dir }
        }
        fn step(&self) -> Step {
            self.sc.run.as_ref().map_or(Step::Done, |r| r.step)
        }
        fn act(&mut self, what: &str, id: &str) {
            self.tick();
            assert!(self.web.act("schluessel", "handy", what, id));
        }
        /// 5 ms weiter
        fn tick(&mut self) {
            self.now += 0.005;
            let talk = match self.step() {
                Step::Signal | Step::Normal => Some(self.lv[0]),
                Step::Loud | Step::Verify => Some(self.lv[1]),
                Step::Soft => Some(self.lv[2]),
                Step::Sing => Some(self.lv[1] + 2.0),
                _ => None,
            };
            let pre = self.gain.as_ref().map_or(0.0, |(m, g0)| num(&m.lock().unwrap()["/io/in/LCL/5/g"]).unwrap() - g0);
            for _ in 0..240 {
                let i = self.hist.len();
                let n = ((i as u32).wrapping_mul(2654435761) >> 8) as f32 / (1 << 23) as f32 - 1.0;
                let v = talk.map_or(0.0, |d| self.voice[i % self.voice.len()] * 10f32.powf(d as f32 / 20.0));
                self.hist.push(((v + n * self.noise) * 10f32.powf(pre as f32 / 20.0)).clamp(-1.0, 1.0));
            }
            self.k += 1;
            if self.k % 10 == 0 {
                let x = &self.hist[self.hist.len() - 2400..];
                let peak = x.iter().fold(0f32, |a, b| a.max(b.abs())) as f64;
                let rms = (x.iter().map(|v| (*v as f64).powi(2)).sum::<f64>() / 2400.0).sqrt();
                let mut all = vec![0.0001; 24];
                (all[self.on * 2], all[self.on * 2 + 1]) = (peak, rms);
                self.sc.levels(&all, self.now);
            }
            self.web.view("schluessel", "handy");
            let m = self.muted;
            for d in self.sc.tick(self.now, false, false, &self.web, &|_| Some(m)) {
                match d {
                    Do::Cmd(a, v) => {
                        if a.ends_with("/mute") {
                            self.muted = v[0] == Val::I(1);
                        }
                        self.cmds.push((a, v[0].clone()));
                    }
                    Do::Log(l, t) => self.logs.push((l.into(), t)),
                    Do::Save => self.saves += 1,
                    Do::Osc(after, m) => match osc::decode(&m).unwrap() {
                        (a, v) if a == "/b_write" => {
                            let Val::S(f) = &v[1] else { panic!() };
                            self.rec = Some((self.now + 0.2 + crate::LEAD, f.clone()));
                        }
                        (a, v) if a == "/n_free" && v[0] != Val::I(N_METER as i64) => {
                            // Datei so ablegen, wie scsynth sie schreibt
                            let (t0, f) = self.rec.take().unwrap();
                            let mut b = vec![0u8; 36];
                            b.extend(b"data\0\0\0\0");
                            for x in &self.hist[(t0 * 48000.0) as usize..] {
                                b.extend(&((*x as f64 * 8388607.0) as i32).to_le_bytes()[..3]);
                            }
                            assert_eq!(after, 0.0);
                            std::fs::write(f, b).unwrap();
                        }
                        _ => {}
                    },
                }
            }
            // Rechnung und Pult laufen in echter Zeit
            if matches!(self.step(), Step::Desk | Step::Desk2 | Step::Read | Step::Plan | Step::Gain | Step::Put | Step::Cool) || !self.sc.loose.is_empty() {
                std::thread::sleep(Duration::from_millis(5));
            }
        }
        fn until(&mut self, s: Step) {
            let t0 = self.now;
            while self.step() != s {
                self.tick();
                assert!(self.now - t0 < 90.0, "hängt in {:?}, soll nach {s:?}: {:?}", self.step(), self.logs);
            }
        }
        fn wait(&mut self, sec: f64) {
            let t0 = self.now;
            while self.now - t0 < sec {
                self.tick();
            }
        }
        fn all(&mut self) {
            self.act("start", "a");
            self.until(Step::Ready);
            self.act("next", "");
            self.until(Step::Done);
        }
        fn result(&self) -> &Value {
            &self.sc.conf.people[0].result
        }
        fn last(&self, a: &str) -> Option<&Val> {
            self.cmds.iter().rev().find(|c| c.0 == a).map(|c| &c.1)
        }
        fn files(&self) -> usize {
            std::fs::read_dir(self.dir.join("state")).unwrap().count()
        }
    }

    impl Drop for Sim {
        fn drop(&mut self) {
            std::fs::remove_dir_all(&self.dir).ok();
        }
    }

    fn people() -> Value {
        json!([{"id": "a", "name": "Anna", "mic": 1, "ch": 1, "desk": 5}, {"id": "b", "name": "Ben", "mic": 2, "ch": 2}])
    }

    fn desk() -> Vec<(&'static str, Val)> {
        let s = |t: &str| Val::S(t.into());
        vec![("/ch/5/in/conn/grp", s("LCL")), ("/ch/5/in/conn/in", Val::I(5)), ("/ch/5/in/set/altsrc", Val::I(0)), ("/ch/5/in/conn/altgrp", s("OFF")),
             ("/ch/5/in/conn/altin", Val::I(1)), ("/io/in/LCL/5/g", Val::F(20.0)), ("/ch/5/in/set/trim", Val::F(3.0)), ("/ch/5/mute", Val::I(0))]
    }

    #[test]
    fn allein_durch_den_soundcheck() {
        let mut s = Sim::new("allein", json!({"people": people()}));
        s.act("start", "a");
        s.until(Step::Normal);
        assert_eq!(s.last("/mic/1/mute"), Some(&Val::I(1)), "auf der Bühne stumm");
        let v = s.web.view("schluessel", "handy").unwrap();
        assert_eq!((v["run"]["text"].as_str(), v["busy"].as_str()), (Some(TEXT), Some("Anna")));
        assert!(s.web.view("falsch", "handy").is_none());
        assert!(s.web.view("schluessel", "anderes").unwrap()["run"].is_null(), "andere sehen nur, dass jemand dran ist");
        s.until(Step::Ready);
        s.wait(3.0);
        assert_eq!(s.step(), Step::Ready, "vor dem Lauten wird gewartet");
        s.act("next", "");
        s.until(Step::Done);
        let r = s.result().clone();
        let strip = Strip::from_json(&r["strip"]);
        assert!(r["active"] == true && strip.on && r["where"] == "stage", "{r}");
        // was die Bühne hört: normale Sprache auf dem Zielpegel
        let out = Take::analyse(&strip.run(&s.voice[..48000 * 9]), None);
        assert!((out.loud - s.sc.conf.target.level).abs() < 1.5, "{} {r}", out.loud);
        assert_eq!(s.last("/mic/1/mute"), Some(&Val::I(0)), "danach wieder offen");
        assert!(matches!(s.last("/mic/1/strip"), Some(Val::S(t)) if t.contains("\"on\":true")));
        s.wait(2.0);
        assert_eq!(s.files(), 0, "Aufnahme ist weg");
        // A/B und zurück
        s.sc.command("ab", &[Val::S("a".into()), Val::I(0)]);
        s.tick();
        assert!(matches!(s.last("/mic/1/strip"), Some(Val::S(t)) if t.contains("\"on\":false")));
        s.sc.command("undo", &[Val::S("a".into())]);
        assert!(s.result().is_null());
    }

    #[test]
    fn pult_stellt_den_vorverstaerker() {
        let (at, mem) = fake::start(&desk(), 7);
        let mut s = Sim::new("pult", json!({"people": people(), "desk": {"kind": "wing", "host": at, "strip": "stage"}}));
        s.gain = Some((mem.clone(), 20.0));
        s.lv = [-24.0, -14.0, -32.0]; // viel zu leise
        s.act("start", "a");
        s.until(Step::Normal);
        assert_eq!(mem.lock().unwrap()["/ch/5/mute"], Val::I(1), "auch im Pult stumm");
        s.until(Step::Ready);
        s.act("next", "");
        s.until(Step::Verify);
        s.until(Step::Done);
        s.wait(0.5);
        let g = num(&mem.lock().unwrap()["/io/in/LCL/5/g"]).unwrap();
        assert!(g > 30.0 && (g / 2.5).fract() == 0.0, "aufgedreht: {g}");
        assert_eq!(mem.lock().unwrap()["/ch/5/mute"], Val::I(0));
        let r = s.result().clone();
        assert!((r["peak"].as_f64().unwrap() + 9.0).abs() < 3.0, "{r}");
        assert_eq!(r["gain"], json!([20.0, g]));
        s.sc.command("undo", &[Val::S("a".into())]);
        while !s.sc.loose.is_empty() {
            s.tick();
        }
        assert_eq!(mem.lock().unwrap()["/io/in/LCL/5/g"], Val::F(20.0), "alles zurück");
    }

    #[test]
    fn uebersteuert_und_kanalzug_im_pult() {
        let (at, mem) = fake::start(&desk(), 0);
        let mut s = Sim::new("kanalzug", json!({"people": people(), "desk": {"kind": "wing", "host": at, "strip": "desk"}}));
        s.gain = Some((mem.clone(), 20.0));
        s.lv = [6.0, 20.0, -4.0];
        s.act("start", "a");
        s.until(Step::Ready);
        s.act("next", "");
        s.until(Step::Cool);
        s.until(Step::Ready);
        assert!(num(&mem.lock().unwrap()["/io/in/LCL/5/g"]).unwrap() < 10.0);
        s.act("next", "");
        s.until(Step::Done);
        let m = mem.lock().unwrap();
        let strip = Strip::from_json(&s.result()["strip"]);
        assert_eq!((&m["/ch/5/dyn/on"], &m["/ch/5/eq/on"], &m["/ch/5/dyn/mdl"]), (&Val::I(1), &Val::I(1), &Val::S("COMP".into())));
        assert!((num(&m["/ch/5/flt/lcf"]).unwrap() - strip.lc).abs() < 0.1);
        assert_eq!(s.result()["where"], "desk");
        assert!(matches!(s.last("/mic/1/strip"), Some(Val::S(t)) if t.contains("\"on\":false")), "nicht zweimal");
        drop(m);
        s.sc.command("ab", &[Val::S("a".into()), Val::I(0)]);
        while !s.sc.loose.is_empty() {
            s.tick();
        }
        assert_eq!(mem.lock().unwrap()["/ch/5/dyn"], Val::S("on=0,node=/ch/5/dyn".into()), "Stand von vorher");
    }

    #[test]
    fn falsches_mikro_und_weggelegt() {
        let mut s = Sim::new("falsch", json!({"people": people()}));
        s.on = 1;
        s.act("start", "a");
        s.wait(5.0);
        assert!(s.sc.run.as_ref().unwrap().hint.contains("Ben"), "{}", s.sc.run.as_ref().unwrap().hint);
        s.on = 0;
        s.until(Step::Normal);
        // Handy weg: alles zurück
        s.web.seen.lock().unwrap().insert("handy".into(), Instant::now() - Duration::from_secs(60));
        let w = Web::default();
        std::mem::swap(&mut *w.seen.lock().unwrap(), &mut *s.web.seen.lock().unwrap());
        let out = s.sc.tick(s.now, false, false, &w, &|_| None);
        assert!(s.sc.run.is_none() && s.sc.conf.held.is_null());
        assert!(out.iter().any(|d| matches!(d, Do::Cmd(a, v) if a == "/mic/1/mute" && v[0] == Val::I(0))));
        // Show-Modus schließt
        s.sc.tick(s.now, true, false, &w, &|_| None);
        assert!(!s.sc.conf.open);
        s.sc.command("open", &[Val::I(1)]);
        assert!(!s.sc.conf.open);
    }

    #[test]
    fn nach_absturz_und_rueckkopplung() {
        let mut s = Sim::new("absturz", json!({"people": people(), "held": {"mic": 1, "mute": false}}));
        s.sc.engine_ready();
        s.tick();
        assert_eq!(s.last("/mic/1/mute"), Some(&Val::I(0)));
        s.all();
        // Pfeifen nach dem Öffnen
        for _ in 0..40 {
            s.now += 0.05;
            let mut l = vec![0.0; 24];
            (l[0], l[1]) = (1.0, 0.7);
            s.sc.levels(&l, s.now);
        }
        let out = s.sc.tick(s.now, false, false, &s.web, &|_| None);
        assert!(out.iter().any(|d| matches!(d, Do::Cmd(a, v) if a == "/mic/1/mute" && v[0] == Val::I(1))));
        assert!(out.iter().any(|d| matches!(d, Do::Log("err", t) if t.contains("pfeift"))));
    }

    #[test]
    fn einrichtung_wird_bereinigt() {
        let c = Conf::from_json(&json!({"people": [{"id": "x y<", "name": "A\u{7}", "mic": 700, "ch": 99}, {"id": "xy"}, {}], "target": {"level": 5}}));
        assert_eq!((c.people[0].id.as_str(), c.people[0].name.as_str(), c.people[0].mic, c.people[0].ch), ("xy", "A", 99, 12));
        assert!(c.people[1].id != "xy" && c.key.len() >= 8 && c.target.level == -16.0 && c.text == TEXT);
        assert_eq!(Conf::from_json(&c.json()).json(), c.json());
    }
}
