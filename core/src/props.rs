//! Lok und Big Ben: Zustand und Ablauf, portiert aus `engine/loco.scd` und `engine/bigben.scd`.
//! Reine Logik ohne Engine-Befehle – die Klang-Ebene (`stage.rs`) setzt sie in Knoten, Busse und Schläge um.

use serde_json::{json, Value};
use std::collections::VecDeque;

// ================================================================ Lok
pub const VMAX: f64 = 25.0; // m/s (≈ 90 km/h)
pub const TRACK_LEN: f64 = 700.0; // Strecke von x = -700 bis +700

/// Zustand einer Dampflok (`/obj/<id>/loco <param> <wert>`)
#[derive(Clone, Debug, PartialEq)]
pub struct Loco {
    pub speed: f64,
    pub target: f64,
    pub reg: f64,
    pub cutoff: f64,
    pub brake: f64,
    pub cocks: f64,
    pub safety: f64,
    pub injector: f64,
    pub physics: f64,
    pub track: f64,
    pub dir: f64,
    pub track_y: Option<f64>,
    pub sample_mix: f64,
    pub whistle: f64,
    /// zuletzt an die Klangquelle geschickte Werte
    pub sent: Option<[f64; 8]>,
}

impl Loco {
    pub fn new(y: f64) -> Loco {
        Loco { speed: 0.0, target: 0.0, reg: 0.0, cutoff: 0.6, brake: 0.0, cocks: 0.0, safety: 0.0, injector: 0.0,
               physics: 1.0, track: 0.0, dir: 1.0, track_y: Some(y), sample_mix: 1.0, whistle: 0.0, sent: None }
    }

    /// Parameter setzen wie `~objCmd … "loco"`; `y` = aktuelle Höhe des Objekts
    pub fn set(&mut self, key: &str, v: f64, y: f64) -> bool {
        match key {
            "speed" => self.speed = v,
            "target" => {
                self.target = v;
                if self.physics > 0.0 {
                    self.physics = 0.0;
                }
            }
            "reg" => self.reg = v,
            "cutoff" => self.cutoff = v,
            "brake" => self.brake = v,
            "cocks" => self.cocks = v,
            "safety" => self.safety = v,
            "injector" => self.injector = v,
            "physics" => {
                self.physics = v;
                if v > 0.0 {
                    self.target = self.speed;
                }
            }
            "track" => {
                self.track = v;
                if v > 0.0 {
                    self.track_y = Some(y);
                }
            }
            "dir" => self.dir = v,
            "trackY" => self.track_y = Some(v),
            "sampleMix" => self.sample_mix = v,
            "whistle" => self.whistle = v,
            _ => return false,
        }
        true
    }

    /// Ein Physik-Schritt. Gibt die neue x-Position zurück, wenn die Lok auf der Strecke fährt.
    pub fn step(&mut self, dt: f64, x: f64) -> Option<f64> {
        let mut v = self.speed;
        if self.physics > 0.0 {
            // Zugkraft fällt mit Tempo, Widerstand + Bremse
            let a = 0.8 * self.reg * (0.35 + 0.65 * self.cutoff) * (1.0 - v / VMAX).max(0.0)
                - 0.015 - 0.0004 * v * v - 1.2 * self.brake;
            v = (v + a * dt).max(0.0);
        } else {
            v += (self.target - v).clamp(-1.5 * dt, 1.5 * dt); // manuell: sanft auf Sollwert
        }
        self.speed = v;
        if self.track > 0.0 {
            let mut nx = x + v * self.dir * dt;
            if nx.abs() > TRACK_LEN {
                nx = -TRACK_LEN * self.dir; // Strecke von vorn
            }
            Some(nx)
        } else {
            None
        }
    }

