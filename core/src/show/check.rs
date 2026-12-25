//! Prüfung der Cue-Liste vor der Vorstellung.

use super::cue::*;
use super::*;

impl Runner {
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
                let t = self.target(c);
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
                "audio" if s(c, "src").starts_with("file:") => self.file_player(c, 0.0, 0.0).err(),
                "audio" => self.sound(s(c, "src")).err(),
                "video" if s(c, "src").is_empty() => Some("kein Bild gewählt".into()),
                "video" if s(c, "src") == "text" => s(c, "text").trim().is_empty().then(|| "Text ist leer".into()),
                "video" if self.plays(c) => self.file_player(c, 0.0, 0.0).err(),
                "video" => s(c, "src").strip_prefix("file:").filter(|n| !self.kinds.contains_key(*n)).map(|n| format!("Datei „{n}“ fehlt")),
                "scene" if s(c, "scene").is_empty() => Some("keine Szene gewählt".into()),
                "scene" if !scenes.iter().any(|x| x == s(c, "scene")) => Some(format!("Szene „{}“ fehlt", s(c, "scene"))),
                "fade" if !s(c, "obj").is_empty() => None,
                "fade" => target("Blende").or_else(|| {
                    let ok = self.cue(self.target(c)).is_some_and(|t| matches!(s(t, "type"), "audio" | "video" | "group"));
                    (!ok).then(|| "Blende geht nur auf Audio- und Bild-Cues, Gruppen, Objekte oder Master".into())
                }),
                "stop" if s(c, "target").is_empty() => None,
                "stop" => target("Stopp"),
                "start" if s(c, "target") == id => Some("startet sich selbst".into()),
                "start" => target("Start"),
                "goto" => target("Sprung"),
                "pause" | "reset" if s(c, "target").is_empty() => None,
                "pause" => target("Pause"),
                "reset" => target("Zurücksetzen"),
                "load" => target("Laden"),
                "devamp" => target("Devamp").or_else(|| {
                    let ok = self.cue(self.target(c)).is_some_and(|t| self.plays(t));
                    (!ok).then(|| "Devamp geht nur auf Cues mit einer Audio- oder Film-Datei".into())
                }),
                "arm" | "disarm" => target(if s(c, "type") == "arm" { "Scharfschalten" } else { "Entschärfen" }),
                "target" => target("Zielwechsel").or_else(|| self.cue(s(c, "to")).is_none().then(|| "neues Ziel fehlt".into())),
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
            if !s(c, "wall").is_empty() && day_time(s(c, "wall")).is_none() {
                add("warn", "Uhrzeit nicht lesbar (hh:mm oder hh:mm:ss)".into());
            }
            if b(c, "keep") && x(c, "rate") != 1.0 {
                if let Some(n) = s(c, "src").strip_prefix("file:") {
                    if self.media.contains_key(n) && !self.media.contains_key(&variant(n, x(c, "rate").clamp(0.25, 4.0))) {
                        add("warn", "Tempo mit gleicher Tonhöhe wird noch berechnet – bis dahin ändert sich die Tonhöhe mit".into());
                    }
                }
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
}
