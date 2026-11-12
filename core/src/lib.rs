//! Kern der Machbarkeitsprobe: Szene rein, zeitgestempelte scsynth-Befehle raus.
//! Kennt weder Uhr noch Netz noch Dateien – deshalb läuft derselbe Code nativ und als WebAssembly.
//! Alle Rechenfunktionen kommen aus `libm`, damit beide Fassungen bitgleich rechnen.

pub mod osc;
pub mod show;
use osc::Arg::{F, I, S};
use serde::Deserialize;

#[derive(Deserialize, Clone)]
pub struct Room {
    pub mix: f64,
    pub size: f64,
    pub damp: f64,
}

#[derive(Deserialize, Clone)]
pub struct Obj {
    pub id: String,
    pub src: String,
    pub files: u32,
    pub mode: String,
    pub x: f64,
    pub y: f64,
    pub gain: f64,
    #[serde(default)]
    pub radius: f64,
    #[serde(default)]
    pub density: f64,
}

#[derive(Deserialize, Clone)]
pub struct Scene {
    pub name: String,
    pub seed: u64,
    pub room: Room,
    pub objects: Vec<Obj>,
}

pub struct Event {
    /// Sekunden ab Szenenstart
    pub t: f64,
    pub msg: Vec<u8>,
}

pub struct SampleRef {
    pub buf: i32,
    pub src: String,
    pub index: u32,
}

struct ObjState {
    first_buf: i32,
    node: i32,
    next_t: f64,
}

pub struct Core {
    scene: Scene,
    rng: u64,
    next_node: i32,
    state: Vec<ObjState>,
}

const ROOM_NODE: i32 = 1000;
/// Einzeltöne je Sekunde bei Dichte 1
const MAX_RATE: f64 = 1.6;

struct Spatial {
    amp: f32,
    pan: f32,
    lpf: f32,
    rev: f32,
}

/// Distanzmodell (vereinfacht aus engine.scd): Pegel ~1/r, Luft-Tiefpass, Hall-Anteil wächst mit Entfernung.
fn spatial(x: f64, y: f64, gain_db: f64) -> Spatial {
    let dist = libm::hypot(x, y).max(0.5);
    let amp = libm::pow(10.0, gain_db / 20.0) * (4.0 / dist).min(1.0);
    Spatial {
        amp: amp as f32,
        pan: (x / dist).clamp(-1.0, 1.0) as f32,
        lpf: (20000.0 / (1.0 + dist / 15.0)).clamp(800.0, 20000.0) as f32,
        rev: (dist / 40.0).clamp(0.05, 0.6) as f32,
    }
}

impl Core {
    pub fn new(json: &str) -> Result<Core, String> {
        let scene: Scene = serde_json::from_str(json).map_err(|e| e.to_string())?;
        let mut buf = 0;
        let mut state = Vec::new();
        for o in &scene.objects {
            if o.files == 0 {
                return Err(format!("Objekt {} hat keine Dateien", o.id));
            }
            state.push(ObjState { first_buf: buf, node: -1, next_t: 0.0 });
            buf += o.files as i32;
        }
        let rng = scene.seed.wrapping_mul(0x9E3779B97F4A7C15) | 1;
        Ok(Core { scene, rng, next_node: 2000, state })
    }

    /// Welche Klangdateien der Wirt in welche Puffer laden muss.
    pub fn samples(&self) -> Vec<SampleRef> {
        let mut v = Vec::new();
        for (o, s) in self.scene.objects.iter().zip(&self.state) {
            for i in 0..o.files {
                v.push(SampleRef { buf: s.first_buf + i as i32, src: o.src.clone(), index: i + 1 });
            }
        }
        v
    }

    fn rand(&mut self) -> f64 {
        // xorshift64*
        let mut x = self.rng;
        x ^= x >> 12;
        x ^= x << 25;
        x ^= x >> 27;
        self.rng = x;
        (x.wrapping_mul(0x2545F4914F6CDD1D) >> 11) as f64 / 9007199254740992.0
    }

    fn gap(&mut self, density: f64) -> f64 {
        let u = self.rand();
        0.12 - libm::log(1.0 - u) / (density * MAX_RATE)
    }

    /// Szene starten: Hall und Dauerklänge.
    pub fn start(&mut self) -> Vec<Event> {
        let r = self.scene.room.clone();
        let mut ev = vec![Event {
            t: 0.0,
            msg: osc::msg(
                "/s_new",
                &[S("pr_room"), I(ROOM_NODE), I(1), I(0), S("mix"), F(r.mix as f32), S("size"), F(r.size as f32),
                  S("damp"), F(r.damp as f32)],
            ),
        }];
        for i in 0..self.scene.objects.len() {
            let o = self.scene.objects[i].clone();
            if o.mode == "loop" {
                let node = self.next_node;
                self.next_node += 1;
                self.state[i].node = node;
                let sp = spatial(o.x, o.y, o.gain);
                ev.push(Event {
                    t: 0.0,
                    msg: osc::msg(
                        "/s_new",
                        &[S("pr_loop"), I(node), I(0), I(0), S("buf"), I(self.state[i].first_buf), S("amp"), F(sp.amp),
                          S("pan"), F(sp.pan), S("lpf"), F(sp.lpf), S("rev"), F(sp.rev)],
                    ),
                });
            } else if o.density > 0.0 {
                self.state[i].next_t = self.gap(o.density);
            }
        }
        ev
    }