    /// Werte für die Klangquelle, falls sie sich seit dem letzten Senden geändert haben
    pub fn controls(&mut self) -> Option<[(&'static str, f64); 8]> {
        let v = [self.speed, self.reg, self.cutoff, self.brake, self.cocks, self.safety, self.injector, self.sample_mix];
        if self.sent == Some(v) {
            return None;
        }
        self.sent = Some(v);
        Some([("speed", v[0]), ("reg", v[1]), ("cutoff", v[2]), ("brake", v[3]), ("cocks", v[4]), ("safety", v[5]),
              ("injector", v[6]), ("sampleMix", v[7])])
    }

    pub fn to_json(&self) -> Value {
        json!({"speed": self.speed, "target": self.target, "reg": self.reg, "cutoff": self.cutoff, "brake": self.brake,
               "cocks": self.cocks, "safety": self.safety, "injector": self.injector, "physics": self.physics,
               "track": self.track, "dir": self.dir, "trackY": self.track_y, "sampleMix": self.sample_mix,
               "whistle": self.whistle})
    }

    /// Gespeicherte Werte übernehmen (Szenen-Datei)
    pub fn restore(&mut self, d: &Value, y: f64) {
        if let Some(m) = d.as_object() {
            for (k, v) in m {
                let x = match v {
                    Value::Number(n) => n.as_f64(),
                    Value::String(s) => s.parse().ok(),
                    _ => None,
                };
                if let Some(x) = x {
                    // direkt setzen, ohne die Nebenwirkungen von `set`
                    match k.as_str() {
                        "target" => self.target = x,
                        "physics" => self.physics = x,
                        "track" => self.track = x,
                        _ => {
                            self.set(k, x, y);
                        }
                    }
                }
            }
        }
    }
}

// ================================================================ Big Ben
/// Westminster-Folgen (Glocken 0..3 = G#4 F#4 E4 B3, 4 = Große Glocke E3)
const CHANGES: [[usize; 4]; 5] = [[0, 1, 2, 3], [2, 0, 1, 3], [2, 1, 0, 2], [0, 2, 1, 3], [3, 1, 0, 2]];
/// Folgen je Viertel (1..4)
const QUARTERS: [&[usize]; 5] = [&[], &[0], &[1, 2], &[3, 4, 0], &[1, 2, 3, 4]];
/// gemessene Abstände (s) nach jedem Schlag je Folge; letzter Wert = Pause bis zur nächsten Folge
const IOI: [[f64; 4]; 5] = [[0.70, 0.68, 0.72, 1.40], [0.66, 0.88, 0.69, 1.50], [0.66, 0.61, 0.77, 1.19],
                            [0.75, 0.67, 0.66, 1.43], [0.74, 0.59, 0.70, 1.40]];
const STRIKE_VEL: [f64; 4] = [0.9, 0.85, 0.9, 1.0];
const HOUR_GAP: f64 = 8.8;
const HOUR_BEAT: f64 = 4.2;
const RING_OUT: f64 = 6.0;

/// Anlässe: (Kennung, Name, braucht Stunde, braucht Minute)
pub const ANLAESSE: [(&str, &str, u8, u8); 14] = [
    ("jetzt", "Jetzt (aktuelle Uhrzeit)", 0, 0),
    ("viertel", "Viertel nach", 0, 0),
    ("halb", "Halb", 0, 0),
    ("dreiviertel", "Dreiviertel", 0, 0),
    ("voll", "Volle Stunde (mit Schlägen)", 1, 0),
    ("schlaege", "Nur Stundenschläge", 1, 0),
    ("abreise", "Foggs Abreise · 2. Okt. 1872, 20:45", 0, 0),
    ("ankunft", "Rückkehr Reform Club · 21. Dez. 1872, 20:45", 0, 0),
    ("mittag", "Mittag (12 Uhr)", 0, 0),
    ("mitternacht", "Mitternacht / Neujahr", 0, 0),
    ("uhr", "Uhr läuft (Showzeit ab Stunde:Minute)", 1, 1),
    ("trauer", "Totengeläut (gedämpft, Große Glocke)", 1, 0),
    ("einzel", "Einzelschlag Große Glocke", 0, 0),
    ("probe", "Glockenprobe (alle 5 einzeln)", 0, 0),
];

#[derive(Clone, Copy, Debug, PartialEq)]
pub enum Act {
    /// Glocke, Stärke
    Strike(usize, f64),
    /// Dämpfung setzen (Totengeläut)
    Muffle(f64),
    /// nichts tun, nur warten
    Wait,
    /// Läutwerk fertig
    Done,
}

/// Ein Schritt des Läutwerks: Handlung, danach warten (in Sekunden bei Tempo 1, wenn `scaled`)
#[derive(Clone, Copy, Debug)]
struct Step {
    act: Act,
    wait: f64,
    scaled: bool,
    /// statt zu warten: bis zu dieser Zeit des Wirts (Uhr)
    at: Option<f64>,
}

fn step(act: Act, wait: f64, scaled: bool) -> Step {
    Step { act, wait, scaled, at: None }
}

#[derive(Clone, Copy, Debug, PartialEq)]
pub enum Mode {
    Sampler,
    Hybrid,
    Synth,
}

impl Mode {
    pub fn parse(s: &str) -> Mode {
        match s {
            "hybrid" => Mode::Hybrid,
            "synth" => Mode::Synth,
            _ => Mode::Sampler,
        }
    }
    pub fn name(self) -> &'static str {
        match self {
            Mode::Sampler => "sampler",
            Mode::Hybrid => "hybrid",
            Mode::Synth => "synth",
        }
    }
}

