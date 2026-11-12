//! Klang-Ebene: Objekte im Raum, Distanzmodell, Lautsprecher-Layout, Hall, Klangbibliothek, Szenen.
//! Portiert aus `engine/engine.scd`, `engine/samples.scd` und den Pult-Befehlen aus `engine/live.scd`.
//!
//! Die Klangdefinitionen dazu baut `engine/defs/build.scd`. Diese Ebene verwaltet Knoten, Busse und Puffer selbst und
//! gibt nur scsynth-Befehle mit Zeitstempel aus. Der Wirt ruft `command` und `advance` mit der aktuellen Zeit auf und
//! schickt die Ereignisse mit einem festen Vorlauf an die Engine.
//!
//! Steuergraph und Timeline: `graph.rs`, getaktet 30-mal pro Sekunde aus `advance`.
//!
//! Noch nicht portiert: Effekte (VST3), Ton-Graph, Abläufe, Lok, Big Ben, Mitschnitt.

use crate::graph::{Graph, V};
use crate::osc::{self, Arg};
use crate::show::Val;
use crate::Event;
use serde_json::{json, Map, Value};
use std::collections::HashMap;

const C: f64 = 343.0;
const FAR: f64 = 30.0;
const REF_DIST: f64 = 10.0;
const MIC_OFFSET: f64 = 0.008;
const SYS_LATENCY: f64 = 0.006;
const MAX_OBJ_DELAY: f64 = 4.0;
const SUB_XOVER: f64 = 90.0;

const G_SRC: i32 = 10;
const G_FX: i32 = 11;
const G_SPAT: i32 = 12;
const G_REV: i32 = 13;
const N_REV: i32 = 20;
const N_ALIGN: i32 = 21;
const N_SUB: i32 = 22;
const N_MASTER: i32 = 23;
const N_MON: i32 = 24;

const SYNTH_SOURCES: [&str; 5] = ["src_waves", "src_gulls", "src_engine", "src_whistle", "src_bell"];
const TRIGGERABLE: [&str; 2] = ["src_bell", "src_whistle"];
const GRAPH_DT: f64 = 1.0 / 30.0;
const ROOM_KEYS: [(&str, f64, f64); 5] =
    [("t60", 0.1, 12.0), ("size", 0.2, 4.0), ("damp", 500.0, 16000.0), ("pre", 0.0, 0.2), ("amp", 0.0, 2.0)];

#[derive(Clone, Copy, Debug, PartialEq)]
pub struct P {
    pub x: f64,
    pub y: f64,
}

impl P {
    pub fn new(x: f64, y: f64) -> P {
        P { x, y }
    }
    pub(crate) fn sub(self, o: P) -> P {
        P::new(self.x - o.x, self.y - o.y)
    }
    pub(crate) fn add(self, o: P) -> P {
        P::new(self.x + o.x, self.y + o.y)
    }
    pub(crate) fn mul(self, k: f64) -> P {
        P::new(self.x * k, self.y * k)
    }
    pub(crate) fn rho(self) -> f64 {
        libm::hypot(self.x, self.y)
    }
}

fn dbamp(db: f64) -> f64 {
    libm::pow(10.0, db / 20.0)
}

#[derive(Clone, Debug)]
pub struct Speaker {
    pub name: String,
    pub pos: P,
    pub role: String,
}

/// Lautsprecher-Layout (config/layout.json) mit der Geometrie des Distanzmodells.
#[derive(Clone, Debug)]
pub struct Layout {
    pub speakers: Vec<Speaker>,
    pub listener: P,
    pub align_ref: P,
}

impl Layout {
    pub fn parse(json: &str) -> Result<Layout, String> {
        let j: Value = serde_json::from_str(json).map_err(|e| e.to_string())?;
        let num = |v: &Value| v.as_f64().unwrap_or(0.0);
        let mut l = Layout { speakers: Vec::new(), listener: P::new(0.0, 24.0), align_ref: P::new(0.0, -3.0) };
        if let Some(a) = j.get("listener").and_then(Value::as_array) {
            if a.len() >= 2 {
                l.listener = P::new(num(&a[0]), num(&a[1]));
            }
        }
        if let Some(st) = j
            .get("zones")
            .and_then(Value::as_array)
            .and_then(|z| z.iter().find(|z| z["kind"].as_str() == Some("stage")))
        {
            l.align_ref = P::new(num(&st["x"]) + num(&st["w"]) / 2.0, num(&st["y"]) + num(&st["h"]) / 2.0);
        }
        for d in j.get("speakers").and_then(Value::as_array).ok_or("Layout ohne Lautsprecher")? {
            l.speakers.push(Speaker {
                name: d["name"].as_str().unwrap_or("").to_string(),
                pos: P::new(num(&d["x"]), num(&d["y"])),
                role: d["role"].as_str().unwrap_or("").to_string(),
            });
        }
        if l.speakers.is_empty() {
            return Err("Layout ohne Lautsprecher".into());
        }
        Ok(l)
    }

    pub fn n(&self) -> usize {
        self.speakers.len()
    }

    /// Zeitausrichtung für den Hall: Laufzeit vom Bezugspunkt Bühne zum Lautsprecher
    pub fn align_delays(&self) -> Vec<f64> {
        let d: Vec<f64> = self.speakers.iter().map(|s| s.pos.sub(self.align_ref).rho() / C).collect();
        let min = d.iter().cloned().fold(f64::INFINITY, f64::min);
        d.iter().map(|x| (x - min).min(0.29)).collect()
    }

    /// DBAP (distanzbasiertes Amplituden-Panning) – passt zu unregelmäßigen Outdoor-Layouts
    pub fn dbap(&self, pos: P, roles: &[&str]) -> Vec<f64> {
        let (blur, rolloff) = (3.0f64, 1.5);
        let g: Vec<f64> = self
            .speakers
            .iter()
            .map(|s| {
                if roles.contains(&s.role.as_str()) {
                    let dx = s.pos.x - pos.x;
                    let dy = s.pos.y - pos.y;
                    let d = libm::sqrt(dx * dx + dy * dy + blur * blur);
                    let w = if s.name == "C" { 0.5 } else { 1.0 }; // Center für Atmos zurückhaltend
                    w / libm::pow(d, rolloff)
                } else {
                    0.0
                }
            })
            .collect();
        let norm = libm::sqrt(g.iter().map(|x| x * x).sum());
        if norm > 0.0 {
            g.iter().map(|x| x / norm).collect()
        } else {
            g
        }
    }

    /// ferne Objekte: Richtung behalten, Panning-Position auf Kreis um die Hörposition
    pub fn pan_pos(&self, pos: P) -> P {
        let v = pos.sub(self.listener);
        let r = v.rho();
        if r > FAR {
            self.listener.add(v.mul(FAR / r))
        } else {
            pos
        }
    }

