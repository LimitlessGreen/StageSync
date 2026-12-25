//! Klang-Ebene: Objekte im Raum, Distanzmodell, Lautsprecher-Layout, Hall, Klangbibliothek, Szenen.
//! Portiert aus `engine/engine.scd`, `engine/samples.scd` und den Pult-Befehlen aus `engine/live.scd`.
//!
//! Die Klangdefinitionen dazu baut `engine/defs/build.scd`. Diese Ebene verwaltet Knoten, Busse und Puffer selbst und
//! gibt nur scsynth-Befehle mit Zeitstempel aus. Der Wirt ruft `command` und `advance` mit der aktuellen Zeit auf und
//! schickt die Ereignisse mit einem festen Vorlauf an die Engine.
//!
//! Steuergraph und Timeline: `graph.rs`, getaktet 30-mal pro Sekunde aus `advance`.
//!
//! Lok und Big Ben: Logik in `props.rs`, hier Knoten, Busse und Schläge.
//! Ton-Graph (aus `audiograph.scd`): Ton-Knoten und -Verbindungen aus dem Graph-Dokument, siehe `ag_build`.
//! Effekte (VST3, nur nativ): Ketten in `fx.rs`, hier Knoten und Befehle, siehe `fx_cmd`.
//!
//! Mitschnitt (aus `show.scd`, nur nativ): `/rec/start|stop [bin]` schreibt mit DiskOut in den Ordner aus `set_rec_dir`.
//! Sicherung: `autosave_data` / `restore`; Abläufe und der Takt der Sicherung liegen in `desk.rs`.

mod file;

use crate::fx::{self, Chain, Fx, PluginInfo};
use crate::graph::{ag_keys, Graph, V};
use crate::props::{Act, BigBen, Loco, Mode, ANLAESSE};
use crate::osc::{self, Arg};
use crate::show::Val;
use crate::voice::Strip;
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
const G_AG: i32 = 14;
const G_AGOUT: i32 = 15;
const N_REV: i32 = 20;
const N_ALIGN: i32 = 21;
const N_SUB: i32 = 22;
const N_MASTER: i32 = 23;
const N_MON: i32 = 24;
const N_DIFF: i32 = 25;

const SYNTH_SOURCES: [&str; 8] =
    ["src_waves", "src_gulls", "src_engine", "src_whistle", "src_bell", "src_loco", "src_bigben", "src_bbpart"];
const TRIGGERABLE: [&str; 3] = ["src_bell", "src_whistle", "src_bigben"];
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
    /// angehaltener Audio-Cue: Pegel zu, Quelle steht
    paused: bool,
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
    loco: Option<Loco>,
    bigben: Option<BigBen>,
    /// Ton-Eingang aus dem Ton-Graphen (Stereo-Bus); dann wird nur dieser verräumlicht
    ag_in: Option<i32>,
    fx: Chain,
    /// Pegel aus dem Steuergraphen (dB), solange „Pegel“ verbunden ist. Der Fader (`gain_db`) kommt als Trim dazu.
    graph_gain: Option<f64>,
    graph_gain_seen: bool,
    /// Absenkung durch andere Cues (dB)
    duck: f64,
    gain_ramp: Option<file::Ramp>,
    duck_ramp: Option<file::Ramp>,
    /// Audio-Datei: spielender Knoten (-1 = keiner)
    file_node: i32,
    /// fest auf Lautsprecher statt im Raum: {Lautsprecher: [dB Kanal 1, dB Kanal 2]}
    levels: Option<Value>,
}

/// Klang eines Audio-Cues (`/cue/add`): gehört zur Cue-Liste, nicht zur Szene – er überlebt Szenenwechsel und
/// landet nicht in Szenen-Dateien.
pub fn is_cue(id: &str) -> bool {
    id.starts_with("cue_")
}

impl Obj {
    /// Verstärkung am Spatializer: Fader plus Pegel aus dem Graphen, stumm = 0
    fn amp(&self) -> f64 {
        if self.mute || self.paused { 0.0 } else { dbamp(self.gain_db + self.duck + self.graph_gain.unwrap_or(0.0)) }
    }
}

/// Wo eine Effektkette hängt
#[derive(Clone, Debug, PartialEq)]
enum Holder {
    Obj(String),
    Room,
    Ag(String),
}

impl Holder {
    /// Name in Szenen-Dateien und für die Bedienplätze
    fn name(&self) -> String {
        match self {
            Holder::Obj(id) => format!("obj:{id}"),
            Holder::Room => "room".into(),
            Holder::Ag(id) => format!("ag:{id}"),
        }
    }
}

/// Ton-Knoten: eigene Gruppe, Stereo-Bus, ein Verarbeitungs-Synth (außer Effektkette)
struct AgNode {
    ty: String,
    grp: i32,
    bus: i32,
    synth: Option<i32>,
    last: HashMap<String, f64>,
    /// Effektkette (Typ „fxchain“)
    chain: Option<Chain>,
    /// Knoten, die je Stimme rechnen (`PER_VOICE`): eigene Instanz je Klang – Klang-Kennung → (Bus, Synth)
    /// (beim Plugin-Knoten Synth = 0: die Instanzen stehen als `Mirror` am Plugin)
    voices: HashMap<String, (i32, i32)>,
    /// Plugin-Knoten: gewünschtes Plugin (`p.plugin`) und „je Stimme“ (`p.voices`)
    plugin: String,
    per_voice: bool,
    /// Plugin-Knoten: Bus des Sidechain-Eingangs (Stereo; alle Instanzen lesen ihn)
    sc: i32,
}

impl AgNode {
    fn by_voice(&self) -> bool {
        PER_VOICE.contains(&self.ty.as_str()) || (self.ty == "vst" && self.per_voice)
    }
}

/// Kennung des einen Plugins in einem Plugin-Knoten
pub const VST_FID: &str = "p";
/// Ton-Eingang „Sidechain“ am Plugin-Knoten
pub const SC_IN: &str = "sc";

fn vst_want(p: &Value) -> (String, bool) {
    let on = |v: &Value| v.as_bool().unwrap_or_else(|| v.as_f64().is_some_and(|x| x > 0.0));
    (p["plugin"].as_str().unwrap_or("").to_string(), on(&p["voices"]))
}

/// Knotentypen, die jede Stimme einzeln bearbeiten (die Position des Klangs bleibt erhalten).
/// Alle anderen Ton-Knoten mischen ihre Eingänge zu einer Stereo-Summe.
pub const PER_VOICE: [&str; 1] = ["filter"];

/// Signal auf einem Ton-Ausgang: Stimme eines Klangs (mit Position) oder eine Summe
#[derive(Clone)]
struct Stream {
    voice: Option<String>,
    bus: i32,
    mono: f64,
}

fn ag_def(ty: &str) -> Option<&'static str> {
    match ty {
        "verb" => Some("agVerb"),
        "echo" => Some("agEcho"),
        "filter" => Some("agFilter"),
        _ => None,
    }
}

enum Job {
    Send(Vec<u8>),
    FreeBus(i32),
    FreeBuf(i32),
    /// Quelle eines angehaltenen Audio-Cues stehen lassen (Objekt, Quellknoten)
    Hold(String, i32),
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
    /// Kanalzug je Mikroport (Nummer), auch wenn der Mikroport gerade nicht an ist
    strips: HashMap<String, Strip>,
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
    /// Master-Pegel aus dem Steuergraphen (dB); der Master-Fader kommt als Trim dazu
    master_graph: Option<f64>,
    master_graph_seen: bool,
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
    loco_files: Vec<String>,
    loco_bufs: Vec<i32>,
    bb_files: Vec<String>,
    bb_bufs: Vec<i32>,
    next_cbus: i32,
    /// Uhrzeit des Wirts: (Sekunden seit Mitternacht, zu Wirtszeit)
    wall: Option<(f64, f64)>,
    /// zuletzt bekannte Zeit des Wirts
    now: f64,
    ag_nodes: HashMap<String, AgNode>,
    /// Ton-Verbindungen (von, nach) wie im Dokument
    ag_links: Vec<(String, String)>,
    /// Ton-Verbindungen in den Sidechain-Eingang eines Plugin-Knotens (von, nach)
    ag_sc: Vec<(String, String)>,
    ag_want: Vec<(String, String, Value)>,
    ag_sig: String,
    ag_patches: Vec<i32>,
    ag_dirty: bool,
    diff_bus: i32,
    room_fx: Chain,
    plugins: Vec<PluginInfo>,
    /// Stelle der VSTPlugin-UGen je Klangdefinition (defs.json „vstIndex“); leer = kein VST3
    vst_index: HashMap<String, i32>,
    fx_count: u32,
    /// Ordner für Plugin-Presets beim Speichern von Szenen (vom Wirt)
    preset_dir: Option<String>,
    /// Datei, in die scsynth das Suchergebnis schreibt (vom Wirt)
    plugin_file: Option<String>,
    /// Regler-Stand der Effekte geändert (für die Bedienplätze)
    pub fx_dirty: bool,
    /// Effektketten der Ton-Knoten aus einer Szene, warten auf den Aufbau des Ton-Graphen
    ag_fx_pending: Option<Value>,
    /// Ordner für Mitschnitte (vom Wirt); ohne ihn gibt es keinen Mitschnitt (Browser)
    rec_dir: Option<String>,
    /// laufende Mitschnitte: [Lautsprecher, Kopfhörer] → Knoten
    rec_node: [Option<i32>; 2],
    rec_buf: [Option<i32>; 2],
    rec_count: u32,
    /// Ordner für die Presets der automatischen Sicherung (vom Wirt)
    state_fx_dir: Option<String>,
    /// Audio-Dateien der Shows (Name → Pfad, Puffer)
    files: HashMap<String, file::FileEntry>,
    free_bufs: Vec<i32>,
    needs: Vec<i32>,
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
            strips: HashMap::new(),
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
            master_graph: None,
            master_graph_seen: false,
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
            loco_files: Vec::new(),
            loco_bufs: Vec::new(),
            bb_files: Vec::new(),
            bb_bufs: Vec::new(),
            next_cbus: 100,
            wall: None,
            now: 0.0,
            ag_nodes: HashMap::new(),
            ag_links: Vec::new(),
            ag_sc: Vec::new(),
            ag_want: Vec::new(),
            ag_sig: String::new(),
            ag_patches: Vec::new(),
            ag_dirty: false,
            diff_bus: 0,
            room_fx: Chain::default(),
            plugins: Vec::new(),
            vst_index: HashMap::new(),
            fx_count: 0,
            preset_dir: None,
            plugin_file: None,
            fx_dirty: false,
            ag_fx_pending: None,
            rec_dir: None,
            rec_node: [None; 2],
            rec_buf: [None; 2],
            rec_count: 0,
            state_fx_dir: None,
            files: HashMap::new(),
            free_bufs: Vec::new(),
            needs: Vec::new(),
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

    /// Lok-Auspuffschläge (je ein Schlag, mono; höchstens 8), Pfade wie sie der Wirt laden kann
    pub fn set_loco_samples(&mut self, files: &[String]) {
        self.loco_files = files.iter().take(8).cloned().collect();
    }

    /// Big-Ben-Aufnahmen: 5 ganze Schläge (b0..b4), dann 5 Anschläge ohne Teiltöne (r0..r4)
    pub fn set_bigben_samples(&mut self, files: &[String]) {
        if files.len() == 10 {
            self.bb_files = files.to_vec();
        }
    }

    /// Inhalt von samples/extra.json: {"loco": [...], "bigben": [10 Dateien]}
    pub fn set_extra_samples(&mut self, json: &str) -> Result<(), String> {
        let v: Value = serde_json::from_str(json).map_err(|e| e.to_string())?;
        let list = |k: &str| -> Vec<String> {
            v.get(k).and_then(Value::as_array).map(|a| a.iter().filter_map(Value::as_str).map(String::from).collect())
                .unwrap_or_default()
        };
        self.set_loco_samples(&list("loco"));
        self.set_bigben_samples(&list("bigben"));
        Ok(())
    }

    /// Uhrzeit des Wirts (Sekunden seit Mitternacht) zur Zeit `now` – für Big Ben „jetzt“
    pub fn set_wall_clock(&mut self, day_secs: f64, now: f64) {
        self.wall = Some((day_secs, now));
    }