#[derive(Clone, Debug)]
pub struct Orbit {
    pub on: bool,
    pub r: f64,
    pub v: f64,
    pub a: f64,
}

#[derive(Clone, Debug)]
pub struct BigBen {
    pub anlass: String,
    pub h: i64,
    pub m: i64,
    pub muffle: f64,
    /// Dämpfung vor dem Totengeläut
    muffle_before: f64,
    pub tempo: f64,
    pub running: bool,
    pub mode: Mode,
    /// getrennte Glocken: Kennungen der fünf Glocken-Objekte
    pub parts: Option<Vec<String>>,
    pub orbit: Orbit,
    /// Steuerbus zum Abdämpfen der Einzelschläge
    pub dbus: i32,
    steps: VecDeque<Step>,
    pub next: Option<f64>,
    /// Uhr: (Startzeit des Wirts, Uhrzeit in s beim Start), nächste Viertelstunde in Uhrzeit-Sekunden
    clock: Option<(f64, f64, f64)>,
    /// Totengeläut ohne Ende
    endless_toll: bool,
}

fn h12(h: i64) -> i64 {
    let x = h.rem_euclid(12);
    if x == 0 { 12 } else { x }
}

impl BigBen {
    pub fn new(dbus: i32, mode: Mode) -> BigBen {
        BigBen { anlass: "jetzt".into(), h: 12, m: 0, muffle: 0.0, muffle_before: 0.0, tempo: 1.0, running: false, mode,
                 parts: None, orbit: Orbit { on: false, r: 8.0, v: 20.0, a: 0.0 }, dbus, steps: VecDeque::new(),
                 next: None, clock: None, endless_toll: false }
    }

    fn chime(&mut self, q: usize, h: i64) {
        for &c in QUARTERS[q] {
            for (k, &bell) in CHANGES[c].iter().enumerate() {
                self.steps.push_back(step(Act::Strike(bell, STRIKE_VEL[k]), IOI[c][k], true));
            }
        }
        if h > 0 {
            self.hours(h, HOUR_GAP);
        }
    }

    fn hours(&mut self, h: i64, pre: f64) {
        if pre > 0.0 {
            self.steps.push_back(step(Act::Wait, pre, true));
        }
        for _ in 0..h {
            self.steps.push_back(step(Act::Strike(4, 1.0), HOUR_BEAT, true));
        }
    }