    /// Breite: 4 Teilquellen um die Objektposition
    pub fn width_pts(&self, pos: P, w: f64) -> [P; 4] {
        let v = pos.sub(self.listener);
        let r = v.rho().max(0.001);
        let rad = v.mul(1.0 / r);
        let left = P::new(rad.y, -rad.x);
        [
            pos.add(left.mul(w)),
            pos.sub(left.mul(w)),
            pos.add(left.mul(w * 0.35)).add(rad.mul(w * 0.9)),
            pos.sub(left.mul(w * 0.35)).sub(rad.mul(w * 0.9)),
        ]
    }

    /// Laufzeiten je Lautsprecher von der (ggf. auf den Fernkreis projizierten) Quelle aus
    pub fn src_delays(&self, pos: P) -> Vec<f64> {
        let p = self.pan_pos(pos);
        let d: Vec<f64> = self.speakers.iter().map(|s| s.pos.sub(p).rho() / C).collect();
        let min = d.iter().cloned().fold(f64::INFINITY, f64::min);
        d.iter().map(|x| (x - min).min(0.28)).collect()
    }

    /// Distanzmodell: (Pegel 1/r, Luft-Tiefpass, Laufzeit)
    pub fn dist_model(&self, pos: P) -> (f64, f64, f64) {
        let r = pos.sub(self.listener).rho().max(1.0);
        ((REF_DIST / r).min(2.0), (20000.0 / (1.0 + r / 150.0)).clamp(300.0, 20000.0), (r / C).min(MAX_OBJ_DELAY))
    }

    /// Mikroports: Zonenpegel je Lautsprecherreihe, seitlich gewichtet; Laufzeiten vom Darsteller aus
    pub fn mic_matrix(&self, pos: P) -> (Vec<f64>, Vec<f64>) {
        let n = self.n();
        let mut gains = vec![0.0; n];
        for (role, lvl) in [("main", 1.0), ("ff", 0.3), ("delay", 0.6)] {
            let idx: Vec<usize> = (0..n).filter(|i| self.speakers[*i].role == role).collect();
            let w: Vec<f64> =
                idx.iter().map(|i| 1.0 / libm::pow((self.speakers[*i].pos.x - pos.x).abs() + 4.0, 1.2)).collect();
            let norm = libm::sqrt(w.iter().map(|x| x * x).sum());
            for (k, i) in idx.iter().enumerate() {
                gains[*i] = w[k] / norm * lvl;
            }
        }
        let delays =
            self.speakers.iter().map(|s| (s.pos.sub(pos).rho() / C + MIC_OFFSET - SYS_LATENCY).max(0.0)).collect();
        (gains, delays)
    }

    /// Kopfhörer-Vorschau: je Lautsprecher (Laufzeit, Pegel, links, rechts, Verzögerung links, rechts, Tiefpass)
    pub fn monitor(&self, pos: P) -> [Vec<f64>; 7] {
        let mut out: [Vec<f64>; 7] = Default::default();
        for s in &self.speakers {
            let v = s.pos.sub(pos);
            let r = v.rho().max(1.0);
            let az = libm::atan2(v.x, -v.y); // 0 = Richtung Bühne, + = rechts
            let p = libm::sin(az);
            let c = libm::cos(az);
            let vals = [
                r / C,
                (8.0 / r).min(1.5),
                libm::sqrt((1.0 - p) / 2.0),
                libm::sqrt((1.0 + p) / 2.0),
                p.max(0.0) * 0.0006,
                (-p).max(0.0) * 0.0006,
                if c < 0.0 { 20000.0 - (-c * 14000.0) } else { 20000.0 },
            ];
            for (k, v) in vals.iter().enumerate() {
                out[k].push(*v);
            }
        }
        let min = out[0].iter().cloned().fold(f64::INFINITY, f64::min);
        for d in out[0].iter_mut() {
            *d -= min;
        }
        out
    }
}

/// Wo die Engine ihre Busse hat. Show: Lautsprecher ab 0, Vorschau auf 22. Browser: Lautsprecher privat, Vorschau auf 0.
#[derive(Clone, Copy, Debug)]
pub struct Config {
    pub spk_bus: i32,
    pub mon_bus: i32,
    /// erster freier Bus hinter Aus- und Eingängen (und hinter den Lautsprechern, falls die privat liegen)
    pub first_private: i32,
}

/// Auftrag an den Wirt: Kanal einer Klangdatei in einen Puffer laden.
#[derive(Clone, Debug, PartialEq)]
pub struct Load {
    pub buf: i32,
    pub file: String,
    pub channel: i32,
}

struct LibEntry {
    mode: String,
    stereo: bool,
    amp: f64,
    files: Vec<String>,
    bufs: Vec<(i32, i32)>,
}

#[derive(Clone, Copy, PartialEq)]
enum Kind {
    Atmos,
    Mic,
}

struct Mover {
    from: P,
    to: P,
    steps: u32,
    i: u32,
    next: f64,
}

struct Obj {
    id: String,
    kind: Kind,
    pos: P,
    bus: i32,
    doppler: f64,
    src_def: String,
    gain_db: f64,
    mute: bool,
    density: f64,
    width: f64,
    rev: f64,
    lpf: f64,
    hpf: f64,
    pitch: f64,
    lfe: f64,
    smode: String,
    stereo: bool,
    mic_ch: Option<f64>,
    src: i32,
    spat: i32,
    spat_def: String,
    lib: Option<String>,
    last_buf: Option<usize>,
    mover: Option<Mover>,
    /// nächster Einsatz im Modus „scatter“
    task: Option<f64>,
}

enum Job {
    Send(Vec<u8>),
    FreeBus(i32),
}

#[derive(Clone, Copy, PartialEq)]
struct Room {
    v: [f64; 5],
}

pub struct Stage {
    pub layout: Layout,
    cfg: Config,
    rng: u64,
    next_node: i32,
    next_buf: i32,
    next_bus: i32,
    free_bus: Vec<i32>,
    rev_bus: i32,
    sub_bus: i32,
    atmos_bus: i32,
    objects: Vec<Obj>,
    lib: HashMap<String, LibEntry>,
    loads: Vec<Load>,
    scenes: HashMap<String, String>,
    rooms: Vec<(String, Room)>,
    room_name: String,
    room_cur: Room,
    spk_trim: Vec<f64>,
    spk_mute: Vec<bool>,
    spk_test: Vec<f64>,
    pub master_db: f64,
    mon_db: f64,
    mon_pos: P,
    current_scene: Option<String>,
    jobs: Vec<(f64, u64, Job)>,
    job_serial: u64,
    out: Vec<Event>,
    logs: Vec<(String, String)>,
    started: bool,
    pub graph: Graph,
    graph_next: Option<f64>,
}

fn room(t60: f64, size: f64, damp: f64, pre: f64, amp: f64) -> Room {
    Room { v: [t60, size, damp, pre, amp] }
}

