//! Pult: Cue-Maschine und Klang-Ebene zusammen. Befehle `/show/…` gehen an die Cue-Liste, alles andere an die
//! Klang-Ebene; was die Cue-Liste an die Engine schickt, landet ebenfalls dort.

use crate::show::{Out, Runner, Val};
use crate::stage::{Config, Layout, Load, Stage};
use crate::Event;
use serde_json::Value;

pub struct Desk {
    pub runner: Runner,
    pub stage: Stage,
    ext: Vec<Out>,
}

impl Desk {
    pub fn new(layout: Layout, cfg: Config, seed: u64) -> Desk {
        Desk { runner: Runner::new(), stage: Stage::new(layout, cfg, seed), ext: Vec::new() }
    }

    pub fn set_library(&mut self, index_json: &str) -> Result<(), String> {
        self.runner.set_library(index_json)?;
        self.stage.set_library(index_json)
    }

    /// Show öffnen und die Klänge aller Audio-Cues zum Laden anmelden.
    pub fn open_show(&mut self, json: &str, name: &str, now: f64) -> Result<(), String> {
        self.runner.open(json, name, now)?;
        let srcs: Vec<String> = self.runner.doc["cues"]
            .as_array()
            .map(|a| a.iter().filter_map(|c| c.get("src").and_then(Value::as_str)).map(String::from).collect())
            .unwrap_or_default();
        for s in srcs {
            self.stage.preload(&s);
        }
        self.pump(now);
        Ok(())
    }

    pub fn command(&mut self, addr: &str, args: &[Val], now: f64) {
        if addr.starts_with("/show/") {
            self.runner.command(addr, args, false, now);
        } else {
            self.stage.command(addr, args, now);
        }
        self.pump(now);
    }

    fn pump(&mut self, _now: f64) {
        // jede Ausgabe der Cue-Liste behält den Zeitpunkt, zu dem sie fällig war
        for (t, o) in self.runner.take_out_timed() {
            match o {
                Out::Engine { addr, args } => {
                    if addr.starts_with("/seq/") {
                        continue; // Abläufe sind noch nicht portiert
                    }
                    self.stage.command(&addr, &args, t);
                }
                other => self.ext.push(other),
            }
        }
        for (level, text) in self.stage.take_logs() {
            self.ext.push(Out::Log { level, text });
        }
        self.runner.master = self.stage.master_db;
    }

    /// Zeit vorrücken: fällige Cues ausführen und alle Engine-Ereignisse bis `now` abholen.
    pub fn advance(&mut self, now: f64) -> Vec<Event> {
        self.runner.tick(now);
        self.pump(now);
        self.stage.advance(now)
    }

    /// Antwort von scsynth (VST3: `/vst_open`, `/vst_param`, …); der Wirt reicht alles herein, was von der Engine kommt
    pub fn engine_reply(&mut self, addr: &str, args: &[Val], now: f64) {
        self.stage.engine_reply(addr, args, now);
        self.pump(now);
    }

    /// Ausgaben an fremde Geräte, Meldungen, Spiegelbefehle
    pub fn take_ext(&mut self) -> Vec<Out> {
        std::mem::take(&mut self.ext)
    }

    pub fn take_loads(&mut self) -> Vec<Load> {
        self.stage.take_loads()
    }
}