    /// Alle Ereignisse bis zum Zeitpunkt `until` (Sekunden ab Start) erzeugen.
    pub fn advance(&mut self, until: f64) -> Vec<Event> {
        let mut ev = Vec::new();
        for i in 0..self.scene.objects.len() {
            let o = self.scene.objects[i].clone();
            if o.mode != "scatter" {
                continue;
            }
            if o.density <= 0.0 {
                self.state[i].next_t = until;
                continue;
            }
            while self.state[i].next_t < until {
                let t = self.state[i].next_t;
                let ang = self.rand() * core::f64::consts::TAU;
                let rad = o.radius * libm::sqrt(self.rand());
                let x = o.x + rad * libm::cos(ang);
                let y = o.y + rad * libm::sin(ang);
                let file = (self.rand() * o.files as f64) as i32;
                let rate = 0.9 + 0.2 * self.rand();
                let jitter = -6.0 * self.rand();
                let sp = spatial(x, y, o.gain + jitter);
                let node = self.next_node;
                self.next_node += 1;
                ev.push(Event {
                    t,
                    msg: osc::msg(
                        "/s_new",
                        &[S("pr_shot"), I(node), I(0), I(0), S("buf"), I(self.state[i].first_buf + file), S("amp"),
                          F(sp.amp), S("pan"), F(sp.pan), S("lpf"), F(sp.lpf), S("rev"), F(sp.rev), S("rate"),
                          F(rate as f32)],
                    ),
                });
                self.state[i].next_t = t + self.gap(o.density);
            }
        }
        ev.sort_by(|a, b| a.t.total_cmp(&b.t));
        ev
    }

    /// Regler live stellen. `id` ist ein Objekt oder "room"; `now` = Sekunden ab Start.
    pub fn set(&mut self, id: &str, param: &str, value: f64, now: f64) -> Vec<Event> {
        if id == "room" {
            match param {
                "mix" => self.scene.room.mix = value,
                "size" => self.scene.room.size = value,
                "damp" => self.scene.room.damp = value,
                _ => return vec![],
            }
            return vec![Event { t: now, msg: osc::msg("/n_set", &[I(ROOM_NODE), S(param), F(value as f32)]) }];
        }
        let Some(i) = self.scene.objects.iter().position(|o| o.id == id) else { return vec![] };
        {
            let o = &mut self.scene.objects[i];
            match param {
                "x" => o.x = value,
                "y" => o.y = value,
                "gain" => o.gain = value,
                "radius" => o.radius = value,
                "density" => o.density = value,
                _ => return vec![],
            }
        }
        let o = self.scene.objects[i].clone();
        if param == "density" && o.density > 0.0 {
            // sofort wirksam: nächsten Einsatz neu würfeln
            self.state[i].next_t = now + self.gap(o.density);
        }
        if o.mode == "loop" && self.state[i].node >= 0 {
            let sp = spatial(o.x, o.y, o.gain);
            return vec![Event {
                t: now,
                msg: osc::msg(
                    "/n_set",
                    &[I(self.state[i].node), S("amp"), F(sp.amp), S("pan"), F(sp.pan), S("lpf"), F(sp.lpf), S("rev"),
                      F(sp.rev)],
                ),
            }];
        }
        vec![]
    }
}

/// Ereignisse flach verpacken: je Ereignis [f64 LE Zeit][u32 LE Länge][OSC-Nachricht].
pub fn pack(ev: &[Event]) -> Vec<u8> {
    let mut v = Vec::new();
    for e in ev {
        v.extend_from_slice(&e.t.to_le_bytes());
        v.extend_from_slice(&(e.msg.len() as u32).to_le_bytes());
        v.extend_from_slice(&e.msg);
    }
    v
}

/// FNV-1a, zum Vergleich nativ gegen WebAssembly.
pub fn fnv(data: &[u8]) -> u64 {
    let mut h: u64 = 0xcbf29ce484222325;
    for b in data {
        h ^= *b as u64;
        h = h.wrapping_mul(0x100000001b3);
    }
    h
}

/// Prüfsumme über Start + alle Ereignisse der ersten `secs` Sekunden einer Szene.
pub fn fingerprint(json: &str, secs: f64) -> Result<String, String> {
    let mut c = Core::new(json)?;
    let mut all = pack(&c.start());
    let mut t = 0.0;
    while t < secs {
        t += 0.25;
        all.extend(pack(&c.advance(t)));
    }
    Ok(format!("{:016x}", fnv(&all)))
}

#[cfg(feature = "wasm")]
mod web {
    use super::*;
    use wasm_bindgen::prelude::*;

    #[wasm_bindgen]
    pub struct WCore(Core);

    #[wasm_bindgen]
    impl WCore {
        #[wasm_bindgen(constructor)]
        pub fn new(json: &str) -> Result<WCore, JsError> {
            Core::new(json).map(WCore).map_err(|e| JsError::new(&e))
        }
        /// JSON-Liste [{buf, src, index}]
        pub fn samples(&self) -> String {
            let v: Vec<String> = self
                .0
                .samples()
                .iter()
                .map(|s| format!("{{\"buf\":{},\"src\":\"{}\",\"index\":{}}}", s.buf, s.src, s.index))
                .collect();
            format!("[{}]", v.join(","))
        }
        pub fn start(&mut self) -> Vec<u8> {
            pack(&self.0.start())
        }
        pub fn advance(&mut self, until: f64) -> Vec<u8> {
            pack(&self.0.advance(until))
        }
        pub fn set(&mut self, id: &str, param: &str, value: f64, now: f64) -> Vec<u8> {
            pack(&self.0.set(id, param, value, now))
        }
    }

    #[wasm_bindgen]
    pub fn bundle(time: f64, msg: &[u8]) -> Vec<u8> {
        osc::bundle(time, &[msg])
    }

    #[wasm_bindgen]
    pub fn fingerprint(json: &str, secs: f64) -> Result<String, JsError> {
        super::fingerprint(json, secs).map_err(|e| JsError::new(&e))
    }
}