impl Stage {
    pub fn new(layout: Layout, cfg: Config, seed: u64) -> Stage {
        let n = layout.n();
        Stage {
            rng: seed.wrapping_mul(0x9E3779B97F4A7C15) | 1,
            next_node: 1000,
            next_buf: 0,
            rev_bus: cfg.first_private,
            sub_bus: cfg.first_private + 1,
            atmos_bus: cfg.first_private + 2,
            next_bus: cfg.first_private + 2 + n as i32,
            free_bus: Vec::new(),
            objects: Vec::new(),
            lib: HashMap::new(),
            loads: Vec::new(),
            scenes: HashMap::new(),
            rooms: vec![
                ("open".into(), room(0.5, 1.6, 2500.0, 0.04, 0.25)),     // Hafen/Park
                ("salon".into(), room(0.9, 0.45, 5000.0, 0.008, 0.5)),   // Dampfer-Salon, Holz
                ("club".into(), room(1.4, 0.8, 4500.0, 0.015, 0.5)),     // Reform Club
                ("bahnhof".into(), room(3.5, 2.0, 4000.0, 0.03, 0.6)),   // Bahnhofshalle, Glas/Eisen
            ],
            room_name: "open".into(),
            room_cur: room(0.5, 1.6, 2500.0, 0.04, 0.25),
            spk_trim: vec![0.0; n],
            spk_mute: vec![false; n],
            spk_test: vec![0.0; n],
            master_db: 0.0,
            mon_db: -6.0,
            mon_pos: P::new(0.0, 15.0),
            current_scene: None,
            jobs: Vec::new(),
            job_serial: 0,
            out: Vec::new(),
            logs: Vec::new(),
            started: false,
            graph: Graph::new(seed),
            graph_next: None,
            layout,
            cfg,
        }
    }

    // ------------------------------------------------------------ Wirt
    /// Klangbibliothek: Inhalt von samples/lib/index.json
    pub fn set_library(&mut self, index_json: &str) -> Result<(), String> {
        let v: Value = serde_json::from_str(index_json).map_err(|e| e.to_string())?;
        if let Some(m) = v.get("sounds").and_then(Value::as_object) {
            for (k, e) in m {
                if self.lib.contains_key(k) {
                    continue;
                }
                let files: Vec<String> = e
                    .get("files")
                    .and_then(Value::as_array)
                    .map(|a| a.iter().filter_map(Value::as_str).map(String::from).collect())
                    .unwrap_or_default();
                if files.is_empty() {
                    continue;
                }
                let gain = match e.get("gain_db") {
                    Some(Value::String(s)) => s.parse().unwrap_or(0.0),
                    Some(v) => v.as_f64().unwrap_or(0.0),
                    None => 0.0,
                };
                self.lib.insert(k.clone(), LibEntry {
                    mode: e.get("mode").and_then(Value::as_str).unwrap_or("loop").to_string(),
                    stereo: e.get("channels").and_then(Value::as_i64).unwrap_or(1) > 1,
                    amp: dbamp(gain),
                    files,
                    bufs: Vec::new(),
                });
            }
        }
        Ok(())
    }

    /// Szene hinterlegen (Inhalt einer Szenen-Datei), damit `/scene/load <name>` sie findet.
    pub fn set_scene(&mut self, name: &str, json: &str) {
        self.scenes.insert(name.to_string(), json.to_string());
    }

    /// Raum-Presets ergänzen (config/rooms.json)
    pub fn set_rooms(&mut self, json: &str) -> Result<(), String> {
        let v: Value = serde_json::from_str(json).map_err(|e| e.to_string())?;
        for (k, d) in v.as_object().ok_or("rooms.json: kein Objekt")? {
            let mut r = room(1.5, 1.0, 6000.0, 0.02, 0.5);
            for (i, (key, _, _)) in ROOM_KEYS.iter().enumerate() {
                if let Some(x) = d.get(*key).and_then(Value::as_f64) {
                    r.v[i] = x;
                }
            }
            match self.rooms.iter_mut().find(|(n, _)| n == k) {
                Some(e) => e.1 = r,
                None => self.rooms.push((k.clone(), r)),
            }
        }
        Ok(())
    }

    /// Puffer für Klänge vorab anfordern (vor einer Show alle Klänge der Cue-Liste).
    pub fn preload(&mut self, src: &str) {
        if let Some(sid) = src.strip_prefix("lib:") {
            self.ensure_bufs(sid);
        }
    }

    /// Ladeaufträge seit dem letzten Aufruf
    pub fn take_loads(&mut self) -> Vec<Load> {
        std::mem::take(&mut self.loads)
    }

    pub fn take_logs(&mut self) -> Vec<(String, String)> {
        std::mem::take(&mut self.logs)
    }

    /// Engine-Struktur aufbauen: Gruppen, Hall, Zeitausrichtung, Sub, Ausgangsstufe, Vorschau.
    pub fn start(&mut self, now: f64) {
        if self.started {
            return;
        }
        self.started = true;
        let g = |id: i32, action: i32, target: i32| {
            osc::msg("/g_new", &[Arg::I(id), Arg::I(action), Arg::I(target)])
        };
        self.emit(now, g(G_SRC, 0, 0));
        self.emit(now, g(G_FX, 3, G_SRC));
        self.emit(now, g(G_SPAT, 3, G_FX));
        self.emit(now, g(G_REV, 3, G_SPAT));
        let (rev, atmos, sub, spk, mon) =
            (self.rev_bus as f64, self.atmos_bus as f64, self.sub_bus as f64, self.cfg.spk_bus as f64, self.cfg.mon_bus as f64);
        self.s_new(now, "fdn", N_REV, 0, G_REV, &[("in", rev), ("out", atmos)]);
        self.s_new(now, "align", N_ALIGN, 1, G_REV, &[("in", atmos), ("spk", spk)]);
        self.s_new(now, "sub", N_SUB, 1, G_REV, &[("in", sub), ("spk", spk), ("freq", SUB_XOVER)]);
        self.s_new(now, "master", N_MASTER, 1, G_REV, &[("spk", spk), ("gain", dbamp(self.master_db))]);
        self.s_new(now, "monitor", N_MON, 1, G_REV, &[("spk", spk), ("out", mon), ("gain", dbamp(self.mon_db))]);
        let d = self.layout.align_delays();
        self.setn(now, N_ALIGN, "d", &d);
        self.room_apply(now);
        self.spk_apply(now);
        self.set_monitor(self.mon_pos, now);
        self.graph_next = Some(now + GRAPH_DT);
    }