    fn mono_loads(&mut self, files: &[String]) -> Vec<i32> {
        files.iter().map(|f| {
            let b = self.next_buf;
            self.next_buf += 1;
            self.loads.push(Load { buf: b, file: f.clone(), channel: 0 });
            b
        }).collect()
    }

    /// Puffer für Klänge vorab anfordern (vor einer Show alle Klänge der Cue-Liste).
    pub fn preload(&mut self, src: &str) {
        if let Some(sid) = src.strip_prefix("lib:") {
            self.ensure_bufs(sid);
        } else if let Some(name) = src.strip_prefix("file:") {
            self.ensure_file(name);
        }
    }

    /// Alle Klänge einer Szene vorab anfordern
    pub fn preload_scene(&mut self, name: &str) {
        for sid in self.scene_sounds(name) {
            self.ensure_bufs(&sid);
        }
    }

    /// Bibliotheks-Klänge einer Szene
    fn scene_sounds(&self, name: &str) -> Vec<String> {
        let j: Value = self.scenes.get(name).and_then(|j| serde_json::from_str(j).ok()).unwrap_or(Value::Null);
        j["objects"].as_array().map(|a| {
            a.iter().filter_map(|o| o["src"].as_str()?.strip_prefix("lib:").map(String::from)).collect()
        }).unwrap_or_default()
    }

    /// Klänge, die eine Szene braucht, die Bibliothek aber nicht hat
    pub fn scene_missing(&self, name: &str) -> Vec<String> {
        let mut v = self.scene_sounds(name);
        v.retain(|x| !self.lib.contains_key(x));
        v.dedup();
        v
    }

    pub fn scene_names(&self) -> Vec<String> {
        self.scenes.keys().cloned().collect()
    }

    /// Klänge von Audio-Cues: (Kennung des Cues, spielt fortlaufend)
    pub fn cue_objects(&self) -> Vec<(String, bool)> {
        self.objects.iter().filter_map(|o| Some((o.id.strip_prefix("cue_")?.to_string(), o.smode != "oneshot"))).collect()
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
        self.emit(now, g(G_AG, 3, G_FX));
        self.emit(now, g(G_AGOUT, 3, G_AG));
        self.emit(now, g(G_SPAT, 3, G_AGOUT));
        self.emit(now, g(G_REV, 3, G_SPAT));
        let (rev, atmos, sub, spk, mon) =
            (self.rev_bus as f64, self.atmos_bus as f64, self.sub_bus as f64, self.cfg.spk_bus as f64, self.cfg.mon_bus as f64);
        self.s_new(now, "fdn", N_REV, 0, G_REV, &[("in", rev), ("out", atmos)]);
        self.s_new(now, "align", N_ALIGN, 1, G_REV, &[("in", atmos), ("spk", spk)]);
        self.s_new(now, "sub", N_SUB, 1, G_REV, &[("in", sub), ("spk", spk), ("freq", SUB_XOVER)]);
        self.s_new(now, "master", N_MASTER, 1, G_REV, &[("spk", spk), ("gain", self.master_amp())]);
        self.s_new(now, "monitor", N_MON, 1, G_REV, &[("spk", spk), ("out", mon), ("gain", dbamp(self.mon_db))]);
        // Ton-Graph „out“: diffus auf die Hall-Lautsprecher
        self.diff_bus = self.alloc_bus();
        self.s_new(now, "agDiffuse", N_DIFF, 0, G_REV, &[("in", self.diff_bus as f64), ("out", atmos)]);
        let d = self.layout.align_delays();
        self.setn(now, N_ALIGN, "d", &d);
        self.room_apply(now);
        self.spk_apply(now);
        self.set_monitor(self.mon_pos, now);
        self.graph_next = Some(now + GRAPH_DT);
    }

