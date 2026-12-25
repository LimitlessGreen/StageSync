//! Gemeinsamer Kern: Cue-Maschine (`show`), Klang-Ebene (`stage`) mit Steuergraph (`graph`), beides zusammen (`desk`).
//! Kennt weder Uhr noch Netz noch Dateien – deshalb läuft derselbe Code nativ und als WebAssembly.
//! Alle Rechenfunktionen kommen aus `libm`, damit beide Fassungen bitgleich rechnen.

pub mod catalog;
pub mod desk;
pub mod fx;
pub mod graph;
pub mod osc;
pub mod player;
pub mod props;
pub mod seq;
pub mod show;
pub mod stage;
pub mod video;
pub mod voice;

/// scsynth-Befehl mit Zeitpunkt (Sekunden auf der Uhr des Wirts)
pub struct Event {
    pub t: f64,
    pub msg: Vec<u8>,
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

/// Prüfsumme über alle Ereignisse der ersten `secs` Sekunden einer Szene (Schrittweite 50 ms).
pub fn fingerprint(layout: &str, library: &str, scene: &str, secs: f64) -> Result<String, String> {
    let cfg = stage::Config { spk_bus: 0, mon_bus: 22, first_private: 36 };
    let mut st = stage::Stage::new(stage::Layout::parse(layout)?, cfg, 1872);
    st.set_library(library)?;
    st.start(0.0);
    st.apply_scene(scene, 1.0, 0.0)?;
    let mut all = Vec::new();
    let mut i = 0;
    while (i as f64) * 0.05 <= secs {
        all.extend(pack(&st.advance(i as f64 * 0.05)));
        i += 1;
    }
    Ok(format!("{:016x}", fnv(&all)))
}

#[cfg(feature = "wasm")]
mod web {
    use super::*;
    use serde_json::{json, Value};
    use show::{Out, Val};
    use wasm_bindgen::prelude::*;

    fn err(e: String) -> JsError {
        JsError::new(&e)
    }

    fn vals(json: &str) -> Vec<Val> {
        let v: Value = serde_json::from_str(json).unwrap_or(Value::Null);
        v.as_array()
            .map(|a| {
                a.iter()
                    .map(|x| match x {
                        Value::String(s) => Val::S(s.clone()),
                        Value::Number(n) if n.is_i64() => Val::I(n.as_i64().unwrap()),
                        Value::Number(n) => Val::F(n.as_f64().unwrap_or(0.0)),
                        Value::Bool(b) => Val::I(*b as i64),
                        other => Val::S(other.to_string()),
                    })
                    .collect()
            })
            .unwrap_or_default()
    }

    fn args_json(a: &[Val]) -> Value {
        Value::Array(a.iter().map(|v| match v {
            Val::I(i) => json!(i),
            Val::F(f) => json!(f),
            Val::S(s) => json!(s),
        }).collect())
    }

    /// Pult für den Browser. Zeiten sind Sekunden auf der Uhr des Wirts.
    #[wasm_bindgen]
    pub struct WDesk(desk::Desk);