    /// Alles ausgeben, was bis `now` fällig ist (Bewegungen, gestreute Einzeltöne, verzögerte Befehle).
    pub fn advance(&mut self, now: f64) -> Vec<Event> {
        loop {
            // 0 = Auftrag, 1 = Bewegung, 2 = Einzelton, 3 = Takt des Steuergraphen
            let mut best: Option<(f64, u8, usize)> = None;
            let pick = |t: f64, kind: u8, i: usize, best: &mut Option<(f64, u8, usize)>| {
                if t <= now && best.map(|b| t < b.0).unwrap_or(true) {
                    *best = Some((t, kind, i));
                }
            };
            let mut first_job: Option<(f64, u64, usize)> = None;
            for (i, (t, ser, _)) in self.jobs.iter().enumerate() {
                if first_job.map(|b| (*t, *ser) < (b.0, b.1)).unwrap_or(true) {
                    first_job = Some((*t, *ser, i));
                }
            }
            if let Some((t, _, i)) = first_job {
                pick(t, 0, i, &mut best);
            }
            if let Some(t) = self.graph_next {
                pick(t, 3, 0, &mut best);
            }
            for (i, o) in self.objects.iter().enumerate() {
                if let Some(m) = &o.mover {
                    pick(m.next, 1, i, &mut best);
                }
                if let Some(t) = o.task {
                    pick(t, 2, i, &mut best);
                }
            }
            let Some((t, kind, i)) = best else { break };
            match kind {
                0 => match self.jobs.remove(i).2 {
                    Job::Send(m) => self.emit(t, m),
                    Job::FreeBus(b) => self.free_bus.push(b),
                },
                1 => {
                    let o = &mut self.objects[i];
                    let m = o.mover.as_mut().unwrap();
                    m.i += 1;
                    let k = m.i as f64 / m.steps as f64;
                    o.pos = m.from.add(m.to.sub(m.from).mul(k));
                    if m.i >= m.steps {
                        o.mover = None;
                    } else {
                        m.next = t + 1.0 / 30.0;
                    }
                    self.update_obj(i, t);
                }
                3 => {
                    self.graph_next = Some(t + GRAPH_DT);
                    self.graph_tick(t);
                }
                _ => {
                    let d = self.objects[i].density;
                    if d > 0.005 {
                        self.shot(i, 1.0, true, t);
                    }
                    let per_sec = 0.02 * libm::pow(3.0 / 0.02, d.clamp(0.0, 1.0));
                    let u = self.rrand(0.001, 1.0);
                    self.objects[i].task = Some(t + (1.0 / per_sec) * (-libm::log(u)).clamp(0.15, 3.0));
                }
            }
        }
        let mut ev = std::mem::take(&mut self.out);
        ev.sort_by(|a, b| a.t.total_cmp(&b.t));
        ev
    }

    // ------------------------------------------------------------ Ausgabe
    fn emit(&mut self, t: f64, msg: Vec<u8>) {
        self.out.push(Event { t, msg });
    }

    fn later(&mut self, t: f64, job: Job) {
        self.job_serial += 1;
        self.jobs.push((t, self.job_serial, job));
    }

    fn s_new(&mut self, t: f64, def: &str, node: i32, action: i32, target: i32, ctl: &[(&str, f64)]) {
        let mut a = vec![Arg::S(def), Arg::I(node), Arg::I(action), Arg::I(target)];
        for (k, v) in ctl {
            a.push(Arg::S(k));
            a.push(Arg::F(*v as f32));
        }
        let m = osc::msg("/s_new", &a);
        self.emit(t, m);
    }

    fn set_msg(node: i32, ctl: &[(&str, f64)]) -> Vec<u8> {
        let mut a = vec![Arg::I(node)];
        for (k, v) in ctl {
            a.push(Arg::S(k));
            a.push(Arg::F(*v as f32));
        }
        osc::msg("/n_set", &a)
    }

    fn set(&mut self, t: f64, node: i32, ctl: &[(&str, f64)]) {
        let m = Self::set_msg(node, ctl);
        self.emit(t, m);
    }

    fn setn(&mut self, t: f64, node: i32, name: &str, vals: &[f64]) {
        let mut a = vec![Arg::I(node), Arg::S(name), Arg::I(vals.len() as i32)];
        a.extend(vals.iter().map(|v| Arg::F(*v as f32)));
        let m = osc::msg("/n_setn", &a);
        self.emit(t, m);
    }

    fn warn(&mut self, text: String) {
        self.logs.push(("warn".into(), text));
    }

    fn node(&mut self) -> i32 {
        self.next_node += 1;
        self.next_node - 1
    }

    fn rand(&mut self) -> f64 {
        let mut x = self.rng;
        x ^= x >> 12;
        x ^= x << 25;
        x ^= x >> 27;
        self.rng = x;
        (x.wrapping_mul(0x2545F4914F6CDD1D) >> 11) as f64 / 9007199254740992.0
    }

    fn rrand(&mut self, lo: f64, hi: f64) -> f64 {
        lo + (hi - lo) * self.rand()
    }

    // ------------------------------------------------------------ Bibliothek
    fn ensure_bufs(&mut self, sid: &str) -> bool {
        let Some(e) = self.lib.get_mut(sid) else { return false };
        if e.bufs.is_empty() {
            for f in e.files.clone() {
                let l = self.next_buf;
                self.next_buf += 1;
                self.loads.push(Load { buf: l, file: f.clone(), channel: 0 });
                let r = if e.stereo {
                    self.next_buf += 1;
                    self.loads.push(Load { buf: l + 1, file: f, channel: 1 });
                    l + 1
                } else {
                    l
                };
                e.bufs.push((l, r));
            }
        }
        true
    }

    /// Einzelereignis in den Objekt-Bus; spread = zufällige Lage innerhalb der Breite, vary = Zufall im Pegel
    fn shot(&mut self, i: usize, spread: f64, vary: bool, t: f64) {
        let Some(sid) = self.objects[i].lib.clone() else { return };
        let n = self.lib[&sid].bufs.len();
        let mut b = (self.rand() * n as f64) as usize;
        if n > 1 {
            while Some(b) == self.objects[i].last_buf {
                b = (self.rand() * n as f64) as usize;
            }
        }
        self.objects[i].last_buf = Some(b);
        let (l, r) = self.lib[&sid].bufs[b];
        let amp0 = self.lib[&sid].amp;
        let rate = self.objects[i].pitch * 0.95 * libm::exp(libm::log(1.05 / 0.95) * self.rand());
        let amp = amp0 * if vary { dbamp(self.rrand(-7.0, 0.0)) } else { 1.0 };
        let pan = self.rrand(-1.0, 1.0) * spread;
        let (bus, grp) = (self.objects[i].bus as f64, self.objects[i].src);
        let node = self.node();
        self.s_new(t, "smp_shot", node, 0, grp,
                   &[("out", bus), ("bufL", l as f64), ("bufR", r as f64), ("rate", rate), ("amp", amp), ("pan", pan)]);
    }

    // ------------------------------------------------------------ Raum
    fn room_apply(&mut self, t: f64) {
        let ctl: Vec<(&str, f64)> = ROOM_KEYS.iter().enumerate().map(|(i, k)| (k.0, self.room_cur.v[i])).collect();
        self.set(t, N_REV, &ctl);
    }

    fn set_room(&mut self, name: &str, t: f64) {
        match self.rooms.iter().find(|(n, _)| n == name) {
            Some((_, r)) => {
                self.room_cur = *r;
                self.room_name = name.to_string();
                self.room_apply(t);
            }
            None => self.warn(format!("unbekannter Raum {name}")),
        }
    }