    /// Alles ausgeben, was bis `now` fällig ist (Bewegungen, gestreute Einzeltöne, verzögerte Befehle).
    pub fn advance(&mut self, now: f64) -> Vec<Event> {
        self.now = now;
        self.ag_update(now);
        loop {
            // 0 = Auftrag, 1 = Bewegung, 2 = Einzelton, 3 = Steuertakt (Graph, Lok, kreisende Glocken), 4 = Läutwerk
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
                if let Some(t) = o.bigben.as_ref().and_then(|b| b.next) {
                    pick(t, 4, i, &mut best);
                }
                for r in [&o.gain_ramp, &o.duck_ramp].into_iter().flatten() {
                    pick(r.next, 5, i, &mut best);
                }
            }
            let Some((t, kind, i)) = best else { break };
            match kind {
                0 => match self.jobs.remove(i).2 {
                    Job::Send(m) => self.emit(t, m),
                    Job::FreeBus(b) => self.free_bus.push(b),
                    Job::FreeBuf(b) => {
                        self.emit(t, osc::msg("/b_free", &[Arg::I(b)]));
                        self.free_bufs.push(b);
                    }
                    Job::Hold(id, node) => {
                        // inzwischen weiter oder ersetzt: nichts tun
                        if self.objects.iter().any(|o| o.id == id && o.src == node && o.paused) {
                            self.emit(t, osc::msg("/n_run", &[Arg::I(node), Arg::I(0)]));
                        }
                    }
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
                5 => self.ramp_step(i, t),
                3 => {
                    self.graph_next = Some(t + GRAPH_DT);
                    self.control_tick(t);
                }
                4 => {
                    let act = self.objects[i].bigben.as_mut().unwrap().fire(t);
                    match act {
                        Act::Strike(bell, vel) => self.bb_strike(i, bell, vel, t),
                        Act::Muffle(v) => {
                            let node = self.objects[i].src;
                            self.set(t, node, &[("muffle", v)]);
                        }
                        Act::Wait | Act::Done => {}
                    }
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
            if k.starts_with("buf") {
                self.needs.push(*v as i32);
            }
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
        if name == "bufs" {
            self.needs.extend(vals.iter().map(|v| *v as i32));
        }
        let mut a = vec![Arg::I(node), Arg::S(name), Arg::I(vals.len() as i32)];
        a.extend(vals.iter().map(|v| Arg::F(*v as f32)));
        let m = osc::msg("/n_setn", &a);
        self.emit(t, m);
    }

    fn warn(&mut self, text: String) {
        self.logs.push(("warn".into(), text));
    }

    /// privater Stereo-Bus
    fn alloc_bus(&mut self) -> i32 {
        self.free_bus.pop().unwrap_or_else(|| {
            self.next_bus += 2;
            self.next_bus - 2
        })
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
        if o.levels.is_some() {
            return "spatDir".into();
        }
        // mit Ton-Eingang aus dem Graphen immer zweikanalig
        let st = o.stereo || o.ag_in.is_some() || !o.fx.fx.is_empty();
        format!("spat{}{}", if st { "S" } else { "M" }, if o.width > 0.0 { "W" } else { "P" })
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
        let gain = o.amp();
        let ctl = [("in", o.ag_in.unwrap_or(o.bus) as f64), ("spk", self.cfg.spk_bus as f64), ("revBus", self.rev_bus as f64),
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
        if let Some(l) = &self.objects[i].levels {
            let (g, node) = (self.direct_gains(l, self.objects[i].stereo), self.objects[i].spat);
            return self.setn(t, node, "gains", &g);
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
        self.add_obj_with(id, src, pos, gain_db, density, width, ch, fade, kind, 0.0, None, t)
    }

    /// dazu Absenkung und feste Wege auf die Lautsprecher (`levels`)
    #[allow(clippy::too_many_arguments)]
    fn add_obj_with(&mut self, id: &str, src: &str, pos: P, gain_db: f64, density: f64, width: f64, ch: Option<f64>,
                    fade: f64, kind: Kind, duck: f64, levels: Option<Value>, t: f64) -> Option<usize> {
        let lib = src.strip_prefix("lib:").map(String::from);
        let inp = src.strip_prefix("in:").map(|s| {
            let mut p = s.split('+');
            let first = p.next().and_then(|x| x.parse::<i64>().ok()).unwrap_or(1).max(1) - 1;
            (first as f64, if p.next().is_some() { 1.0 } else { 0.0 })
        });
        let file = src.strip_prefix("file:");
        let known = match &lib {
            Some(sid) => self.ensure_bufs(sid),
            None if file.is_some() => self.ensure_file(file.unwrap()),
            None => inp.is_some() || SYNTH_SOURCES.contains(&src) || src == "src_mic",
        };
        if !known {
            self.warn(format!("unbekannte Quelle {src} (Objekt {id})"));
            return None;
        }
        self.remove_obj(id, 0.1, t);
        let bus = self.alloc_bus();
        let mut o = Obj {
            id: id.to_string(), kind, pos, bus, doppler: 1.0, src_def: src.to_string(), gain_db, mute: false, paused: false, density,
            width, rev: 1.0, lpf: 20000.0, hpf: 20.0, pitch: 1.0, lfe: 1.0, smode: "synth".into(), stereo: false,
            mic_ch: ch, src: -1, spat: -1, spat_def: String::new(), lib: None, last_buf: None, mover: None, task: None,
            loco: None, bigben: None, ag_in: None, fx: Chain::default(), graph_gain: None, graph_gain_seen: false,
            duck, gain_ramp: None, duck_ramp: None, file_node: -1, levels,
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
        } else if let Some(name) = file {
            // den Knoten darin legt `cue_play` an
            self.emit(t, osc::msg("/g_new", &[Arg::I(node), Arg::I(0), Arg::I(G_SRC)]));
            o.smode = "file".into();
            o.stereo = self.file_bufs(name).is_some_and(|b| b.0 != b.1);
        } else if let Some((c, st)) = inp {
            o.smode = "input".into();
            o.stereo = st > 0.0;
            self.s_new(t, "src_in", node, 0, G_SRC, &[("out", bus as f64), ("ch", c), ("st", st)]);
        } else if src == "src_mic" {
            self.s_new(t, "src_mic", node, 0, G_SRC, &[("out", bus as f64), ("ch", ch.unwrap_or(0.0))]);
            if let Some(n) = id.strip_prefix("mic").filter(|n| self.strips.contains_key(*n)) {
                self.set_strip(n, node, t);
            }
        } else {
            self.s_new(t, src, node, 0, G_SRC, &[("out", bus as f64), ("density", density)]);
        }
        self.objects.push(o);
        let i = self.objects.len() - 1;
        self.init_prop(i, t);
        self.make_spat(i, fade, t);
        self.update_obj(i, t);
        self.ag_refresh();
        Some(i)
    }

    fn set_strip(&mut self, n: &str, node: i32, t: f64) {
        let Some((ctl, pk)) = self.strips.get(n).map(|s| (s.controls(), s.peaks())) else { return };
        self.set(t, node, &ctl);
        self.setn(t, node, "pk", &pk);
    }

    fn remove_obj(&mut self, id: &str, fade: f64, t: f64) {
        let Some(i) = self.idx(id) else { return };
        // Big Ben nimmt seine getrennten Glocken mit
        if let Some(ps) = self.objects[i].bigben.as_mut().and_then(|b| b.parts.take()) {
            for p in ps {
                self.remove_obj(&p, fade, t);
            }
        }
        let Some(i) = self.idx(id) else { return };
        let o = self.objects.remove(i);
        // eine getrennte Glocke verschwindet: ihre Glocke klingt wieder über Big Ben
        let owners: Vec<usize> = (0..self.objects.len())
            .filter(|k| self.objects[*k].bigben.as_ref().and_then(|b| b.parts.as_ref()).map(|p| p.contains(&o.id)).unwrap_or(false))
            .collect();
        for k in owners {
            self.bb_route(k, t);
        }
        self.set(t, o.spat, &[("fade", fade), ("gate", 0.0)]);
        let done = t + fade + 0.3;
        self.later(done, Job::Send(osc::msg("/n_free", &[Arg::I(o.src)])));
        self.later(done, Job::FreeBus(o.bus));
        if let Some(b) = o.ag_in {
            self.later(done, Job::FreeBus(b));
        }
        if !o.fx.fx.is_empty() {
            let ugen = self.vst_ugen(&Holder::Obj(o.id.clone()));
            self.fx_close_all(o.fx.clone(), ugen, done);
        }
        self.ag_refresh();
    }

    fn obj_cmd(&mut self, id: &str, cmd: &str, a: &[f64], t: f64) {
        let Some(i) = self.idx(id) else { return self.warn(format!("unbekanntes Objekt {id}")) };
        let a0 = a.first().copied().unwrap_or(0.0);
        let a1 = a.get(1).copied();
        if let (Some(lc), "pos" | "move") = (self.objects[i].loco.as_mut(), cmd) {
            lc.track_y = Some(a1.unwrap_or(0.0));
        }
        match cmd {
            "whistle" => {
                if let Some(lc) = self.objects[i].loco.as_mut() {
                    lc.whistle = a0;
                }
                let node = self.objects[i].src;
                self.set(t, node, &[("whistle", a0)]);
            }
            "trigger" if self.objects[i].bigben.is_some() => {
                // letzten Anlass erneut läuten
                let wall = self.wall.map(|(d, at)| (d + (t - at)).rem_euclid(86400.0));
                let b = self.objects[i].bigben.as_mut().unwrap();
                let (an, h, m) = (b.anlass.clone(), b.h, b.m);
                b.play(&an, h, m, t, wall);
            }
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
                self.objects[i].gain_ramp = None;
                self.objects[i].gain_db = a0;
                if !self.objects[i].mute {
                    let (node, g) = (self.objects[i].spat, self.objects[i].amp());
                    self.set(t, node, &[("gfade", a1.unwrap_or(0.3)), ("gain", g)]);
                }
            }
            "mute" => {
                let o = &mut self.objects[i];
                o.mute = a0 > 0.0;
                let (node, g) = (o.spat, o.amp());
                self.set(t, node, &[("gfade", 0.1), ("gain", g)]);
            }
            "pause" => {
                let on = a0 > 0.0;
                if on == self.objects[i].paused {
                    return;
                }
                self.objects[i].paused = on;
                let o = &self.objects[i];
                let (src, spat, g) = (o.src, o.spat, o.amp());
                if on {
                    // erst ausblenden, dann die Quelle anhalten: kein Knacken
                    self.set(t, spat, &[("gfade", 0.12), ("gain", g)]);
                    self.later(t + 0.15, Job::Hold(id.to_string(), src));
                } else {
                    self.emit(t, osc::msg("/n_run", &[Arg::I(src), Arg::I(1)]));
                    self.set(t, spat, &[("gfade", 0.12), ("gain", g)]);
                }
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
            "pitch" if self.objects[i].smode == "file" => {} // das Tempo einer Datei führt die Cue-Liste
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
    fn master_amp(&self) -> f64 {
        dbamp((self.master_db + self.master_graph.unwrap_or(0.0)).clamp(-90.0, 6.0))
    }

    /// 30-mal pro Sekunde: Steuergraph, Lok-Physik, kreisende Glocken
    fn control_tick(&mut self, t: f64) {
        if !(self.graph.is_empty() && !self.graph.playing) {
            let objs = &self.objects;
            let pos = |id: &str| objs.iter().find(|o| o.id == id).map(|o| o.pos);
            let vals = self.graph.tick(GRAPH_DT, &pos);
            for (to, input, v) in vals {
                self.graph_apply(&to, &input, v, t);
            }
        }
        // Pegel, die der Graph nicht mehr liefert (Verbindung gelöst, Graph geleert): zurück auf den Fader allein
        for i in 0..self.objects.len() {
            let o = &mut self.objects[i];
            let seen = std::mem::take(&mut o.graph_gain_seen);
            if !seen && o.graph_gain.take().is_some() {
                let (node, g) = (o.spat, o.amp());
                self.set(t, node, &[("gfade", 0.1), ("gain", g)]);
            }
        }
        let seen = std::mem::take(&mut self.master_graph_seen);
        if !seen && self.master_graph.take().is_some() {
            self.set(t, N_MASTER, &[("gain", self.master_amp())]);
        }
        for i in 0..self.objects.len() {
            let o = &mut self.objects[i];
            let Some(lc) = o.loco.as_mut() else { continue };
            if let Some(x) = lc.step(GRAPH_DT, o.pos.x) {
                let y = lc.track_y.unwrap_or(o.pos.y);
                if x != o.pos.x || y != o.pos.y {
                    o.pos = P::new(x, y);
                    o.mover = None;
                    self.update_obj(i, t);
                }
            }
            let o = &mut self.objects[i];
            if let Some(c) = o.loco.as_mut().unwrap().controls() {
                let node = o.src;
                self.set(t, node, &c);
            }
        }
        for i in 0..self.objects.len() {
            let Some(b) = self.objects[i].bigben.as_mut() else { continue };
            if !b.orbit.on {
                continue;
            }
            let Some(parts) = b.parts.clone() else { continue };
            b.orbit.a = (b.orbit.a + b.orbit.v * GRAPH_DT).rem_euclid(360.0);
            let (a0, r, c) = (b.orbit.a, b.orbit.r, self.objects[i].pos);
            for (k, id) in parts.iter().enumerate() {
                let Some(j) = self.idx(id) else { continue };
                let a = (a0 + k as f64 * 72.0).to_radians();
                let o = &mut self.objects[j];
                o.mover = None;
                o.pos = c.add(P::new(r * libm::sin(a), -r * libm::cos(a)));
                self.update_obj(j, t);
            }
        }
    }

    // ------------------------------------------------------------ Lok und Big Ben
    /// Zustand für Lok bzw. Big Ben anlegen, sobald ein solches Objekt entsteht
    fn init_prop(&mut self, i: usize, t: f64) {
        let node = self.objects[i].src;
        match self.objects[i].src_def.as_str() {
            "src_loco" => {
                self.objects[i].loco = Some(Loco::new(self.objects[i].pos.y));
                if self.loco_bufs.is_empty() && !self.loco_files.is_empty() {
                    let f = self.loco_files.clone();
                    self.loco_bufs = self.mono_loads(&f);
                }
                if !self.loco_bufs.is_empty() {
                    let mut b: Vec<f64> = self.loco_bufs.iter().map(|x| *x as f64).collect();
                    let n = b.len() as f64;
                    b.resize(8, b[0]);
                    self.setn(t, node, "bufs", &b);
                    self.set(t, node, &[("nbufs", n)]);
                }
            }
            "src_bigben" => {
                if self.bb_bufs.is_empty() && !self.bb_files.is_empty() {
                    let f = self.bb_files.clone();
                    self.bb_bufs = self.mono_loads(&f);
                }
                let dbus = self.next_cbus;
                self.next_cbus += 1;
                self.emit(t, osc::msg("/c_set", &[Arg::I(dbus), Arg::F(0.0)]));
                let mode = if self.bb_bufs.is_empty() { Mode::Synth } else { Mode::Sampler };
                self.objects[i].bigben = Some(BigBen::new(dbus, mode));
                self.bb_set_mode(i, mode, t);
            }
            _ => {}
        }
    }

    fn bb_set_mode(&mut self, i: usize, mode: Mode, t: f64) {
        let b = self.objects[i].bigben.as_mut().unwrap();
        b.mode = mode;
        let node = self.objects[i].src;
        // im Hybrid kommt der Anschlag aus der Aufnahme
        self.set(t, node, &[("clang", if mode == Mode::Hybrid { 0.0 } else { 1.0 })]);
    }

    /// Objekt, auf das eine Glocke klingt: das getrennte Glocken-Objekt, falls vorhanden, sonst Big Ben selbst
    fn bb_target(&self, i: usize, bell: usize) -> usize {
        self.objects[i].bigben.as_ref()
            .and_then(|b| b.parts.as_ref())
            .and_then(|p| p.get(bell))
            .and_then(|id| self.idx(id))
            .unwrap_or(i)
    }

    /// Ausgänge der Synthese auf die Glocken-Busse legen (0 = Standard-Ausgang)
    fn bb_route(&mut self, i: usize, t: f64) {
        let ctl: Vec<(String, f64)> = (0..5).map(|bell| {
            let k = self.bb_target(i, bell);
            (format!("o{bell}"), if k == i { 0.0 } else { self.objects[k].bus as f64 })
        }).collect();
        let node = self.objects[i].src;
        let c: Vec<(&str, f64)> = ctl.iter().map(|(k, v)| (k.as_str(), *v)).collect();
        self.set(t, node, &c);
    }

    fn bb_strike(&mut self, i: usize, bell: usize, vel: f64, t: f64) {
        let v = vel * self.rrand(0.9, 1.0);
        let k = self.bb_target(i, bell);
        let b = self.objects[i].bigben.as_ref().unwrap();
        let (muffle, dbus) = (b.muffle, b.dbus);
        let mode = if self.bb_bufs.is_empty() { Mode::Synth } else { b.mode };
        let out = self.objects[k].bus as f64;
        let smp = |st: &mut Stage, buf: i32| {
            let node = st.node();
            st.s_new(t, "bb_smp", node, 1, G_SRC,
                     &[("out", out), ("buf", buf as f64), ("amp", v), ("muffle", muffle), ("dbus", dbus as f64)]);
        };
        if mode == Mode::Sampler {
            smp(self, self.bb_bufs[bell]);
        } else {
            let node = self.objects[i].src;
            self.set(t, node, &[(["b0", "b1", "b2", "b3", "b4"][bell], v)]);
            if mode == Mode::Hybrid {
                smp(self, self.bb_bufs[5 + bell]);
            }
        }
    }

    fn bb_split(&mut self, i: usize, on: bool, t: f64) {
        let id = self.objects[i].id.clone();
        let has = self.objects[i].bigben.as_ref().unwrap().parts.is_some();
        if on && !has {
            let (pos, gain) = (self.objects[i].pos, self.objects[i].gain_db);
            let ids: Vec<String> = (0..5).map(|k| format!("{id}_glocke{}", k + 1)).collect();
            for (k, pid) in ids.iter().enumerate() {
                self.add_obj(pid, "src_bbpart", pos.add(P::new((k as f64 - 2.0) * 3.0, 0.0)), gain, 0.5, 0.0, None, 0.1,
                             Kind::Atmos, t);
            }
            let i = self.idx(&id).unwrap();
            self.objects[i].bigben.as_mut().unwrap().parts = Some(ids);
            self.bb_route(i, t);
        }
        if !on && has {
            let b = self.objects[i].bigben.as_mut().unwrap();
            b.orbit.on = false;
            let ps = b.parts.take().unwrap();
            self.bb_route(i, t);
            for pid in ps {
                self.remove_obj(&pid, 0.5, t);
            }
        }
    }

    fn bb_orbit(&mut self, i: usize, on: bool, r: Option<f64>, v: Option<f64>, t: f64) {
        {
            let b = self.objects[i].bigben.as_mut().unwrap();
            if let Some(r) = r {
                b.orbit.r = r.clamp(0.5, 100.0);
            }
            if let Some(v) = v {
                b.orbit.v = v.clamp(-360.0, 360.0);
            }
        }
        if on && self.objects[i].bigben.as_ref().unwrap().parts.is_none() {
            self.bb_split(i, true, t);
        }
        let i = self.idx(&self.objects[i].id.clone()).unwrap();
        let b = self.objects[i].bigben.as_mut().unwrap();
        b.orbit.on = on && b.parts.is_some();
    }

    /// Läutwerk anhalten und alles Klingende in ~1 s abdämpfen
    fn bb_damp(&mut self, i: usize, t: f64) {
        let node = self.objects[i].src;
        let b = self.objects[i].bigben.as_mut().unwrap();
        b.stop();
        let (dbus, muffle) = (b.dbus, b.muffle);
        self.emit(t, osc::msg("/c_set", &[Arg::I(dbus), Arg::F(1.0)]));
        self.set(t, node, &[("damp", 0.03)]);
        self.later(t + 1.2, Job::Send(osc::msg("/c_set", &[Arg::I(dbus), Arg::F(0.0)])));
        self.later(t + 1.2, Job::Send(Self::set_msg(node, &[("damp", 1.0), ("muffle", muffle)])));
    }

    /// /obj/<id>/bigben <befehl> …
    fn bigben_cmd(&mut self, id: &str, args: &[Val], t: f64) {
        let Some(i) = self.idx(id) else { return self.warn(format!("unbekanntes Objekt {id}")) };
        if self.objects[i].bigben.is_none() {
            return self.warn(format!("{id} ist kein Big Ben"));
        }
        let text = |k: usize| match args.get(k) {
            Some(Val::S(s)) => s.clone(),
            Some(Val::I(x)) => x.to_string(),
            Some(Val::F(x)) => x.to_string(),
            None => String::new(),
        };
        let num = |k: usize| match args.get(k) {
            Some(Val::I(x)) => Some(*x as f64),
            Some(Val::F(x)) => Some(*x),
            Some(Val::S(s)) => s.parse().ok(),
            None => None,
        };
        let node = self.objects[i].src;
        match text(0).as_str() {
            "play" => {
                let wall = self.wall.map(|(d, at)| (d + (t - at)).rem_euclid(86400.0));
                let b = self.objects[i].bigben.as_mut().unwrap();
                let (h, m) = (num(2).map(|x| x as i64).unwrap_or(b.h), num(3).map(|x| x as i64).unwrap_or(b.m));
                b.play(&text(1), h, m, t, wall);
            }
            "stop" => {
                let b = self.objects[i].bigben.as_mut().unwrap();
                b.stop();
                let m = b.muffle;
                self.set(t, node, &[("muffle", m)]);
            }
            "muffle" => {
                let m = num(1).unwrap_or(0.0).clamp(0.0, 1.0);
                self.objects[i].bigben.as_mut().unwrap().muffle = m;
                self.set(t, node, &[("muffle", m)]);
            }
            "tempo" => self.objects[i].bigben.as_mut().unwrap().tempo = num(1).unwrap_or(1.0).clamp(0.5, 2.0),
            "mode" => self.bb_set_mode(i, Mode::parse(&text(1)), t),
            "split" => self.bb_split(i, num(1).unwrap_or(0.0) > 0.0, t),
            "orbit" => self.bb_orbit(i, num(1).unwrap_or(0.0) > 0.0, num(2), num(3), t),
            "damp" => self.bb_damp(i, t),
            "strike" => {
                let bell = (num(1).unwrap_or(4.0) as i64).clamp(0, 4) as usize;
                self.bb_strike(i, bell, num(2).unwrap_or(1.0).clamp(0.2, 1.0), t);
            }
            other => self.warn(format!("Big Ben kennt {other} nicht")),
        }
    }

    /// /obj/<id>/loco <param> <wert>
    fn loco_cmd(&mut self, id: &str, key: &str, v: f64) {
        let Some(i) = self.idx(id) else { return self.warn(format!("unbekanntes Objekt {id}")) };
        let y = self.objects[i].pos.y;
        match self.objects[i].loco.as_mut() {
            Some(lc) => {
                if !lc.set(key, v, y) {
                    self.warn(format!("Lok kennt {key} nicht"));
                }
            }
            None => self.warn(format!("{id} ist keine Lok")),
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
                        if let Some(lc) = o.loco.as_mut() {
                            lc.track_y = Some(p.y);
                        }
                        self.update_obj(i, t);
                    }
                }
                ("trigger", V::B(true)) => self.obj_cmd(id, "trigger", &[], t),
                (k, V::N(x)) if k.starts_with("fx.") => {
                    let q: Vec<&str> = k.split('.').collect();
                    if q.len() == 3 {
                        let h = Holder::Obj(id.to_string());
                        self.fx_param(&h, q[1], q[2].parse().unwrap_or(usize::MAX), x.clamp(0.0, 1.0), true, t);
                    }
                }
                // Pegel: der Graph liefert den Wert, der Fader bleibt als Trim obendrauf (`Obj::amp`)
                ("gain", V::N(x)) => {
                    let o = &mut self.objects[i];
                    o.graph_gain_seen = true;
                    if o.graph_gain.map_or(true, |g| (g - x).abs() > 1e-4) {
                        o.graph_gain = Some(x);
                        let (node, g) = (o.spat, o.amp());
                        self.set(t, node, &[("gfade", 0.1), ("gain", g)]);
                    }
                }
                (k, V::N(x)) => {
                    let o = &self.objects[i];
                    let cur = match k {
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
        } else if let Some(id) = to.strip_prefix("ag:") {
            let V::N(x) = v else { return };
            let Some(a) = self.ag_nodes.get_mut(id) else { return };
            if input.starts_with("fx.") {
                let q: Vec<&str> = input.split('.').collect();
                if q.len() == 3 {
                    let h = Holder::Ag(id.to_string());
                    self.fx_param(&h, q[1], q[2].parse().unwrap_or(usize::MAX), x, true, t);
                }
                return;
            }
            if a.last.get(input) != Some(&x) {
                a.last.insert(input.to_string(), x);
                if a.synth.is_some() || a.ty == "vst" {
                    let grp = a.grp; // an die Gruppe: gilt für die Instanzen aller Stimmen
                    self.set(t, grp, &[(input, x)]);
                }
            }
        } else if to == "room" {
            if let V::N(x) = v {
                self.room_set(input, x, t);
            }
        } else if to == "master" && input == "gain" {
            if let V::N(x) = v {
                self.master_graph_seen = true;
                if self.master_graph.map_or(true, |g| (g - x).abs() > 0.01) {
                    self.master_graph = Some(x);
                    self.set(t, N_MASTER, &[("gain", self.master_amp())]);
                }
            }
        }
    }

    // ------------------------------------------------------------ Effekte (VST3)
    /// Inhalt von defs.json: Stelle der VSTPlugin-UGen in fxVst/fxRoomVst. Ohne diesen Aufruf gibt es keine Effekte.
    pub fn set_defs_info(&mut self, json: &str) -> Result<(), String> {
        let v: Value = serde_json::from_str(json).map_err(|e| e.to_string())?;
        if let Some(m) = v.get("vstIndex").and_then(Value::as_object) {
            for (k, x) in m {
                if let Some(i) = x.as_i64() {
                    self.vst_index.insert(k.clone(), i as i32);
                }
            }
        }
        Ok(())
    }

    /// Suchergebnis von `/vst_search` (Dateiinhalt)
    pub fn set_plugins(&mut self, text: &str) {
        self.plugins = fx::parse_plugins(text).into_iter().filter(|p| !p.synth).collect();
        self.fx_dirty = true;
    }

    /// Ordner für Presets (Szenen) und Datei für das Suchergebnis – beides liest und schreibt scsynth selbst
    pub fn set_fx_paths(&mut self, preset_dir: Option<&str>, plugin_file: Option<&str>) {
        self.preset_dir = preset_dir.map(String::from);
        self.plugin_file = plugin_file.map(String::from);
    }

    fn vst_scan(&mut self, t: f64) {
        match self.plugin_file.clone() {
            // Optionen 2 = in den Zwischenspeicher; Wirt liest die Datei nach `/done /vst_search`
            Some(f) => self.emit(t, osc::msg("/cmd", &[Arg::S("/vst_search"), Arg::I(2), Arg::S(&f), Arg::F(0.0),
                                                       Arg::I(0), Arg::I(0)])),
            None => self.warn("VST3: keine Datei für das Suchergebnis".into()),
        }
    }

    fn chain_mut(&mut self, h: &Holder) -> Option<&mut Chain> {
        match h {
            Holder::Obj(id) => {
                let i = self.idx(id)?;
                Some(&mut self.objects[i].fx)
            }
            Holder::Room => Some(&mut self.room_fx),
            Holder::Ag(id) => self.ag_nodes.get_mut(id).and_then(|a| a.chain.as_mut()),
        }
    }

    /// Klangdefinition der Plugin-Instanzen eines Halters: Plugin-Knoten mit Sidechain-Eingang (`fxVstSc`, falls
    /// gebaut), Raum hinter dem Hall, sonst Effektkette auf dem Bus
    fn vst_def(&self, h: &Holder) -> &'static str {
        match h {
            Holder::Room => "fxRoomVst",
            Holder::Ag(id) if self.ag_nodes.get(id).is_some_and(|a| a.ty == "vst") => self.sc_def(),
            _ => "fxVst",
        }
    }

    /// ältere Definitionen ohne `fxVstSc`: Plugin-Knoten laufen ohne Sidechain weiter
    fn sc_def(&self) -> &'static str {
        if self.vst_index.contains_key("fxVstSc") { "fxVstSc" } else { "fxVst" }
    }

    fn vst_ugen(&self, h: &Holder) -> i32 {
        self.vst_index.get(self.vst_def(h)).copied().unwrap_or(0)
    }

    /// Plugin in eine Kette hängen und öffnen
    fn fx_add(&mut self, h: &Holder, key: &str, fid: Option<String>, mix: f64, bypass: f64, preset: Option<String>, t: f64) {
        if self.vst_index.is_empty() {
            return self.warn("VST3 nicht verfügbar (fxVst fehlt in defs.json)".into());
        }
        // Gruppe und Bus der Kette
        let (bus, mono, grp, sc) = match h {
            Holder::Obj(id) => {
                let Some(i) = self.idx(id) else { return self.warn(format!("unbekanntes Objekt {id}")) };
                if self.objects[i].fx.grp.is_none() {
                    let g = self.node();
                    self.emit(t, osc::msg("/g_new", &[Arg::I(g), Arg::I(1), Arg::I(G_FX)]));
                    self.objects[i].fx.grp = Some(g);
                }
                let o = &self.objects[i];
                (o.bus, if o.stereo { 0.0 } else { 1.0 }, o.fx.grp, 0)
            }
            Holder::Room => (self.rev_bus, 0.0, None, 0),
            Holder::Ag(id) => match self.ag_nodes.get(id) {
                Some(a) if a.chain.is_some() => (a.bus, 0.0, a.chain.as_ref().unwrap().grp, a.sc),
                _ => return self.warn(format!("kein Effekt-Knoten {id}")),
            },
        };
        let fid = fid.unwrap_or_else(|| loop {
            self.fx_count += 1;
            let f = format!("f{}", self.fx_count);
            if self.chain_mut(h).map(|c| c.find(&f).is_none()).unwrap_or(true) {
                break f;
            }
        });
        let node = self.node();
        match grp {
            Some(g) => {
                let def = self.vst_def(h);
                let mut ctl = vec![("bus", bus as f64), ("mix", mix), ("bypass", bypass), ("mono", mono)];
                if def == "fxVstSc" {
                    ctl.push(("sc", sc as f64));
                }
                self.s_new(t, def, node, 1, g, &ctl)
            }
            None => self.s_new(t, "fxRoomVst", node, 3, N_REV,
                               &[("in", bus as f64), ("out", self.atmos_bus as f64), ("mix", mix), ("bypass", bypass)]),
        }
        let ugen = self.vst_ugen(h);
        // Editor anfordern, damit das Plugin-Fenster später geöffnet werden kann; einfädig, ohne Sandbox.
        // `dirty` von Anfang an: die automatische Sicherung verweist auf eine Preset-Datei je Plugin, also
        // muss sie auch für unveränderte Plugins einmal geschrieben werden.
        self.emit(t, fx::u_cmd(node, ugen, "/open", &[Arg::S(key), Arg::I(1), Arg::I(0), Arg::I(0)]));
        let f = Fx { fid, key: key.to_string(), mix, bypass, node, ready: false, failed: false, editor: false,
                     names: Vec::new(), vals: Vec::new(), dirty: true, preset, latency: 0.0, mirrors: Vec::new(),
                     touched: Vec::new() };
        if let Some(c) = self.chain_mut(h) {
            c.fx.push(f);
        }
        if let Holder::Obj(id) = h {
            // ab jetzt zweikanalig verräumlichen
            let i = self.idx(id).unwrap();
            self.update_obj(i, t); // wechselt bei Bedarf auf zweikanalige Verräumlichung
            self.ag_refresh();
        }
        self.fx_dirty = true;
    }

    fn fx_remove(&mut self, h: &Holder, fid: &str, t: f64) {
        let ugen = self.vst_ugen(h);
        let Some(c) = self.chain_mut(h) else { return };
        let Some(k) = c.fx.iter().position(|f| f.fid == fid) else { return };
        let f = c.fx.remove(k);
        self.emit(t, fx::u_cmd(f.node, ugen, "/close", &[]));
        self.set(t, f.node, &[("gate", 0.0)]);
        for m in &f.mirrors {
            self.emit(t, fx::u_cmd(m.node, ugen, "/close", &[]));
            self.set(t, m.node, &[("gate", 0.0)]);
        }
        if let Holder::Obj(id) = h {
            let i = self.idx(id).unwrap();
            self.update_obj(i, t); // wechselt bei Bedarf auf zweikanalige Verräumlichung
            self.ag_refresh();
        }
        self.fx_dirty = true;
    }

    /// alle Plugins einer Kette schließen und freigeben (Kette verschwindet)
    fn fx_close_all(&mut self, c: Chain, ugen: i32, t: f64) {
        for f in &c.fx {
            for node in std::iter::once(f.node).chain(f.mirrors.iter().map(|m| m.node)) {
                self.emit(t, fx::u_cmd(node, ugen, "/close", &[]));
                self.emit(t, osc::msg("/n_free", &[Arg::I(node)]));
            }
        }
        if let Some(g) = c.grp {
            self.emit(t, osc::msg("/n_free", &[Arg::I(g)]));
        }
        self.fx_dirty = true;
    }

    /// Regler eines Plugins; `quiet` = nur senden, wenn sich der Wert ändert (Steuergraph)
    fn fx_param(&mut self, h: &Holder, fid: &str, idx: usize, val: f64, quiet: bool, t: f64) {
        let ugen = self.vst_ugen(h);
        let Some(f) = self.chain_mut(h).and_then(|c| c.find(fid)) else { return };
        if !f.ready || idx >= f.vals.len() || (quiet && (f.vals[idx] - val).abs() <= 1e-4) {
            return;
        }
        f.vals[idx] = val;
        f.dirty = true;
        let nodes: Vec<i32> = std::iter::once(f.node).chain(f.mirrors.iter().filter(|m| m.ready).map(|m| m.node)).collect();
        for node in nodes {
            self.emit(t, fx::u_cmd(node, ugen, "/set", &[Arg::I(idx as i32), Arg::F(val as f32)]));
        }
        self.fx_dirty = true;
    }

    /// /obj/<id>/fx, /room/fx, /ag/<knoten>/fx: [Befehl, fid/Plugin, Werte …]
    fn fx_cmd(&mut self, h: Holder, args: &[Val], t: f64) {
        let text = |k: usize| match args.get(k) {
            Some(Val::S(s)) => s.clone(),
            Some(Val::I(x)) => x.to_string(),
            Some(Val::F(x)) => x.to_string(),
            None => String::new(),
        };
        let num = |k: usize| match args.get(k) {
            Some(Val::I(x)) => *x as f64,
            Some(Val::F(x)) => *x,
            Some(Val::S(s)) => s.parse().unwrap_or(0.0),
            None => 0.0,
        };
        let (cmd, fid) = (text(0), text(1));
        let ugen = self.vst_ugen(&h);
        match cmd.as_str() {
            "add" => self.fx_add(&h, &fid, None, 1.0, 0.0, None, t),
            "remove" => self.fx_remove(&h, &fid, t),
            "bypass" | "mix" => {
                let v = num(2).clamp(0.0, 1.0);
                let Some(f) = self.chain_mut(&h).and_then(|c| c.find(&fid)) else { return };
                if cmd == "bypass" { f.bypass = v } else { f.mix = v }
                let node = f.node;
                self.set(t, node, &[(if cmd == "bypass" { "bypass" } else { "mix" }, v)]);
                self.fx_dirty = true;
            }
            "param" => self.fx_param(&h, &fid, num(2) as usize, num(3).clamp(0.0, 1.0), false, t),
            "editor" => {
                let Some(f) = self.chain_mut(&h).and_then(|c| c.find(&fid)) else { return };
                if f.ready {
                    let node = f.node;
                    self.emit(t, fx::u_cmd(node, ugen, "/vis", &[Arg::I((num(2) > 0.0) as i32)]));
                }
            }
            "refresh" => {
                let Some(f) = self.chain_mut(&h).and_then(|c| c.find(&fid)) else { return };
                if f.ready {
                    let (node, n) = (f.node, f.names.len() as i32);
                    self.emit(t, fx::u_cmd(node, ugen, "/param_query", &[Arg::I(0), Arg::I(n)]));
                }
            }
            "up" => {
                // in der Kette eins nach vorn (nicht im Raum: dort laufen die Plugins parallel)
                if h == Holder::Room {
                    return;
                }
                let Some(c) = self.chain_mut(&h) else { return };
                let Some(k) = c.fx.iter().position(|f| f.fid == fid) else { return };
                if k == 0 {
                    return;
                }
                c.fx.swap(k, k - 1);
                let (a, b) = (c.fx[k - 1].node, c.fx[k].node);
                self.emit(t, osc::msg("/n_before", &[Arg::I(a), Arg::I(b)]));
                self.fx_dirty = true;
            }
            other => self.warn(format!("unbekannter Effekt-Befehl {other}")),
        }
    }

    /// Plugin zu einem Engine-Knoten; dritter Wert = Nummer der Stimmen-Instanz, falls es eine ist
    fn fx_locate(&self, node: i32) -> Option<(Holder, usize, Option<usize>)> {
        for o in &self.objects {
            if let Some(k) = o.fx.fx.iter().position(|f| f.node == node) {
                return Some((Holder::Obj(o.id.clone()), k, None));
            }
        }
        if let Some(k) = self.room_fx.fx.iter().position(|f| f.node == node) {
            return Some((Holder::Room, k, None));
        }
        for (id, a) in &self.ag_nodes {
            for (k, f) in a.chain.iter().flat_map(|c| c.fx.iter().enumerate()) {
                if f.node == node {
                    return Some((Holder::Ag(id.clone()), k, None));
                }
                if let Some(m) = f.mirrors.iter().position(|m| m.node == node) {
                    return Some((Holder::Ag(id.clone()), k, Some(m)));
                }
            }
        }
        None
    }

    /// Antwort von scsynth (vom Wirt weitergereicht): `/vst_open`, `/vst_param`, `/vst_auto`
    pub fn engine_reply(&mut self, addr: &str, args: &[Val], now: f64) {
        let num = |k: usize| match args.get(k) {
            Some(Val::I(x)) => *x as f64,
            Some(Val::F(x)) => *x,
            _ => f64::NAN,
        };
        let node = num(0) as i32;
        let Some((h, k, mirror)) = self.fx_locate(node) else { return };
        let ugen = self.vst_ugen(&h);
        let plugins = self.plugins.clone();
        let hname = h.name();
        let c = self.chain_mut(&h).unwrap();
        let f = &mut c.fx[k];
        if let Some(m) = mirror {
            // Instanz einer Stimme: nach dem Öffnen auf den Stand der ersten Instanz bringen
            if addr == "/vst_open" && num(2) > 0.0 {
                f.mirrors[m].ready = true;
                let vals = if f.ready { f.vals.clone() } else { Vec::new() };
                for (i, v) in vals.iter().enumerate() {
                    self.emit(now, fx::u_cmd(node, ugen, "/set", &[Arg::I(i as i32), Arg::F(*v as f32)]));
                }
                self.fx_dirty = true;
            }
            return;
        }
        let mirrors: Vec<i32> = f.mirrors.iter().filter(|m| m.ready).map(|m| m.node).collect();
        match addr {
            "/vst_open" => {
                if num(2) > 0.0 {
                    f.ready = true;
                    f.editor = num(3) > 0.0;
                    f.names = plugins.iter().find(|p| p.key == f.key || p.name == f.key).map(|p| p.params.clone()).unwrap_or_default();
                    f.vals = vec![0.0; f.names.len()];
                    let (n, preset) = (f.names.len() as i32, f.preset.take());
                    let msg = format!("Effekt {} auf {hname}: {}", f.fid, f.key);
                    if let Some(p) = preset {
                        self.emit(now, fx::u_cmd(node, ugen, "/program_read", &[Arg::S(&p), Arg::I(1)]));
                    }
                    self.emit(now, fx::u_cmd(node, ugen, "/param_query", &[Arg::I(0), Arg::I(n)]));
                    self.logs.push(("info".into(), msg));
                } else {
                    f.failed = true;
                    let key = f.key.clone();
                    self.warn(format!("Plugin {key} ließ sich nicht öffnen"));
                }
                self.fx_dirty = true;
            }
            "/vst_param" | "/vst_auto" => {
                let (i, v) = (num(2), num(3));
                if i >= 0.0 && (i as usize) < f.vals.len() {
                    f.vals[i as usize] = v;
                    if addr == "/vst_auto" {
                        f.dirty = true; // im Plugin-Fenster geändert
                        f.touched.retain(|x| *x != i as usize);
                        f.touched.insert(0, i as usize);
                        f.touched.truncate(8);
                    }
                    // Instanzen der Stimmen folgen der ersten
                    for m in mirrors {
                        self.emit(now, fx::u_cmd(m, ugen, "/set", &[Arg::I(i as i32), Arg::F(v as f32)]));
                    }
                    self.fx_dirty = true;
                }
            }
            "/vst_latency" => {
                if f.latency != num(2) {
                    f.latency = num(2);
                    self.fx_dirty = true;
                }
            }
            "/vst_program_read" => {
                let n = f.names.len() as i32;
                self.emit(now, fx::u_cmd(node, ugen, "/param_query", &[Arg::I(0), Arg::I(n)]));
            }
            _ => {}
        }
    }

    /// Presets aller geöffneten Plugins in `preset_dir` schreiben lassen (beim Speichern einer Szene);
    /// `force` = auch unveränderte
    pub fn write_presets(&mut self, force: bool, t: f64) {
        let Some(dir) = self.preset_dir.clone() else { return };
        self.write_presets_to(&dir, force, t);
    }

    fn write_presets_to(&mut self, dir: &str, force: bool, t: f64) {
        let mut todo = Vec::new();
        let hs: Vec<Holder> = self.objects.iter().map(|o| Holder::Obj(o.id.clone()))
            .chain([Holder::Room]).chain(self.ag_nodes.keys().map(|k| Holder::Ag(k.clone()))).collect();
        for h in hs {
            let ugen = self.vst_ugen(&h);
            let name = h.name();
            if let Some(c) = self.chain_mut(&h) {
                for f in c.fx.iter_mut().filter(|f| f.ready && (force || f.dirty)) {
                    f.dirty = false;
                    todo.push((f.node, ugen, fx::preset_path(dir, &name, &f.fid)));
                }
            }
        }
        for (node, ugen, p) in todo {
            self.emit(t, fx::u_cmd(node, ugen, "/program_write", &[Arg::S(&p), Arg::I(1)]));
        }
    }

    fn fx_restore(&mut self, h: &Holder, list: &Value, t: f64) {
        for d in list.as_array().cloned().unwrap_or_default() {
            let key = d["key"].as_str().unwrap_or("").to_string();
            if key.is_empty() {
                continue;
            }
            let fid = d["fid"].as_str().map(String::from);
            let mix = d["mix"].as_f64().unwrap_or(1.0);
            let bypass = d["bypass"].as_f64().unwrap_or(0.0);
            let preset = d["preset"].as_str().map(String::from);
            self.fx_add(h, &key, fid, mix, bypass, preset, t);
        }
    }

    /// Stand aller Effektketten und die Plugin-Liste (für die Bedienplätze)
    pub fn fx_state(&self) -> Value {
        let mut m = serde_json::Map::new();
        m.insert("room".into(), self.room_fx.state());
        for o in &self.objects {
            if !o.fx.fx.is_empty() {
                m.insert(format!("obj:{}", o.id), o.fx.state());
            }
        }
        for (id, a) in &self.ag_nodes {
            if let Some(c) = &a.chain {
                m.insert(format!("ag:{id}"), c.state());
            }
        }
        json!({"available": !self.vst_index.is_empty(), "chains": m,
               "plugins": self.plugins.iter().map(|p| json!({"key": p.key, "name": p.name, "vendor": p.vendor,
                   "category": p.category, "editor": p.editor, "sidechain": p.inputs >= 2})).collect::<Vec<_>>()})
    }

    // ------------------------------------------------------------ Ton-Graph
    /// Objekte kamen dazu oder gingen: Verbindungen neu, falls es welche gibt
    fn ag_refresh(&mut self) {
        if !self.ag_links.is_empty() {
            self.ag_dirty = true;
        }
    }

    /// Ton-Knoten und -Verbindungen aus dem Graph-Dokument übernehmen; neu aufgebaut wird nur, wenn sich die
    /// Struktur geändert hat (oder Objekte kamen/gingen).
    fn ag_update(&mut self, t: f64) {
        if !self.started {
            return;
        }
        let doc = self.graph.doc();
        let nodes: Vec<(String, String, Value)> = doc["nodes"].as_array().map(|a| a.iter().filter_map(|d| {
            let ty = d["type"].as_str()?;
            ag_keys(ty)?;
            let id = d["id"].as_str().map(String::from).unwrap_or_else(|| d["id"].to_string());
            Some((id, ty.to_string(), d["p"].clone()))
        }).collect()).unwrap_or_default();
        let s = |v: &Value| v.as_str().map(String::from).unwrap_or_else(|| v.to_string());
        let links: Vec<(String, String)> = doc["links"].as_array().map(|a| a.iter()
            .filter(|l| l["to"][1].as_str() == Some("snd"))
            .map(|l| (s(&l["from"][0]), s(&l["to"][0]))).collect()).unwrap_or_default();
        let sc: Vec<(String, String)> = doc["links"].as_array().map(|a| a.iter()
            .filter(|l| l["to"][1].as_str() == Some(SC_IN))
            .map(|l| (s(&l["from"][0]), s(&l["to"][0]))).collect()).unwrap_or_default();
        let mut a: Vec<String> = nodes.iter().map(|n| match n.1.as_str() {
            "vst" => { let (k, v) = vst_want(&n.2); format!("{}:vst:{k}:{v}", n.0) }
            _ => format!("{}:{}", n.0, n.1),
        }).collect();
        a.sort();
        let mut b: Vec<String> = links.iter().map(|l| format!("{}>{}", l.0, l.1))
            .chain(sc.iter().map(|l| format!("{}>{}:sc", l.0, l.1))).collect();
        b.sort();
        let sig = format!("{}|{}", a.join(","), b.join(","));
        let mut sync = false;
        if sig != self.ag_sig || self.ag_dirty {
            self.ag_sig = sig;
            self.ag_dirty = false;
            self.ag_want = nodes;
            self.ag_links = links;
            self.ag_sc = sc;
            self.ag_build(t);
            sync = true;
        }
        // Effektketten der Ton-Knoten aus der Szene: alte Plugins raus, gespeicherte rein
        if let Some(data) = self.ag_fx_pending.take() {
            sync = true;
            let ids: Vec<String> = self.ag_nodes.iter().filter(|(_, a)| a.chain.is_some()).map(|(k, _)| k.clone()).collect();
            for id in ids {
                let ugen = self.vst_ugen(&Holder::Ag(id.clone()));
                let a = self.ag_nodes.get_mut(&id).unwrap();
                let c = a.chain.as_mut().unwrap();
                let old = Chain { fx: std::mem::take(&mut c.fx), grp: None };
                self.fx_close_all(old, ugen, t);
                if let Some(list) = data.get(&id) {
                    self.fx_restore(&Holder::Ag(id.clone()), list, t);
                }
            }
        }
        if sync {
            self.vst_sync(t);
        }
    }

    /// Plugin-Knoten: das gewünschte Plugin öffnen (ein anderes vorher schließen) und bei „je Stimme“ für jede
    /// ankommende Stimme eine eigene Instanz auf ihrem Bus halten.
    fn vst_sync(&mut self, t: f64) {
        let ids: Vec<String> = self.ag_nodes.iter().filter(|(_, a)| a.ty == "vst").map(|(k, _)| k.clone()).collect();
        for id in ids {
            let h = Holder::Ag(id.clone());
            let (def, ugen) = (self.vst_def(&h), self.vst_ugen(&h));
            let a = &self.ag_nodes[&id];
            let (want, mix, bypass) = (a.plugin.clone(), a.last.get("mix").copied().unwrap_or(1.0),
                                       a.last.get("bypass").copied().unwrap_or(0.0));
            let have = a.chain.as_ref().and_then(|c| c.fx.first()).map(|f| f.key.clone());
            if have.as_deref().unwrap_or("") != want {
                if let Some(a) = self.ag_nodes.get_mut(&id) {
                    let c = a.chain.as_mut().unwrap();
                    let old = Chain { fx: std::mem::take(&mut c.fx), grp: None };
                    self.fx_close_all(old, ugen, t);
                }
                if !want.is_empty() {
                    self.fx_add(&h, &want, Some(VST_FID.into()), mix, bypass, None, t);
                }
            }
            let a = &self.ag_nodes[&id];
            let (grp, sc) = (a.chain.as_ref().and_then(|c| c.grp), a.sc);
            let voices: Vec<(String, i32)> = if a.per_voice { a.voices.iter().map(|(v, x)| (v.clone(), x.0)).collect() } else { Vec::new() };
            let Some(f) = a.chain.as_ref().and_then(|c| c.fx.first()) else { continue };
            let (key, old) = (f.key.clone(), f.mirrors.clone());
            let mut keep = Vec::new();
            for m in old {
                if voices.iter().any(|v| v.0 == m.voice) {
                    keep.push(m);
                } else {
                    self.emit(t, fx::u_cmd(m.node, ugen, "/close", &[]));
                    self.later(t + 0.1, Job::Send(osc::msg("/n_free", &[Arg::I(m.node)])));
                    self.fx_dirty = true;
                }
            }
            for (v, bus) in voices {
                if keep.iter().any(|m| m.voice == v) {
                    continue;
                }
                let node = self.node();
                if let Some(g) = grp {
                    self.s_new(t, def, node, 1, g, &[("bus", bus as f64), ("sc", sc as f64), ("mix", mix),
                                                    ("bypass", bypass), ("mono", 0.0)]);
                    self.emit(t, fx::u_cmd(node, ugen, "/open", &[Arg::S(&key), Arg::I(0), Arg::I(0), Arg::I(0)]));
                    keep.push(fx::Mirror { voice: v, node, ready: false });
                    self.fx_dirty = true;
                }
            }
            keep.sort_by(|a, b| a.voice.cmp(&b.voice));
            if let Some(f) = self.ag_nodes.get_mut(&id).and_then(|a| a.chain.as_mut()).and_then(|c| c.fx.first_mut()) {
                f.mirrors = keep;
            }
        }
    }

    fn ag_build(&mut self, t: f64) {
        // 1. Knoten behalten / anlegen / entfernen (gleiche Kennung und gleicher Typ bleiben stehen)
        let want = self.ag_want.clone();
        let mut keep: HashMap<String, AgNode> = HashMap::new();
        for (id, ty, p) in &want {
            match self.ag_nodes.remove(id) {
                Some(mut prev) if &prev.ty == ty => {
                    (prev.plugin, prev.per_voice) = vst_want(p);
                    keep.insert(id.clone(), prev);
                }
                prev => {
                    if let Some(prev) = prev {
                        self.ag_free(prev, t);
                    }
                    let grp = self.node();
                    self.emit(t, osc::msg("/g_new", &[Arg::I(grp), Arg::I(1), Arg::I(G_AG)]));
                    let bus = self.alloc_bus();
                    let (plugin, per_voice) = vst_want(p);
                    let sc = if ty == "vst" { self.alloc_bus() } else { 0 };
                    let mut a = AgNode { ty: ty.clone(), grp, bus, synth: None, last: HashMap::new(), chain: None,
                                         voices: HashMap::new(), plugin, per_voice, sc };
                    if ty == "vst" {
                        for (k, d) in ag_keys(ty).unwrap() {
                            a.last.insert(k.to_string(), p.get(*k).and_then(Value::as_f64).unwrap_or(*d));
                        }
                    }
                    if ty == "fxchain" || ty == "vst" {
                        let g = self.node();
                        self.emit(t, osc::msg("/g_new", &[Arg::I(g), Arg::I(1), Arg::I(grp)]));
                        a.chain = Some(Chain { fx: Vec::new(), grp: Some(g) });
                    }
                    if let Some(def) = ag_def(ty) {
                        let mut ctl: Vec<(&str, f64)> = vec![("bus", bus as f64)];
                        for (k, d) in ag_keys(ty).unwrap() {
                            let v = p.get(*k).and_then(Value::as_f64).unwrap_or(*d);
                            a.last.insert(k.to_string(), v);
                            ctl.push((k, v));
                        }
                        let n = self.node();
                        self.s_new(t, def, n, 1, grp, &ctl);
                        a.synth = Some(n);
                    }
                    keep.insert(id.clone(), a);
                }
            }
        }
        for (_, a) in std::mem::take(&mut self.ag_nodes) {
            self.ag_free(a, t);
        }
        // 2. Reihenfolge: jeder Knoten nach allen, die in ihn speisen (Schleifen werden aufgebrochen)
        let mut ids: Vec<String> = keep.keys().cloned().collect();
        ids.sort();
        let mut seen = std::collections::HashSet::new();
        let mut order = Vec::new();
        fn visit(id: &str, links: &[(String, String)], keep: &HashMap<String, AgNode>,
                 seen: &mut std::collections::HashSet<String>, order: &mut Vec<String>) {
            if !seen.insert(id.to_string()) {
                return;
            }
            for (f, to) in links {
                if to == id && keep.contains_key(f) {
                    visit(f, links, keep, seen, order);
                }
            }
            order.push(id.to_string());
        }
        let feeds: Vec<(String, String)> = self.ag_links.iter().chain(&self.ag_sc).cloned().collect();
        for id in &ids {
            visit(id, &feeds, &keep, &mut seen, &mut order);
        }
        for id in &order {
            let g = keep[id].grp;
            self.emit(t, osc::msg("/g_tail", &[Arg::I(G_AG), Arg::I(g)]));
        }
        self.ag_nodes = keep;
        // 3. Was liegt auf jedem Ton-Ausgang? Ein Klang gibt seine Stimme ab; Knoten aus `PER_VOICE` reichen jede
        //    Stimme einzeln weiter (eigene Instanz je Klang), alle anderen mischen zu einer Summe.
        let links = self.ag_links.clone();
        let mut outs: HashMap<String, Vec<Stream>> = HashMap::new();
        for o in &self.objects {
            let mono = if o.stereo || !o.fx.fx.is_empty() { 0.0 } else { 1.0 };
            outs.insert(format!("obj:{}", o.id), vec![Stream { voice: Some(o.id.clone()), bus: o.bus, mono }]);
        }
        for id in &order {
            let ins: Vec<Stream> = links.iter().filter(|l| &l.1 == id)
                .flat_map(|l| outs.get(&l.0).cloned().unwrap_or_default()).collect();
            let (ty, grp, bus, by_voice) = { let a = &self.ag_nodes[id]; (a.ty.clone(), a.grp, a.bus, a.by_voice()) };
            let mut out = Vec::new();
            let mut want: Vec<String> = Vec::new();
            if by_voice {
                want = ins.iter().filter_map(|s| s.voice.clone()).collect();
                want.sort();
                want.dedup();
                if ins.iter().any(|s| s.voice.is_none()) {
                    out.push(Stream { voice: None, bus, mono: 0.0 });
                }
            } else {
                out.push(Stream { voice: None, bus, mono: 0.0 });
            }
            let have: Vec<String> = self.ag_nodes[id].voices.keys().cloned().collect();
            for v in have {
                if !want.contains(&v) {
                    let (b, n) = self.ag_nodes.get_mut(id).unwrap().voices.remove(&v).unwrap();
                    if n != 0 {
                        self.later(t + 0.1, Job::Send(osc::msg("/n_free", &[Arg::I(n)])));
                    }
                    self.later(t + 0.1, Job::FreeBus(b));
                }
            }
            for v in want {
                let b = match self.ag_nodes[id].voices.get(&v) {
                    Some(x) => x.0,
                    None if ty == "vst" => {
                        // nur der Bus; die Plugin-Instanz dazu legt `vst_sync` an
                        let b = self.alloc_bus();
                        self.ag_nodes.get_mut(id).unwrap().voices.insert(v.clone(), (b, 0));
                        b
                    }
                    None => {
                        let b = self.alloc_bus();
                        let n = self.node();
                        let mut ctl: Vec<(String, f64)> = vec![("bus".into(), b as f64)];
                        ctl.extend(self.ag_nodes[id].last.iter().map(|(k, x)| (k.clone(), *x)));
                        let ctl: Vec<(&str, f64)> = ctl.iter().map(|(k, x)| (k.as_str(), *x)).collect();
                        self.s_new(t, ag_def(&ty).unwrap(), n, 1, grp, &ctl);
                        self.ag_nodes.get_mut(id).unwrap().voices.insert(v.clone(), (b, n));
                        b
                    }
                };
                out.push(Stream { voice: Some(v), bus: b, mono: 0.0 });
            }
            outs.insert(id.clone(), out);
        }
        // 4. Klänge, deren Ton verbunden ist (ab- oder eingehend), werden nur noch aus dem Graphen verräumlicht:
        //    sie lesen ihren Eingangs-Bus. Ohne Ton-Verbindung spielt ein Klang wie immer direkt.
        for i in 0..self.objects.len() {
            let target = format!("obj:{}", self.objects[i].id);
            let need = links.iter().any(|l| l.0 == target)
                || (self.objects[i].kind != Kind::Mic && links.iter().any(|l| l.1 == target));
            let has = self.objects[i].ag_in;
            if need && has.is_none() {
                let b = self.alloc_bus();
                self.objects[i].ag_in = Some(b);
                self.make_spat(i, 0.05, t);
                self.update_obj(i, t);
            } else if !need {
                if let Some(b) = has {
                    self.objects[i].ag_in = None;
                    self.make_spat(i, 0.05, t);
                    self.update_obj(i, t);
                    self.later(t + 0.3, Job::FreeBus(b));
                }
            }
        }
        // 5. Verbindungen neu (kurz überblendet)
        for p in std::mem::take(&mut self.ag_patches) {
            self.set(t, p, &[("gate", 0.0)]);
        }
        let mut lost = false;
        for (from, to) in links {
            for s in outs.get(&from).cloned().unwrap_or_default() {
                let (dst, def, grp, act) = if let Some(id) = to.strip_prefix("obj:") {
                    (self.idx(id).and_then(|i| self.objects[i].ag_in), "agPatch", G_AGOUT, 1)
                } else if to == "stage" {
                    // „Bühne“: jede Stimme an die Stelle ihres Klangs; eine Summe hat keine Position
                    match &s.voice {
                        Some(v) => (self.idx(v).and_then(|i| self.objects[i].ag_in), "agPatch", G_AGOUT, 1),
                        None => {
                            lost = true;
                            (None, "", 0, 0)
                        }
                    }
                } else if to == "room" {
                    (Some(self.rev_bus), "agPatchMono", G_AGOUT, 1)
                } else if to == "out" {
                    (Some(self.diff_bus), "agPatch", G_AGOUT, 1)
                } else {
                    match self.ag_nodes.get(&to) {
                        Some(a) => {
                            let bus = match &s.voice {
                                Some(v) if a.by_voice() => a.voices.get(v).map(|x| x.0),
                                _ => Some(a.bus),
                            };
                            (bus, "agPatch", a.grp, 0)
                        }
                        None => (None, "", 0, 0),
                    }
                };
                if let Some(db) = dst {
                    let n = self.node();
                    self.s_new(t, def, n, act, grp, &[("in", s.bus as f64), ("out", db as f64), ("mono", s.mono)]);
                    self.ag_patches.push(n);
                }
            }
        }
        // Sidechain: alles, was hineingeht, als Summe auf den Sidechain-Bus des Plugin-Knotens (vor dessen Plugin)
        for (from, to) in self.ag_sc.clone() {
            let Some((db, grp)) = self.ag_nodes.get(&to).filter(|a| a.ty == "vst").map(|a| (a.sc, a.grp)) else { continue };
            for s in outs.get(&from).cloned().unwrap_or_default() {
                let n = self.node();
                self.s_new(t, "agPatch", n, 0, grp, &[("in", s.bus as f64), ("out", db as f64), ("mono", s.mono)]);
                self.ag_patches.push(n);
            }
        }
        if lost {
            self.warn("Graph: eine Summe (Hall, Echo, Effekte) hat keine Position – an „Bühne“ kommen nur Klänge an. \
                       Summe in „Lautsprecher diffus“, den Raumhall oder den Ton-Eingang eines Klangs leiten.".into());
        }
    }

    /// Ältere Szenen (Graph ohne `"v": 2`): dort spielte ein Klang trotz abgehender Ton-Verbindung weiter direkt.
    /// Damit sie gleich klingen, bekommt jeder solche Klang eine Verbindung zur „Bühne“.
    fn graph_migrate(doc: &mut Value) {
        if !doc.is_object() || doc["v"].as_i64().unwrap_or(1) >= 2 {
            return;
        }
        let snd: Vec<(String, String)> = doc["links"].as_array().map(|a| a.iter()
            .filter(|l| l["to"][1].as_str() == Some("snd"))
            .filter_map(|l| Some((l["from"][0].as_str()?.to_string(), l["to"][0].as_str()?.to_string())))
            .collect()).unwrap_or_default();
        let mut add: Vec<String> = snd.iter().map(|l| l.0.clone())
            .filter(|f| f.starts_with("obj:") && !snd.iter().any(|l| &l.1 == f)).collect();
        add.sort();
        add.dedup();
        if let Some(links) = doc["links"].as_array_mut() {
            for f in add {
                links.push(json!({"from": [f, "snd"], "to": ["stage", "snd"]}));
            }
        }
        doc["v"] = json!(2);
    }

    fn ag_free(&mut self, a: AgNode, t: f64) {
        if let Some(c) = &a.chain {
            let ugen = self.vst_index.get(if a.ty == "vst" { self.sc_def() } else { "fxVst" }).copied().unwrap_or(0);
            self.fx_close_all(c.clone(), ugen, t);
        }
        if a.ty == "vst" {
            self.later(t + 0.1, Job::FreeBus(a.sc));
        }
        // erst nach dem Ausblenden der Verbindungen freigeben
        self.later(t + 0.1, Job::Send(osc::msg("/n_free", &[Arg::I(a.grp)])));
        self.later(t + 0.1, Job::FreeBus(a.bus));
        for (_, (b, _)) in a.voices {
            self.later(t + 0.1, Job::FreeBus(b));
        }
    }

    // ------------------------------------------------------------ Szenen
    /// Zustand als Daten (Szenen-Datei, automatische Sicherung)
    pub fn scene_data(&self, with_mics: bool) -> Value {
        self.scene_data_in(with_mics, self.preset_dir.as_deref())
    }

    fn scene_data_in(&self, with_mics: bool, fx_dir: Option<&str>) -> Value {
        let mut objs: Vec<Value> = self
            .objects
            .iter()
            // Dateien setzt die Cue-Liste selbst wieder an, sie weiß die Stelle
            .filter(|o| o.smode != "file" && (with_mics || (o.kind != Kind::Mic && !is_cue(&o.id))))
            .map(|o| {
                let mut d = json!({
                    "id": o.id, "src": o.src_def, "kind": if o.kind == Kind::Mic { "mic" } else { "atmos" },
                    "x": o.pos.x, "y": o.pos.y, "gain": o.gain_db, "density": o.density, "width": o.width, "rev": o.rev,
                    "lpf": o.lpf, "hpf": o.hpf, "pitch": o.pitch, "lfe": o.lfe, "mute": o.mute, "doppler": o.doppler
                });
                if let Some(c) = o.mic_ch {
                    d["ch"] = json!(c);
                }
                if let Some(lc) = &o.loco {
                    d["loco"] = lc.to_json();
                }
                if let Some(b) = &o.bigben {
                    d["bigben"] = b.to_json(); // getrennte Glocken sind eigene Einträge
                }
                if !o.fx.fx.is_empty() {
                    d["fx"] = o.fx.data(&format!("obj:{}", o.id), fx_dir);
                }
                d
            })
            .collect();
        objs.sort_by(|a, b| a["id"].as_str().cmp(&b["id"].as_str()));
        let mut rp = Map::new();
        for (i, k) in ROOM_KEYS.iter().enumerate() {
            rp.insert(k.0.into(), json!(self.room_cur.v[i]));
        }
        let mut ag_fx = Map::new();
        for (id, a) in &self.ag_nodes {
            if let Some(c) = a.chain.as_ref().filter(|c| !c.fx.is_empty()) {
                ag_fx.insert(id.clone(), c.data(&format!("ag:{id}"), fx_dir));
            }
        }
        // Stand des Graphen: ab Fassung 2 spielt ein Klang mit verbundenem Ton nur noch über den Graphen
        let mut graph = self.graph.doc().clone();
        if graph.is_object() {
            graph["v"] = json!(2);
        }
        json!({"room": self.room_name, "roomParams": rp,
               "roomFx": self.room_fx.data("room", fx_dir),
               "graph": graph, "agFx": ag_fx, "objects": objs})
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
        let room = std::mem::take(&mut self.room_fx);
        if !room.fx.is_empty() {
            let ugen = self.vst_ugen(&Holder::Room);
            self.fx_close_all(room, ugen, t);
        }
        if let Some(rf) = j.get("roomFx") {
            self.fx_restore(&Holder::Room, rf, t);
        }
        let mut gdoc = j.get("graph").cloned();
        if let Some(d) = gdoc.as_mut() {
            Self::graph_migrate(d);
        }
        self.graph.set(gdoc, ""); // Ton-Graph folgt in ag_update, wenn die Objekte stehen
        self.ag_fx_pending = Some(j.get("agFx").cloned().unwrap_or(Value::Null));
        let mut bells: Vec<(String, Value)> = Vec::new();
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
            let y = self.objects[i].pos.y;
            if let (Some(lc), Some(ld)) = (self.objects[i].loco.as_mut(), d.get("loco")) {
                lc.restore(ld, y);
            }
            if let Some(bd) = d.get("bigben") {
                bells.push((id.clone(), bd.clone()));
            }
            if let Some(fd) = d.get("fx") {
                self.fx_restore(&Holder::Obj(id.clone()), fd, t);
            }
            self.update_obj(i, t);
        }
        // Big Ben erst, wenn auch seine Glocken-Objekte da sind
        for (id, bd) in bells {
            let Some(i) = self.idx(&id) else { continue };
            if self.objects[i].bigben.is_none() {
                continue;
            }
            let muffle = num(&bd, "muffle", 0.0);
            let node = self.objects[i].src;
            {
                let b = self.objects[i].bigben.as_mut().unwrap();
                b.muffle = muffle;
                b.tempo = num(&bd, "tempo", 1.0);
            }
            self.set(t, node, &[("muffle", muffle)]);
            if let Some(m) = bd.get("mode").and_then(Value::as_str) {
                self.bb_set_mode(i, Mode::parse(m), t);
            }
            let ps: Vec<String> = bd.get("parts").and_then(Value::as_array)
                .map(|a| a.iter().filter_map(Value::as_str).map(String::from).collect()).unwrap_or_default();
            if ps.len() == 5 {
                self.objects[i].bigben.as_mut().unwrap().parts = Some(ps);
                self.bb_route(i, t);
                if let Some(ot) = bd.get("orbit") {
                    self.bb_orbit(i, num(ot, "on", 0.0) > 0.0, Some(num(ot, "r", 8.0)), Some(num(ot, "v", 20.0)), t);
                }
            }
        }
        Ok(())
    }

    // ------------------------------------------------------------ Sicherung (aus show.scd)
    /// Ordner, in den scsynth die Presets der automatischen Sicherung schreibt
    pub fn set_state_fx_dir(&mut self, dir: Option<&str>) {
        self.state_fx_dir = dir.map(String::from);
    }

    /// Ganzer Zustand für die automatische Sicherung: Szene mit Mikroports, Master, Lautsprecher-Trim/Stumm.
    /// Geänderte Plugin-Presets lässt sie dabei in den Sicherungs-Ordner schreiben.
    pub fn autosave_data(&mut self, t: f64) -> Value {
        let dir = self.state_fx_dir.clone();
        if let Some(d) = &dir {
            self.write_presets_to(d, false, t);
        }
        let mut d = self.scene_data_in(true, dir.as_deref());
        d["scene"] = json!(self.current_scene);
        d["master"] = json!(self.master_db);
        d["spk"] = Value::Array((0..self.layout.n())
            .map(|i| json!({"n": self.layout.speakers[i].name, "trim": self.spk_trim[i], "mute": self.spk_mute[i]}))
            .collect());
        d
    }

    /// Sicherung einspielen. Lautsprecher-Trim/Stumm immer; Objekte, Szene und Master nur mit `full`
    /// (Neustart im laufenden Betrieb).
    pub fn restore(&mut self, json: &str, full: bool, t: f64) -> Result<(), String> {
        let j: Value = serde_json::from_str(json).map_err(|e| e.to_string())?;
        for d in j.get("spk").and_then(Value::as_array).cloned().unwrap_or_default() {
            let Some(i) = self.layout.speakers.iter().position(|s| Some(s.name.as_str()) == d["n"].as_str()) else {
                continue;
            };
            let num = |v: &Value| v.as_f64().or_else(|| v.as_str().and_then(|s| s.parse().ok())).unwrap_or(0.0);
            self.spk_trim[i] = num(&d["trim"]).clamp(-40.0, 12.0);
            self.spk_mute[i] = d["mute"].as_bool().unwrap_or(d["mute"].as_str() == Some("true"));
        }
        self.spk_apply(t);
        if full {
            self.master_db = j.get("master").and_then(Value::as_f64).unwrap_or(0.0);
            self.set(t, N_MASTER, &[("gain", self.master_amp())]);
            self.apply_scene(json, 1.5, t)?;
            self.current_scene = j.get("scene").and_then(Value::as_str).map(String::from);
            self.ag_update(t);
        }
        Ok(())
    }

    /// Name der geladenen Szene setzen (nach dem Speichern unter neuem Namen)
    pub fn set_current_scene(&mut self, name: Option<&str>) {
        self.current_scene = name.map(String::from);
    }

    /// Namen der Hall-Presets, sortiert
    pub fn room_names(&self) -> Vec<String> {
        let mut v: Vec<String> = self.rooms.iter().map(|r| r.0.clone()).collect();
        v.sort();
        v
    }

    /// Aktueller Hall für die Bedienplätze: `{"name": …, "p": {t60, size, damp, pre, amp}}`
    pub fn room_json(&self) -> Value {
        let p: Map<String, Value> = ROOM_KEYS.iter().enumerate().map(|(i, k)| (k.0.to_string(), json!(self.room_cur.v[i]))).collect();
        json!({"name": self.room_name, "p": p})
    }

    /// Aktuelle Hall-Werte als Preset `name` ablegen; zurück kommen alle Presets für rooms.json
    pub fn save_room(&mut self, name: &str) -> Value {
        let cur = self.room_cur;
        match self.rooms.iter_mut().find(|(n, _)| n == name) {
            Some(e) => e.1 = cur,
            None => self.rooms.push((name.to_string(), cur)),
        }
        self.room_name = name.to_string();
        let all: Map<String, Value> = self.rooms.iter().map(|(n, r)| {
            let p: Map<String, Value> = ROOM_KEYS.iter().enumerate().map(|(i, k)| (k.0.to_string(), json!(r.v[i]))).collect();
            (n.clone(), Value::Object(p))
        }).collect();
        Value::Object(all)
    }

    /// stumm? None = gibt es nicht
    pub fn muted(&self, id: &str) -> Option<bool> {
        self.idx(id).map(|i| self.objects[i].mute)
    }

    pub fn has_obj(&self, id: &str) -> bool {
        self.idx(id).is_some()
    }

    /// Kennungen aller Objekte außer Mikroports, sortiert (Reihenfolge der MIDI-Fader)
    pub fn atmos_ids(&self) -> Vec<String> {
        let mut v: Vec<String> = self.objects.iter().filter(|o| o.kind != Kind::Mic).map(|o| o.id.clone()).collect();
        v.sort();
        v
    }

    // ------------------------------------------------------------ Mitschnitt (aus show.scd)
    /// Ordner für Mitschnitte; die Dateien schreibt scsynth selbst
    pub fn set_rec_dir(&mut self, dir: Option<&str>) {
        self.rec_dir = dir.map(String::from);
    }

    /// Bit 0 = Mitschnitt aller Lautsprecher läuft, Bit 1 = Mitschnitt der Kopfhörer-Vorschau
    pub fn rec_state(&self) -> i32 {
        self.rec_node[0].is_some() as i32 + 2 * self.rec_node[1].is_some() as i32
    }

    /// `k` 0 = alle Lautsprecherkanäle, 1 = Kopfhörer-Vorschau (Stereo). `stamp`: Namensteil der Datei, sonst die Uhrzeit.
    fn rec_cmd(&mut self, k: usize, on: bool, stamp: &str, t: f64) {
        if !on {
            if let Some(node) = self.rec_node[k].take() {
                let buf = self.rec_buf[k].take().unwrap();
                // DiskOut schreibt beim Freigeben den Rest; erst danach die Datei schließen
                self.emit(t, osc::msg("/n_free", &[Arg::I(node)]));
                self.later(t + 0.5, Job::Send(osc::msg("/b_close", &[Arg::I(buf)])));
                self.later(t + 1.0, Job::Send(osc::msg("/b_free", &[Arg::I(buf)])));
            }
            return;
        }
        if self.rec_node[k].is_some() {
            return;
        }
        let Some(dir) = self.rec_dir.clone() else { return self.warn("Mitschnitt gibt es nur am Show-Rechner".into()) };
        self.rec_count += 1;
        let ok = !stamp.is_empty() && stamp.chars().all(|c| c.is_ascii_alphanumeric() || c == '_' || c == '-');
        let stamp = if ok {
            stamp.to_string()
        } else if let Some((day, at)) = self.wall {
            let s = (day + (t - at)).rem_euclid(86400.0) as u32;
            format!("{:02}{:02}{:02}_{}", s / 3600, s / 60 % 60, s % 60, self.rec_count)
        } else {
            format!("{:03}", self.rec_count)
        };
        let (name, def, bus, chans) = if k == 0 {
            ("mitschnitt", "recSpk", self.cfg.spk_bus, self.layout.n() as i32)
        } else {
            ("binaural", "recBin", self.cfg.mon_bus, 2)
        };
        let path = format!("{}/{name}_{stamp}.wav", dir.trim_end_matches('/'));
        // jedes Mal ein neuer Puffer: der vorige wird nach dem Stoppen noch geschlossen
        let buf = self.next_buf;
        self.next_buf += 1;
        self.rec_buf[k] = Some(buf);
        let node = self.node();
        self.rec_node[k] = Some(node);
        self.emit(t, osc::msg("/b_alloc", &[Arg::I(buf), Arg::I(65536), Arg::I(chans)]));
        // offen lassen: DiskOut schreibt fortlaufend weiter
        self.emit(t, osc::msg("/b_write", &[Arg::I(buf), Arg::S(&path), Arg::S("wav"), Arg::S("int24"), Arg::I(0),
                                             Arg::I(0), Arg::I(1)]));
        // hinter allem anderen (Ende der Wurzelgruppe), sobald der Puffer steht
        let m = osc::msg("/s_new", &[Arg::S(def), Arg::I(node), Arg::I(1), Arg::I(0), Arg::S("in"), Arg::F(bus as f32),
                                     Arg::S("buf"), Arg::F(buf as f32)]);
        self.later(t + 0.2, Job::Send(m));
        self.logs.push(("info".into(), format!("Mitschnitt → {path}")));
    }

    pub fn load_scene(&mut self, name: &str, fade: f64, t: f64) {
        let Some(json) = self.scenes.get(name).cloned() else { return self.warn(format!("unbekannte Szene {name}")) };
        let ids: Vec<String> = 
            self.objects.iter().filter(|o| o.kind != Kind::Mic && !is_cue(&o.id)).map(|o| o.id.clone()).collect();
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
        self.command_inner(addr, args, now);
        self.ag_update(now);
    }

    fn command_inner(&mut self, addr: &str, args: &[Val], now: f64) {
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
            ["obj", id, "fx"] => self.fx_cmd(Holder::Obj(id.to_string()), args, now),
            ["room", "fx"] => self.fx_cmd(Holder::Room, args, now),
            ["ag", id, "fx"] => self.fx_cmd(Holder::Ag(id.to_string()), args, now),
            ["vst", "scan"] => self.vst_scan(now),
            ["obj", id, "loco"] => self.loco_cmd(id, &text(0), num(1).unwrap_or(0.0)),
            ["obj", id, "bigben"] => self.bigben_cmd(id, args, now),
            ["obj", id, what @ ("gain" | "gainby" | "duck")] if *what != "gain" || args.len() > 2 => {
                if let Some(i) = self.idx(id) {
                    self.ramp(i, what, num(0).unwrap_or(0.0), num(1).unwrap_or(0.3), &text(2), now);
                }
            }
            ["obj", id, "levels"] => {
                if let (Some(i), Ok(v)) = (self.idx(id), serde_json::from_str::<Value>(&text(0))) {
                    self.objects[i].levels = v.is_object().then_some(v);
                    self.update_obj(i, now);
                }
            }
            ["obj", id, cmd] => self.obj_cmd(id, cmd, &nums, now),
            ["cue", "play"] => self.cue_play(&text(0), &text(1), now),
            ["cue", "seg"] => self.cue_seg(&text(0), num(1).unwrap_or(0.0), num(2).unwrap_or(-1.0), now),
            ["cue", "env"] => self.cue_set(&text(0), &[("eTime", num(2).unwrap_or(0.0)), ("env", num(1).unwrap_or(0.0))], now),
            ["cue", "rate"] => self.cue_set(&text(0), &[("rate", num(1).unwrap_or(1.0))], now),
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
            // /mic/<n>/strip <JSON>: Kanalzug aus dem Soundcheck (voice.rs), gilt auch für später eingeschaltete Mikroports
            ["mic", n, "strip"] => {
                let Ok(v) = serde_json::from_str::<Value>(&text(0)) else { return self.warn("Kanalzug nicht lesbar".into()) };
                self.strips.insert(n.to_string(), Strip::from_json(&v));
                if let Some(i) = self.idx(&format!("mic{n}")).filter(|i| self.objects[*i].src_def == "src_mic") {
                    let node = self.objects[i].src;
                    self.set_strip(n, node, now);
                }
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
                self.set(now, N_MASTER, &[("gain", self.master_amp())]);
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
            ["rec", cmd @ ("start" | "stop")] => {
                // /rec/start [bin] [Namensteil] · /rec/stop [bin]
                let bin = text(0) == "bin";
                self.rec_cmd(bin as usize, *cmd == "start", &text(if bin { 1 } else { 0 }), now)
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
                           "pitch": o.pitch, "lfe": o.lfe, "mode": o.smode, "doppler": o.doppler, "duck": round(o.duck),
                           "loco": o.loco.as_ref().map(|lc| { let mut j = lc.to_json(); j["samples"] = json!(self.loco_files.len()); j }),
                           "bigben": o.bigben.as_ref().map(|b| json!({"anlass": b.anlass, "h": b.h, "m": b.m,
                               "muffle": b.muffle, "tempo": b.tempo, "running": b.running, "clock": b.clock_text(self.now),
                               "mode": b.mode.name(), "samples": !self.bb_files.is_empty(), "split": b.parts.is_some(),
                               "orbit": {"on": b.orbit.on, "r": b.orbit.r, "v": b.orbit.v}}))})
                })
                .collect()
        };
        let spk: Vec<Value> = (0..self.layout.n())
            .map(|i| json!({"name": self.layout.speakers[i].name, "trim": self.spk_trim[i], "mute": self.spk_mute[i],
                            "test": self.spk_test[i]}))
            .collect();
        json!({"scene": self.current_scene, "room": self.room_name, "master": self.master_db, "monitor": self.mon_db,
               "monPos": [self.mon_pos.x, self.mon_pos.y], "rec": self.rec_state(), "tl": self.graph.tl_json(), "objects": objs,
               "anlaesse": ANLAESSE.iter().map(|a| json!([a.0, a.1, a.2, a.3])).collect::<Vec<_>>(), "speakers": spk})
        .to_string()
    }
}
