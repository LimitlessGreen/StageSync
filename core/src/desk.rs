//! Pult: Cue-Maschine und Klang-Ebene zusammen. Befehle `/show/…` gehen an die Cue-Liste, alles andere an die
//! Klang-Ebene; was die Cue-Liste an die Engine schickt, landet ebenfalls dort.
//!
//! Show-Betrieb (aus `engine/show.scd`): Abläufe `/seq/rec|run|stop|delete` (`seq.rs`), automatische Sicherung alle 3 s
//! bei Änderung, Wiederherstellen, MIDI-Fader, `/engine/restart`. Dateien und Neustart erledigt der Wirt: `take_host`.

use crate::seq::{self, Seqs};
use crate::show::{variant, Kind, Out, Runner, Val};
use crate::stage::{Config, Layout, Load, Stage};
use crate::Event;
use serde_json::Value;

/// Auftrag an den Wirt (Dateien, Neustart)
#[derive(Clone, Debug, PartialEq)]
pub enum HostJob {
    /// seq/<name>.json schreiben
    SaveSeq { name: String, json: String },
    DeleteSeq { name: String },
    /// state/autosave.json schreiben
    Autosave { json: String },
    /// Engine neu starten und danach `restore(…, true)` aufrufen
    Restart,
}

/// Audio-Datei im Arbeitsordner, umgewandelt auf 48 kHz
#[derive(Clone, Debug, PartialEq)]
pub struct Media {
    pub name: String,
    pub path: String,
    pub stereo: bool,
    pub seconds: f64,
    /// Bild und Ton darin; Standbilder haben keine Länge
    pub kind: Kind,
}

pub struct Desk {
    pub runner: Runner,
    pub stage: Stage,
    pub seqs: Seqs,
    ext: Vec<Out>,
    host: Vec<HostJob>,
    autosave_on: bool,
    autosave_next: Option<f64>,
    autosave_last: String,
    /// MIDI-Fader: CC des Masters, CCs der Objekte (in alphabetischer Reihenfolge der Objekte)
    midi_master: i64,
    midi_objects: Vec<i64>,
}

impl Desk {
    pub fn new(layout: Layout, cfg: Config, seed: u64) -> Desk {
        Desk { runner: Runner::new(), stage: Stage::new(layout, cfg, seed), seqs: Seqs::default(), ext: Vec::new(),
               host: Vec::new(), autosave_on: false, autosave_next: None, autosave_last: String::new(),
               midi_master: -1, midi_objects: Vec::new() }
    }

    pub fn set_library(&mut self, index_json: &str) -> Result<(), String> {
        self.runner.set_library(index_json)?;
        self.stage.set_library(index_json)
    }

    /// Audio-Dateien der Shows, siehe `Media`
    pub fn set_media(&mut self, media: &[Media], now: f64) {
        self.runner.set_media(media.iter().filter(|m| !m.kind.still).map(|m| (m.name.clone(), m.seconds)).collect());
        self.runner.set_kinds(media.iter().map(|m| (m.name.clone(), m.kind)).collect());
        let files: Vec<(String, String, bool)> = media.iter().filter(|m| m.kind.sound).map(|m| (m.name.clone(), m.path.clone(), m.stereo)).collect();
        self.stage.set_media(&files, now);
    }

    /// Show öffnen und die Klänge aller Audio-Cues zum Laden anmelden.
    pub fn open_show(&mut self, json: &str, name: &str, now: f64) -> Result<(), String> {
        self.runner.open(json, name, now)?;
        self.preload();
        // Dateien der vorigen Show aus dem Speicher nehmen
        let used: Vec<String> = self.runner.doc["cues"].as_array().into_iter().flatten()
            .filter_map(|c| c["src"].as_str()?.strip_prefix("file:"))
            .flat_map(|n| [n.to_string()].into_iter().chain(self.runner.variants(n)))
            .collect();
        self.pump(now);
        self.stage.keep_files(&used, now);
        Ok(())
    }

    /// Alles zum Laden anmelden, was die Cue-Liste braucht: Klänge der Audio-Cues und der Szenen. Sonst lädt die Engine
    /// erst beim GO, und der Einsatz kommt zu spät.
    pub fn preload(&mut self) {
        let cues = self.runner.doc["cues"].as_array().cloned().unwrap_or_default();
        for c in &cues {
            if let Some(s) = c["src"].as_str() {
                self.stage.preload(s);
                if let (Some(n), true) = (s.strip_prefix("file:"), c["keep"] == true) {
                    self.stage.preload(&format!("file:{}", variant(n, c["rate"].as_f64().unwrap_or(1.0).clamp(0.25, 4.0))));
                }
            }
            if let Some(s) = c["scene"].as_str() {
                self.stage.preload_scene(s);
            }
        }
    }