    fn room_set(&mut self, key: &str, val: f64, t: f64) {
        if let Some(i) = ROOM_KEYS.iter().position(|k| k.0 == key) {
            let v = val.clamp(ROOM_KEYS[i].1, ROOM_KEYS[i].2);
            if (self.room_cur.v[i] - v).abs() > 1e-5 {
                self.room_cur.v[i] = v;
                self.set(t, N_REV, &[(ROOM_KEYS[i].0, v)]);
            }
        }
    }

    // ------------------------------------------------------------ Lautsprecher, Vorschau
    fn spk_apply(&mut self, t: f64) {
        let trim: Vec<f64> =
            (0..self.layout.n()).map(|i| if self.spk_mute[i] { 0.0 } else { dbamp(self.spk_trim[i]) }).collect();
        self.setn(t, N_MASTER, "trim", &trim);
        let test = self.spk_test.clone();
        self.setn(t, N_MASTER, "test", &test);
    }

    fn set_monitor(&mut self, pos: P, t: f64) {
        self.mon_pos = pos;
        let m = self.layout.monitor(pos);
        for (k, name) in ["d", "a", "gl", "gr", "dl", "dr", "lp"].iter().enumerate() {
            self.setn(t, N_MON, name, &m[k]);
        }
    }

    /// Neues Layout übernehmen. Geht ohne Unterbrechung nur bei gleicher Zahl, gleichen Namen und Rollen.
    pub fn set_layout(&mut self, layout: Layout, now: f64) -> Result<(), String> {
        let same = layout.n() == self.layout.n()
            && layout.speakers.iter().zip(&self.layout.speakers).all(|(a, b)| a.name == b.name && a.role == b.role);
        if !same {
            return Err("Layout hat andere Lautsprecher: Klangdefinitionen neu bauen und Engine neu starten".into());
        }
        self.layout = layout;
        let d = self.layout.align_delays();
        self.setn(now, N_ALIGN, "d", &d);
        for i in 0..self.objects.len() {
            self.update_obj(i, now);
        }
        self.set_monitor(self.mon_pos, now);
        Ok(())
    }

    // ------------------------------------------------------------ Objekte
    fn idx(&self, id: &str) -> Option<usize> {
        self.objects.iter().position(|o| o.id == id)
    }

    fn spat_def_for(o: &Obj) -> String {
        if o.kind == Kind::Mic {
            return "spatMic".into();
        }
        format!("spat{}{}", if o.stereo { "S" } else { "M" }, if o.width > 0.0 { "W" } else { "P" })
    }

    /// (Neu-)Anlegen des Spatializers; ein vorhandener wird ausgeblendet (Wechsel Punkt <-> breit)
    fn make_spat(&mut self, i: usize, fade: f64, t: f64) {
        let old = self.objects[i].spat;
        if old >= 0 {
            self.set(t, old, &[("fade", fade), ("gate", 0.0)]);
        }
        let def = Self::spat_def_for(&self.objects[i]);
        let node = self.node();
        let o = &mut self.objects[i];
        o.spat_def = def.clone();
        o.spat = node;
        let gain = if o.mute { 0.0 } else { dbamp(o.gain_db) };
        let ctl = [("in", o.bus as f64), ("spk", self.cfg.spk_bus as f64), ("revBus", self.rev_bus as f64),
                   ("subBus", self.sub_bus as f64), ("gain", gain), ("fade", fade)];
        self.s_new(t, &def, node, 0, G_SPAT, &ctl);
    }

    fn update_obj(&mut self, i: usize, t: f64) {
        if self.objects[i].kind == Kind::Mic {
            let (g, d) = self.layout.mic_matrix(self.objects[i].pos);
            let node = self.objects[i].spat;
            self.setn(t, node, "gains", &g);
            self.setn(t, node, "delays", &d);
            return;
        }
        if self.objects[i].spat_def != Self::spat_def_for(&self.objects[i]) {
            self.make_spat(i, 0.25, t); // Punkt <-> breit: Variante überblenden
        }
        let o = &self.objects[i];
        let n = self.layout.n();
        let (amp, lpf, delay) = self.layout.dist_model(o.pos);
        let wide = o.width > 0.0;
        let dec = (o.width / 6.0).clamp(0.0, 1.0);
        // Teilquellen: breit 4 (kohärent → 1/4, dekorreliert → 1/2), Punkt 1 (mono) bzw. 2 (stereo, je 1/2)
        let pts: Vec<P> = if wide {
            self.layout.width_pts(o.pos, o.width).to_vec()
        } else {
            vec![o.pos; if o.stereo { 2 } else { 1 }]
        };
        let div = if wide { 4.0 - 2.0 * dec } else { pts.len() as f64 };
        let mut gains = vec![0.0; 4 * n];
        for (k, p) in pts.iter().enumerate() {
            let g = self.layout.dbap(self.layout.pan_pos(*p), &["main", "delay", "surr"]);
            for (j, x) in g.iter().enumerate() {
                gains[k * n + j] = x / div;
            }
        }
        let ctl = [
            ("amp", amp),
            ("lpf", lpf.min(o.lpf)),
            ("hpf", o.hpf),
            ("dist", (delay * o.doppler).min(MAX_OBJ_DELAY)),
            ("decor", dec),
            ("lfe", o.lfe),
            // Hall-Anteil fällt langsamer als der Direktschall → fern = halliger
            ("revAmp", (0.25 * o.rev / libm::pow(amp.max(0.006), 0.3)).min(3.0)),
        ];
        let sdel = self.layout.src_delays(o.pos);
        let node = o.spat;
        self.set(t, node, &ctl);
        self.setn(t, node, "sdel", &sdel);
        self.setn(t, node, "gains", &gains);
    }