    #[wasm_bindgen]
    impl WDesk {
        #[wasm_bindgen(constructor)]
        pub fn new(layout_json: &str, spk_bus: i32, mon_bus: i32, first_private: i32, seed: u32) -> Result<WDesk, JsError> {
            let layout = stage::Layout::parse(layout_json).map_err(err)?;
            Ok(WDesk(desk::Desk::new(layout, stage::Config { spk_bus, mon_bus, first_private }, seed as u64)))
        }
        pub fn set_library(&mut self, index_json: &str) -> Result<(), JsError> {
            self.0.set_library(index_json).map_err(err)
        }
        /// Inhalt von samples/extra.json (Lok-Schläge, Big-Ben-Aufnahmen)
        pub fn set_extra_samples(&mut self, json: &str) -> Result<(), JsError> {
            self.0.stage.set_extra_samples(json).map_err(err)
        }
        /// Uhrzeit (Sekunden seit Mitternacht) zur Wirtszeit `now`, für Big Ben „jetzt“
        pub fn set_wall_clock(&mut self, day_secs: f64, now: f64) {
            self.0.stage.set_wall_clock(day_secs, now)
        }
        pub fn set_scene(&mut self, name: &str, json: &str) {
            self.0.stage.set_scene(name, json)
        }
        pub fn open_show(&mut self, json: &str, name: &str, now: f64) -> Result<(), JsError> {
            self.0.open_show(json, name, now).map_err(err)
        }
        pub fn start(&mut self, now: f64) {
            self.0.stage.start(now)
        }
        /// `args_json`: JSON-Liste, z. B. `["hafen", 3]`
        pub fn command(&mut self, addr: &str, args_json: &str, now: f64) {
            self.0.command(addr, &vals(args_json), now)
        }
        /// Verpackte Engine-Ereignisse bis `now` (siehe `pack`)
        pub fn advance(&mut self, now: f64) -> Vec<u8> {
            pack(&self.0.advance(now))
        }
        /// JSON-Liste [{buf, file, channel}]
        pub fn take_loads(&mut self) -> String {
            let v: Vec<Value> = self.0.take_loads().iter()
                .map(|l| json!({"buf": l.buf, "file": l.file, "channel": l.channel})).collect();
            Value::Array(v).to_string()
        }
        /// JSON-Liste der Ausgaben an fremde Geräte und Meldungen
        pub fn take_ext(&mut self) -> String {
            let v: Vec<Value> = self.0.take_ext().into_iter().map(|o| match o {
                Out::Osc { host, port, addr, args } => json!({"kind": "osc", "host": host, "port": port, "addr": addr, "args": args_json(&args)}),
                Out::Midi { bytes } => json!({"kind": "midi", "bytes": bytes}),
                Out::Log { level, text } => json!({"kind": "log", "level": level, "text": text}),
                Out::Added { id, tag } => json!({"kind": "added", "id": id, "tag": tag}),
                Out::Mirror { addr, args } => json!({"kind": "mirror", "addr": addr, "args": args_json(&args)}),
                Out::Engine { addr, args } => json!({"kind": "engine", "addr": addr, "args": args_json(&args)}),
            }).collect();
            Value::Array(v).to_string()
        }
        /// Ablauf (Inhalt von seq/<name>.json) bekannt machen
        pub fn set_seq(&mut self, name: &str, json: &str) -> Result<(), JsError> {
            self.0.set_seq(name, json).map_err(err)
        }
        /// Stand von Mitschnitt und Abläufen
        pub fn io_state(&self) -> String {
            self.0.io_state()
        }
        /// JSON-Liste der Aufträge an den Wirt (Abläufe speichern/löschen, Sicherung, Neustart)
        pub fn take_host(&mut self) -> String {
            let v: Vec<Value> = self.0.take_host().into_iter().map(|h| match h {
                desk::HostJob::SaveSeq { name, json } => json!({"kind": "saveSeq", "name": name, "json": json}),
                desk::HostJob::DeleteSeq { name } => json!({"kind": "deleteSeq", "name": name}),
                desk::HostJob::Autosave { json } => json!({"kind": "autosave", "json": json}),
                desk::HostJob::Restart => json!({"kind": "restart"}),
            }).collect();
            Value::Array(v).to_string()
        }
        pub fn show_doc(&self) -> String {
            self.0.runner.doc_json()
        }
        pub fn show_state(&self, now: f64) -> String {
            self.0.runner.state_json(now)
        }
        pub fn stage_state(&self) -> String {
            self.0.stage.state_json()
        }
        /// Graph-Dokument mit Kennung des letzten Absenders, nur wenn es sich geändert hat (sonst leer)
        pub fn take_graph(&mut self) -> String {
            let g = &mut self.0.stage.graph;
            if !g.dirty {
                return String::new();
            }
            g.dirty = false;
            json!({"doc": g.doc(), "tag": g.tag}).to_string()
        }
        pub fn scene_data(&self) -> String {
            self.0.stage.scene_data(false).to_string()
        }
    }

    #[wasm_bindgen]
    pub fn bundle(time: f64, msg: &[u8]) -> Vec<u8> {
        osc::bundle(time, &[msg])
    }

    #[wasm_bindgen]
    pub fn fingerprint(layout: &str, library: &str, scene: &str, secs: f64) -> Result<String, JsError> {
        super::fingerprint(layout, library, scene, secs).map_err(err)
    }
}