    /// Prüfung vor der Vorstellung, siehe `Runner::check`; dazu Klänge, die den verwendeten Szenen fehlen
    pub fn check(&self) -> Vec<Value> {
        let mut out = self.runner.check(&self.stage.scene_names(), &self.seqs.names());
        for c in self.runner.doc["cues"].as_array().into_iter().flatten() {
            if let (Some("scene"), Some(name)) = (c["type"].as_str(), c["scene"].as_str()) {
                let miss = self.stage.scene_missing(name);
                if !miss.is_empty() {
                    out.push(serde_json::json!({"id": c["id"], "level": "err",
                                                "text": format!("Szene „{name}“: Klang fehlt ({})", miss.join(", "))}));
                }
            }
        }
        out
    }

    pub fn command(&mut self, addr: &str, args: &[Val], now: f64) {
        if addr.starts_with("/show/") {
            self.runner.command(addr, args, false, now);
        } else {
            self.engine_cmd(addr, args, now);
        }
        self.pump(now);
    }

    /// Eingang an die Cue-Liste (Fernsteuerung, MIDI, Timecode, Hauptrechner); danach die Ausgaben einsammeln
    pub fn with_runner<R>(&mut self, now: f64, f: impl FnOnce(&mut Runner) -> R) -> R {
        let r = f(&mut self.runner);
        self.pump(now);
        r
    }

    /// Befehl an die Klang-Ebene – vom Bedienplatz, aus der Cue-Liste oder aus einem Ablauf
    fn engine_cmd(&mut self, addr: &str, args: &[Val], t: f64) {
        let name = match args.first() {
            Some(Val::S(s)) => s.clone(),
            Some(Val::I(i)) => i.to_string(),
            Some(Val::F(x)) => x.to_string(),
            None => String::new(),
        };
        let log = |ext: &mut Vec<Out>, level: &str, text: String| ext.push(Out::Log { level: level.into(), text });
        match addr {
            "/seq/rec" if name == "stop" || name.is_empty() => {
                if let Some((name, json, n, dur)) = self.seqs.stop_rec() {
                    log(&mut self.ext, "info", format!("Ablauf gespeichert: {name} ({n} Schritte, {dur:.1} s)"));
                    self.host.push(HostJob::SaveSeq { name, json });
                }
            }
            "/seq/rec" if seq::name_ok(&name) => {
                self.seqs.start_rec(&name);
                log(&mut self.ext, "info", format!("Ablauf-Aufnahme: {name}"));
            }
            "/seq/rec" => log(&mut self.ext, "warn", format!("Ablauf-Name {name} geht nicht")),
            "/seq/run" => {
                if !self.seqs.play(&name, t) {
                    log(&mut self.ext, "warn", format!("unbekannter Ablauf {name}"));
                }
            }
            "/seq/stop" => self.seqs.stop(args.first().map(|_| name.as_str())),
            "/seq/delete" => {
                if self.seqs.delete(&name) {
                    self.host.push(HostJob::DeleteSeq { name });
                }
            }
            "/engine/restart" => {
                let json = self.stage.autosave_data(t).to_string();
                self.autosave_last = json.clone();
                self.host.push(HostJob::Autosave { json });
                self.host.push(HostJob::Restart);
            }
            _ => {
                self.seqs.tap(addr, args, t);
                self.stage.command(addr, args, t);
            }
        }
    }