    /// Objekt anlegen. `src`: 'lib:<id>', 'in:3' / 'in:3+4', eine prozedurale Quelle oder 'src_mic'.
    #[allow(clippy::too_many_arguments)]
    fn add_obj(&mut self, id: &str, src: &str, pos: P, gain_db: f64, density: f64, width: f64, ch: Option<f64>,
               fade: f64, kind: Kind, t: f64) -> Option<usize> {
        let lib = src.strip_prefix("lib:").map(String::from);
        let inp = src.strip_prefix("in:").map(|s| {
            let mut p = s.split('+');
            let first = p.next().and_then(|x| x.parse::<i64>().ok()).unwrap_or(1).max(1) - 1;
            (first as f64, if p.next().is_some() { 1.0 } else { 0.0 })
        });
        let known = match &lib {
            Some(sid) => self.ensure_bufs(sid),
            None => inp.is_some() || SYNTH_SOURCES.contains(&src) || src == "src_mic",
        };
        if !known {
            self.warn(format!("unbekannte Quelle {src} (Objekt {id})"));
            return None;
        }
        self.remove_obj(id, 0.1, t);
        let bus = self.free_bus.pop().unwrap_or_else(|| {
            self.next_bus += 2;
            self.next_bus - 2
        });
        let mut o = Obj {
            id: id.to_string(), kind, pos, bus, doppler: 1.0, src_def: src.to_string(), gain_db, mute: false, density,
            width, rev: 1.0, lpf: 20000.0, hpf: 20.0, pitch: 1.0, lfe: 1.0, smode: "synth".into(), stereo: false,
            mic_ch: ch, src: -1, spat: -1, spat_def: String::new(), lib: None, last_buf: None, mover: None, task: None,
        };
        let node = self.node();
        o.src = node;
        if let Some(sid) = lib {
            let (mode, stereo, amp, n) = {
                let e = &self.lib[&sid];
                (e.mode.clone(), e.stereo, e.amp, e.bufs.len())
            };
            let pick = (self.rand() * n as f64) as usize;
            let b = self.lib[&sid].bufs[pick];
            self.emit(t, osc::msg("/g_new", &[Arg::I(node), Arg::I(0), Arg::I(G_SRC)]));
            o.stereo = if mode == "loop" { stereo } else { true };
            let base = [("out", bus as f64), ("bufL", b.0 as f64), ("bufR", b.1 as f64), ("amp", amp)];
            match mode.as_str() {
                "loop" => {
                    let s = self.node();
                    self.s_new(t, "smp_loop", s, 0, node, &base);
                }
                "textur" => {
                    let s = self.node();
                    let mut c = base.to_vec();
                    c.push(("density", density));
                    self.s_new(t, "smp_grain", s, 0, node, &c);
                }
                "scatter" => o.task = Some(t + self.rrand(0.1, 1.5)),
                _ => {}
            }
            o.smode = mode;
            o.lib = Some(sid);
        } else if let Some((c, st)) = inp {
            o.smode = "input".into();
            o.stereo = st > 0.0;
            self.s_new(t, "src_in", node, 0, G_SRC, &[("out", bus as f64), ("ch", c), ("st", st)]);
        } else if src == "src_mic" {
            self.s_new(t, "src_mic", node, 0, G_SRC, &[("out", bus as f64), ("ch", ch.unwrap_or(0.0))]);
        } else {
            self.s_new(t, src, node, 0, G_SRC, &[("out", bus as f64), ("density", density)]);
        }
        self.objects.push(o);
        let i = self.objects.len() - 1;
        self.make_spat(i, fade, t);
        self.update_obj(i, t);
        Some(i)
    }

    fn remove_obj(&mut self, id: &str, fade: f64, t: f64) {
        let Some(i) = self.idx(id) else { return };
        let o = self.objects.remove(i);
        self.set(t, o.spat, &[("fade", fade), ("gate", 0.0)]);
        let done = t + fade + 0.3;
        self.later(done, Job::Send(osc::msg("/n_free", &[Arg::I(o.src)])));
        self.later(done, Job::FreeBus(o.bus));
    }

    fn obj_cmd(&mut self, id: &str, cmd: &str, a: &[f64], t: f64) {
        let Some(i) = self.idx(id) else { return self.warn(format!("unbekanntes Objekt {id}")) };
        let a0 = a.first().copied().unwrap_or(0.0);
        let a1 = a.get(1).copied();
        match cmd {
            "pos" => {
                let o = &mut self.objects[i];
                o.mover = None;
                o.pos = P::new(a0, a1.unwrap_or(0.0));
                self.update_obj(i, t);
            }
            "posad" => {
                // Azimut (0° = Bühne, + = rechts), Distanz ab Hörposition
                let (az, d) = (a0.to_radians(), a1.unwrap_or(0.0));
                let l = self.layout.listener;
                let o = &mut self.objects[i];
                o.mover = None;
                o.pos = l.add(P::new(d * libm::sin(az), -d * libm::cos(az)));
                self.update_obj(i, t);
            }
            "move" => {
                let sec = a.get(2).copied().unwrap_or(0.0);
                let o = &mut self.objects[i];
                o.mover = Some(Mover { from: o.pos, to: P::new(a0, a1.unwrap_or(0.0)),
                                       steps: ((sec * 30.0) as i64).max(1) as u32, i: 0, next: t });
            }
            "gain" => {
                self.objects[i].gain_db = a0;
                if !self.objects[i].mute {
                    let node = self.objects[i].spat;
                    self.set(t, node, &[("gfade", a1.unwrap_or(0.3)), ("gain", dbamp(a0))]);
                }
            }
            "mute" => {
                let o = &mut self.objects[i];
                o.mute = a0 > 0.0;
                let (node, g) = (o.spat, if o.mute { 0.0 } else { dbamp(o.gain_db) });
                self.set(t, node, &[("gfade", 0.1), ("gain", g)]);
            }
            "density" => {
                self.objects[i].density = a0;
                let node = self.objects[i].src;
                self.set(t, node, &[("density", a0)]);
            }
            "trigger" => {
                if self.objects[i].lib.is_some() {
                    self.shot(i, 0.0, true, t);
                } else {
                    let node = self.objects[i].src;
                    self.set(t, node, &[("t_trig", 1.0)]);
                }
            }
            "pitch" => {
                let p = a0.clamp(0.25, 4.0);
                self.objects[i].pitch = p;
                let node = self.objects[i].src;
                self.set(t, node, &[("rate", p)]);
            }
            "remove" => self.remove_obj(id, a.first().copied().unwrap_or(2.0), t),
            "doppler" | "width" | "rev" | "lpf" | "hpf" | "lfe" => {
                let o = &mut self.objects[i];
                match cmd {
                    "doppler" => o.doppler = a0.clamp(0.0, 1.5), // 0 = ohne Laufzeit, 1 = physikalisch, > 1 übertrieben
                    "width" => o.width = a0.clamp(0.0, 200.0),   // Radius in m
                    "rev" => o.rev = a0.clamp(0.0, 4.0),         // Hall-Anteil (1 = normal)
                    "lpf" => o.lpf = a0.clamp(100.0, 20000.0),
                    "hpf" => o.hpf = a0.clamp(20.0, 8000.0),
                    _ => o.lfe = a0.clamp(0.0, 2.0),             // Sub-Anteil
                }
                self.update_obj(i, t);
            }
            other => self.warn(format!("unbekannter Befehl {other}")),
        }
    }

    fn new_id(&self, src: &str) -> String {
        let mut base =
            src.replace("src_", "").replace("lib:", "").replace("in:", "eingang").replace('+', "_").replace("ki_", "");
        if base.chars().last().map(|c| c.is_ascii_digit()).unwrap_or(false) {
            base.push('_');
        }
        let mut n = 1;
        while self.idx(&format!("{base}{n}")).is_some() {
            n += 1;
        }
        format!("{base}{n}")
    }

    // ------------------------------------------------------------ Steuergraph
    fn graph_tick(&mut self, t: f64) {
        if self.graph.is_empty() && !self.graph.playing {
            return;
        }
        let objs = &self.objects;
        let pos = |id: &str| objs.iter().find(|o| o.id == id).map(|o| o.pos);
        let vals = self.graph.tick(GRAPH_DT, &pos);
        for (to, input, v) in vals {
            self.graph_apply(&to, &input, v, t);
        }
    }