    /// Anlass läuten. `wall` = Uhrzeit des Wirts in Sekunden seit Mitternacht (für „jetzt“), sonst gilt h:m.
    pub fn play(&mut self, anlass: &str, h: i64, m: i64, now: f64, wall: Option<f64>) {
        self.steps.clear();
        self.clock = None;
        self.endless_toll = false;
        self.anlass = anlass.to_string();
        self.h = h;
        self.m = m;
        self.running = true;
        match anlass {
            "jetzt" => {
                let secs = wall.unwrap_or((h * 3600 + m * 60) as f64);
                let (hour, minute) = ((secs / 3600.0) as i64, ((secs / 60.0) as i64) % 60);
                let q = (minute / 15) as usize;
                if q == 0 { self.chime(4, h12(hour)) } else { self.chime(q, 0) }
            }
            "viertel" => self.chime(1, 0),
            "halb" => self.chime(2, 0),
            "dreiviertel" | "abreise" | "ankunft" => self.chime(3, 0),
            "voll" => self.chime(4, h12(h)),
            "schlaege" => self.hours(h12(h), 0.0),
            "mittag" | "mitternacht" => self.chime(4, 12),
            "einzel" => self.steps.push_back(step(Act::Strike(4, 1.0), 4.0, false)),
            "probe" => {
                for i in 0..5 {
                    self.steps.push_back(step(Act::Strike(i, 0.95), 3.0, false));
                }
            }
            "trauer" => {
                // Anzahl = Stunde (0 = bis Stopp), Abstand 15 s, gedämpft
                self.muffle_before = self.muffle;
                self.steps.push_back(step(Act::Muffle(1.0), 0.0, false));
                if h <= 0 {
                    self.endless_toll = true;
                } else {
                    for _ in 0..h {
                        self.steps.push_back(step(Act::Strike(4, 0.9), 15.0, true));
                    }
                    let mb = self.muffle_before;
                    self.steps.push_back(step(Act::Muffle(mb), 0.0, false));
                }
            }
            "uhr" => {
                // virtuelle Uhr ab h:m, läutet zu jeder Viertelstunde (auch sofort, wenn h:m auf einer liegt)
                let start = (h * 3600 + m * 60) as f64;
                let q = libm::ceil(start / 900.0) * 900.0;
                self.clock = Some((now, start, q));
                self.next = Some(now + (q - start));
                return;
            }
            _ => {
                self.running = false;
                return;
            }
        }
        if !self.endless_toll {
            self.steps.push_back(step(Act::Wait, RING_OUT, false));
            self.steps.push_back(step(Act::Done, 0.0, false));
        }
        self.next = Some(now);
    }

    /// Läutwerk anhalten (Glocken klingen aus)
    pub fn stop(&mut self) {
        self.steps.clear();
        self.next = None;
        self.clock = None;
        self.endless_toll = false;
        self.running = false;
    }

    /// Nächste fällige Handlung zum Zeitpunkt `t` (= `self.next`); plant die folgende.
    pub fn fire(&mut self, t: f64) -> Act {
        if self.steps.is_empty() {
            if self.endless_toll {
                self.steps.push_back(step(Act::Strike(4, 0.9), 15.0, true));
            } else if let Some((t0, start, q)) = self.clock {
                // Uhr: fällige Viertelstunde läuten, dann bis zur nächsten warten
                let mins = (q / 60.0) as i64;
                let qi = ((mins % 60) / 15) as usize;
                if qi == 0 { self.chime(4, h12(mins / 60)) } else { self.chime(qi, 0) }
                let nq = q + 900.0;
                self.clock = Some((t0, start, nq));
                self.steps.push_back(Step { act: Act::Wait, wait: 0.0, scaled: false, at: Some(t0 + (nq - start)) });
            } else {
                self.next = None;
                return Act::Done;
            }
        }
        let s = self.steps.pop_front().unwrap();
        let wait = if let Some(at) = s.at {
            (at - t).max(0.0)
        } else if s.scaled {
            s.wait / self.tempo
        } else {
            s.wait
        };
        self.next = Some(t + wait);
        if let Act::Done = s.act {
            self.running = false;
            self.next = None;
        }
        if let Act::Muffle(v) = s.act {
            self.muffle = v;
        }
        s.act
    }

    /// Uhrzeit der laufenden Uhr als „hh:mm:ss“
    pub fn clock_text(&self, now: f64) -> String {
        match self.clock {
            Some((t0, start, _)) if self.running => {
                let c = (start + (now - t0)) as i64;
                format!("{:02}:{:02}:{:02}", (c / 3600) % 24, (c / 60) % 60, c % 60)
            }
            _ => String::new(),
        }
    }

    pub fn to_json(&self) -> Value {
        json!({"parts": self.parts.clone().unwrap_or_default(), "muffle": self.muffle, "tempo": self.tempo,
               "mode": self.mode.name(),
               "orbit": {"on": self.orbit.on as i32, "r": self.orbit.r, "v": self.orbit.v, "a": self.orbit.a}})
    }
}