    fn pump(&mut self, _now: f64) {
        // jede Ausgabe der Cue-Liste behält den Zeitpunkt, zu dem sie fällig war
        for (t, o) in self.runner.take_out_timed() {
            match o {
                Out::Engine { addr, args } => self.engine_cmd(&addr, &args, t),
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
        // fällige Schritte laufender Abläufe, jeder zu seinem Zeitpunkt
        while let Some((t, addr, args)) = self.seqs.next_due(now) {
            self.engine_cmd(&addr, &args, t);
        }
        if self.autosave_on && now >= *self.autosave_next.get_or_insert(now + 4.0) {
            self.autosave_next = Some(now + 3.0);
            let json = self.stage.autosave_data(now).to_string();
            if json != self.autosave_last {
                self.autosave_last = json.clone();
                self.host.push(HostJob::Autosave { json });
            }
        }
        self.pump(now);
        self.stage.advance(now)
    }

    // ------------------------------------------------------------ Show-Betrieb
    /// Ablauf aus seq/<name>.json bekannt machen
    pub fn set_seq(&mut self, name: &str, json: &str) -> Result<(), String> {
        self.seqs.set(name, json)
    }

    /// Automatische Sicherung: erstmals nach 4 s, dann alle 3 s, nur bei Änderung (`HostJob::Autosave`)
    pub fn set_autosave(&mut self, on: bool) {
        self.autosave_on = on;
    }

    /// Inhalt von state/autosave.json einspielen. Lautsprecher-Trim/Stumm immer; Objekte, Szene und Master nur mit
    /// `full` (Neustart im laufenden Betrieb).
    pub fn restore(&mut self, json: &str, full: bool, now: f64) -> Result<(), String> {
        let r = self.stage.restore(json, full, now);
        if full {
            // Klänge der Audio-Cues kamen mit zurück: wieder in die Liste der laufenden, damit man sie anhalten kann.
            // Einzeltöne beginnen nicht von vorn – ihr stummes Objekt kommt weg.
            for (id, endless) in self.stage.cue_objects() {
                if self.runner.is_held(&id) {
                    self.stage.command(&format!("/obj/cue_{id}/pause"), &[Val::I(1)], now);
                } else if !self.runner.is_active(&id) && !(endless && self.runner.adopt(&id, now)) {
                    self.stage.command(&format!("/obj/cue_{id}/remove"), &[Val::F(0.05)], now);
                }
            }
        }
        if full {
            self.runner.replay(now);
        }
        self.pump(now);
        r
    }

    /// Inhalt von config/midi.json: `{"master": 7, "objects": [1,2,…]}` (CC-Nummern)
    pub fn set_midi_map(&mut self, json: &str) -> Result<(), String> {
        let j: Value = serde_json::from_str(json).map_err(|e| e.to_string())?;
        self.midi_master = j.get("master").and_then(Value::as_i64).unwrap_or(-1);
        self.midi_objects = j.get("objects").and_then(Value::as_array)
            .map(|a| a.iter().filter_map(Value::as_i64).collect()).unwrap_or_default();
        Ok(())
    }

    /// MIDI-Fader (Controller `num`, Wert 0…127): Master bzw. Pegel des k-ten Objekts
    pub fn midi_cc(&mut self, num: i64, val: i64, now: f64) {
        // 0 = aus, 1…127 → lo…hi dB in halben dB
        let db = |hi: f64| if val <= 0 { -90.0 } else { ((-50.0 + (val - 1) as f64 / 126.0 * (hi + 50.0)) * 2.0).round() / 2.0 };
        if num == self.midi_master {
            self.stage.command("/master/gain", &[Val::F(db(6.0))], now);
        }
        if let Some(k) = self.midi_objects.iter().position(|c| *c == num) {
            if let Some(id) = self.stage.atmos_ids().get(k) {
                self.stage.command(&format!("/obj/{id}/gain"), &[Val::F(db(10.0)), Val::F(0.05)], now);
            }
        }
        self.pump(now);
    }

    /// Stand von Mitschnitt und Abläufen für die Bedienplätze (altes Pult: `/state/show`, `/setup/seqs`)
    pub fn io_state(&self) -> String {
        serde_json::json!({"rec": self.stage.rec_state(), "seqRec": self.seqs.recording().unwrap_or(""),
                           "seqRun": self.seqs.running(), "seqs": self.seqs.names()}).to_string()
    }

    /// Aufträge an den Wirt seit dem letzten Aufruf
    pub fn take_host(&mut self) -> Vec<HostJob> {
        std::mem::take(&mut self.host)
    }

    /// Antwort von scsynth (VST3: `/vst_open`, `/vst_param`, …); der Wirt reicht alles herein, was von der Engine kommt.
    /// Bei `/cueseg` und `/cuepos` (Sprung und Stelle in einer Audio-Datei) ist `now` die Zeit abzüglich des Vorlaufs, mit dem er Ereignisse schickt.
    pub fn engine_reply(&mut self, addr: &str, args: &[Val], now: f64) {
        if addr == "/cueseg" || addr == "/cuepos" {
            // [Knoten, Kennung, Nummer des Sprungs, Stelle]
            if let (Some(Val::I(node)), Some(n)) = (args.first(), args.get(2)) {
                let n = match n { Val::F(x) => *x as i64, Val::I(i) => *i, _ => 0 };
                if let Some(obj) = self.stage.file_obj(*node as i32) {
                    match args.get(3) {
                        Some(Val::F(sec)) => self.runner.on_pos(&obj, n, *sec as f64, now),
                        _ => self.runner.on_seg(&obj, n, now),
                    }
                }
            }
            return;
        }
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