    /// Wert eines Steuer-Anschlusses auf ein Ziel anwenden; gesendet wird nur, was sich ändert.
    fn graph_apply(&mut self, to: &str, input: &str, v: V, t: f64) {
        if let Some(id) = to.strip_prefix("obj:") {
            let Some(i) = self.idx(id) else { return };
            match (input, v) {
                ("pos", V::P(p)) => {
                    if p.sub(self.objects[i].pos).rho() > 0.005 {
                        let o = &mut self.objects[i];
                        o.mover = None;
                        o.pos = p;
                        self.update_obj(i, t);
                    }
                }
                ("trigger", V::B(true)) => self.obj_cmd(id, "trigger", &[], t),
                (k, _) if k.starts_with("fx.") => {} // Effekte sind noch nicht portiert
                (k, V::N(x)) => {
                    let o = &self.objects[i];
                    let cur = match k {
                        "gain" => o.gain_db,
                        "density" => o.density,
                        "width" => o.width,
                        "rev" => o.rev,
                        "lpf" => o.lpf,
                        "hpf" => o.hpf,
                        "pitch" => o.pitch,
                        "lfe" => o.lfe,
                        _ => return,
                    };
                    if (cur - x).abs() > 1e-4 {
                        let id = id.to_string();
                        self.obj_cmd(&id, k, &[x, 0.1], t);
                    }
                }
                _ => {}
            }
        } else if to == "room" {
            if let V::N(x) = v {
                self.room_set(input, x, t);
            }
        } else if to == "master" && input == "gain" {
            if let V::N(x) = v {
                if (self.master_db - x).abs() > 0.01 {
                    self.master_db = x.clamp(-90.0, 6.0);
                    self.set(t, N_MASTER, &[("gain", dbamp(self.master_db))]);
                }
            }
        }
    }

    // ------------------------------------------------------------ Szenen
    /// Zustand als Daten (Szenen-Datei, automatische Sicherung)
    pub fn scene_data(&self, with_mics: bool) -> Value {
        let mut objs: Vec<Value> = self
            .objects
            .iter()
            .filter(|o| with_mics || o.kind != Kind::Mic)
            .map(|o| {
                let mut d = json!({
                    "id": o.id, "src": o.src_def, "kind": if o.kind == Kind::Mic { "mic" } else { "atmos" },
                    "x": o.pos.x, "y": o.pos.y, "gain": o.gain_db, "density": o.density, "width": o.width, "rev": o.rev,
                    "lpf": o.lpf, "hpf": o.hpf, "pitch": o.pitch, "lfe": o.lfe, "mute": o.mute, "doppler": o.doppler
                });
                if let Some(c) = o.mic_ch {
                    d["ch"] = json!(c);
                }
                d
            })
            .collect();
        objs.sort_by(|a, b| a["id"].as_str().cmp(&b["id"].as_str()));
        let mut rp = Map::new();
        for (i, k) in ROOM_KEYS.iter().enumerate() {
            rp.insert(k.0.into(), json!(self.room_cur.v[i]));
        }
        json!({"room": self.room_name, "roomParams": rp, "graph": self.graph.doc(), "objects": objs})
    }

    pub fn apply_scene(&mut self, json: &str, fade: f64, t: f64) -> Result<(), String> {
        let j: Value = serde_json::from_str(json).map_err(|e| e.to_string())?;
        let num = |d: &Value, k: &str, def: f64| match d.get(k) {
            Some(Value::String(s)) => s.parse().unwrap_or(def),
            Some(v) => v.as_f64().unwrap_or(def),
            None => def,
        };
        if let Some(r) = j.get("room").and_then(Value::as_str) {
            self.set_room(r, t);
        }
        if let Some(rp) = j.get("roomParams").and_then(Value::as_object) {
            for (k, v) in rp {
                if let Some(x) = v.as_f64() {
                    self.room_set(k, x, t);
                }
            }
        }
        self.graph.set(j.get("graph").cloned(), "");
        for d in j.get("objects").and_then(Value::as_array).cloned().unwrap_or_default() {
            let id = d["id"].as_str().unwrap_or("").to_string();
            let src = d["src"].as_str().unwrap_or("").to_string();
            let mic = d["kind"].as_str() == Some("mic");
            let pos = P::new(num(&d, "x", 0.0), num(&d, "y", 0.0));
            let made = if mic {
                self.add_obj(&id, &src, pos, num(&d, "gain", 0.0), 0.5, 0.0, Some(num(&d, "ch", 0.0)), 0.5, Kind::Mic, t)
            } else {
                self.add_obj(&id, &src, pos, num(&d, "gain", 0.0), num(&d, "density", 0.5), 0.0, None, fade,
                             Kind::Atmos, t)
            };
            let Some(i) = made else { continue };
            let o = &mut self.objects[i];
            o.width = num(&d, "width", 0.0);
            o.rev = num(&d, "rev", 1.0);
            o.lpf = num(&d, "lpf", 20000.0);
            o.hpf = num(&d, "hpf", 20.0);
            o.pitch = num(&d, "pitch", 1.0);
            o.lfe = num(&d, "lfe", 1.0);
            o.doppler = num(&d, "doppler", 1.0);
            o.mute = d.get("mute").map(|m| m.as_bool().unwrap_or(m.as_str() == Some("true"))).unwrap_or(false);
            let (src_node, spat, pitch, mute) = (o.src, o.spat, o.pitch, o.mute);
            if !mic {
                self.set(t, src_node, &[("rate", pitch)]);
            }
            if mute {
                self.set(t, spat, &[("gain", 0.0)]);
            }
            self.update_obj(i, t);
        }
        Ok(())
    }

    pub fn load_scene(&mut self, name: &str, fade: f64, t: f64) {
        let Some(json) = self.scenes.get(name).cloned() else { return self.warn(format!("unbekannte Szene {name}")) };
        let ids: Vec<String> = self.objects.iter().filter(|o| o.kind != Kind::Mic).map(|o| o.id.clone()).collect();
        for id in ids {
            self.remove_obj(&id, fade, t);
        }
        if let Err(e) = self.apply_scene(&json, fade, t) {
            return self.warn(format!("Szene {name} nicht lesbar: {e}"));
        }
        self.current_scene = Some(name.to_string());
    }

    // ------------------------------------------------------------ Befehle (Adressen des alten Pults)
    pub fn command(&mut self, addr: &str, args: &[Val], now: f64) {
        let p: Vec<&str> = addr.split('/').filter(|x| !x.is_empty()).collect();
        let text = |i: usize| match args.get(i) {
            Some(Val::S(s)) => s.clone(),
            Some(Val::I(i)) => i.to_string(),
            Some(Val::F(x)) => x.to_string(),
            None => String::new(),
        };
        let num = |i: usize| match args.get(i) {
            Some(Val::I(i)) => Some(*i as f64),
            Some(Val::F(x)) => Some(*x),
            Some(Val::S(s)) => s.parse().ok(),
            None => None,
        };
        let nums: Vec<f64> = (0..args.len()).filter_map(num).collect();
        match p.as_slice() {
            ["scene", "load"] => self.load_scene(&text(0), num(1).unwrap_or(3.0), now),
            ["room", "preset"] => self.set_room(&text(0), now),
            ["room", "set"] => {
                if let Some(v) = num(1) {
                    self.room_set(&text(0), v, now)
                }
            }
            ["obj", id, cmd] => self.obj_cmd(id, cmd, &nums, now),
            ["graph", "set"] => {
                // /graph/set <JSON> [Kennung des Absenders]
                match serde_json::from_str::<Value>(&text(0)) {
                    Ok(doc) => self.graph.set(Some(doc), &text(1)),
                    Err(e) => self.warn(format!("Graph nicht lesbar: {e}")),
                }
            }
            ["tl", "play"] => self.graph.playing = num(0).unwrap_or(1.0) > 0.0,
            ["tl", "seek"] => self.graph.seek(num(0).unwrap_or(0.0)),
            ["tl", "len"] => self.graph.set_len(num(0).unwrap_or(60.0)),
            ["spk", name, cmd] => {
                let Some(i) = self.layout.speakers.iter().position(|s| s.name == *name) else {
                    return self.warn(format!("unbekannter Lautsprecher {name}"));
                };
                let v = num(0).unwrap_or(0.0);
                match *cmd {
                    "trim" => self.spk_trim[i] = v.clamp(-40.0, 12.0),
                    "mute" => self.spk_mute[i] = v > 0.0,
                    "test" => self.spk_test[i] = v.clamp(0.0, 1.0),
                    _ => return,
                }
                self.spk_apply(now);
            }
            ["mic", n, "on"] => {
                // /mic/<n>/on <Eingang>
                let ch = num(0).unwrap_or(0.0).max(0.0);
                self.add_obj(&format!("mic{n}"), "src_mic", P::new(0.0, -3.0), 0.0, 0.5, 0.0, Some(ch), 0.5,
                             Kind::Mic, now);
            }
            ["mic", n, cmd] => self.obj_cmd(&format!("mic{n}"), cmd, &nums, now),
            ["add"] => {
                // /add <src> x y gainDb
                let src = text(0);
                let id = self.new_id(&src);
                self.add_obj(&id, &src, P::new(num(1).unwrap_or(0.0), num(2).unwrap_or(0.0)), num(3).unwrap_or(0.0),
                             0.5, 0.0, None, 1.0, Kind::Atmos, now);
            }
            ["master", "gain"] => {
                self.master_db = num(0).unwrap_or(0.0);
                self.set(now, N_MASTER, &[("gain", dbamp(self.master_db))]);
            }
            ["monitor", "pos"] => self.set_monitor(P::new(num(0).unwrap_or(0.0), num(1).unwrap_or(0.0)), now),
            ["monitor", "gain"] => {
                self.mon_db = num(0).unwrap_or(0.0);
                self.set(now, N_MON, &[("gain", dbamp(self.mon_db))]);
            }
            ["cue", "add"] => {
                // /cue/add <id> <src> x y gainDb fadeIn breite – Audio-Cue des Showrunners
                let (id, src) = (text(0), text(1));
                let made = self.add_obj(&id, &src, P::new(num(2).unwrap_or(0.0), num(3).unwrap_or(0.0)),
                                        num(4).unwrap_or(0.0), 0.5, num(6).unwrap_or(0.0), None, num(5).unwrap_or(0.05),
                                        Kind::Atmos, now);
                let Some(i) = made else { return };
                if self.objects[i].smode == "oneshot" {
                    // Einzelton: einmal ganz durchspielen, ohne Zufall in Pegel und Tonhöhe
                    let sid = self.objects[i].lib.clone().unwrap();
                    let (b, amp) = (self.lib[&sid].bufs[0], self.lib[&sid].amp);
                    let (bus, grp) = (self.objects[i].bus as f64, self.objects[i].src);
                    let node = self.node();
                    self.s_new(now, "smp_shot", node, 0, grp,
                               &[("out", bus), ("bufL", b.0 as f64), ("bufR", b.1 as f64), ("rate", 1.0), ("amp", amp),
                                 ("pan", 0.0)]);
                }
                if self.objects[i].lib.is_none() && TRIGGERABLE.contains(&src.as_str()) {
                    let m = Self::set_msg(self.objects[i].src, &[("t_trig", 1.0)]);
                    self.later(now + 0.15, Job::Send(m));
                }
            }
            ["panic"] => {
                // /panic <fadeSec> [mikrosBehalten 0/1]
                let fade = num(0).unwrap_or(2.0);
                let keep = num(1).unwrap_or(0.0) > 0.0;
                let ids: Vec<String> =
                    self.objects.iter().filter(|o| !keep || o.kind != Kind::Mic).map(|o| o.id.clone()).collect();
                for id in ids {
                    self.remove_obj(&id, fade, now);
                }
                self.current_scene = None;
                self.graph.set(None, "");
                self.spk_test = vec![0.0; self.layout.n()];
                self.spk_apply(now);
            }
            _ => self.warn(format!("Befehl {addr} kennt die Klang-Ebene (noch) nicht")),
        }
    }

    // ------------------------------------------------------------ Stand für die Bedienplätze
    pub fn state_json(&self) -> String {
        let round = |x: f64| (x * 100.0).round() / 100.0;
        let objs: Vec<Value> = {
            let mut v: Vec<&Obj> = self.objects.iter().collect();
            v.sort_by(|a, b| a.id.cmp(&b.id));
            v.iter()
                .map(|o| {
                    let trig = TRIGGERABLE.contains(&o.src_def.as_str()) || o.smode == "oneshot" || o.smode == "scatter";
                    json!({"id": o.id, "src": o.src_def, "kind": if o.kind == Kind::Mic { "mic" } else { "atmos" },
                           "x": round(o.pos.x), "y": round(o.pos.y), "gain": o.gain_db, "density": o.density,
                           "mute": o.mute, "trigger": trig, "width": o.width, "rev": o.rev, "lpf": o.lpf, "hpf": o.hpf,
                           "pitch": o.pitch, "lfe": o.lfe, "mode": o.smode, "doppler": o.doppler})
                })
                .collect()
        };
        let spk: Vec<Value> = (0..self.layout.n())
            .map(|i| json!({"name": self.layout.speakers[i].name, "trim": self.spk_trim[i], "mute": self.spk_mute[i],
                            "test": self.spk_test[i]}))
            .collect();
        json!({"scene": self.current_scene, "room": self.room_name, "master": self.master_db, "monitor": self.mon_db,
               "monPos": [self.mon_pos.x, self.mon_pos.y], "tl": self.graph.tl_json(), "objects": objs, "speakers": spk})
        .to_string()
    }
}
