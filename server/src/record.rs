//! Was der Server sich merkt: Protokoll (`logs/<Tag>.log`), Sitzung (`state/session.json`) und frühere Stände der Shows
//! (`shows/.verlauf/<Show>/<Zeit>.json`).

use chrono::{DateTime, Local, NaiveDateTime};
use serde_json::{json, Value};
use stagecore::show::Saved;
use std::collections::VecDeque;
use std::fs;
use std::io::Write;
use std::path::{Path, PathBuf};
use std::time::Duration;

/// So viele Einträge bekommt ein neuer Bedienplatz zu sehen
const KEEP: usize = 300;
/// So viele frühere Stände bleiben je Show
const VERSIONS: usize = 60;
const STAMP: &str = "%Y-%m-%d_%H-%M-%S";

// ---------------------------------------------------------------- Protokoll
pub struct Journal {
    dir: PathBuf,
    last: VecDeque<Value>,
}

impl Journal {
    pub fn new(data: &Path) -> Journal {
        Journal { dir: data.join("logs"), last: VecDeque::new() }
    }

    /// Eintrag festhalten. Rückgabe: [Zeit in ms, Stufe, Text] für die Bedienplätze
    pub fn add(&mut self, now: DateTime<Local>, level: &str, text: &str) -> Value {
        let line = format!("{} {level:<5} {text}\n", now.format("%H:%M:%S%.3f"));
        let file = self.dir.join(format!("{}.log", now.format("%Y-%m-%d")));
        // ein volles Laufwerk darf die Show nicht stören: Fehler hier nur auf der Konsole
        if let Err(e) = fs::create_dir_all(&self.dir)
            .and_then(|_| fs::OpenOptions::new().create(true).append(true).open(&file))
            .and_then(|mut f| f.write_all(line.as_bytes()))
        {
            eprintln!("[warn] Protokoll {}: {e}", file.display());
        }
        let v = json!([now.timestamp_millis(), level, text]);
        if self.last.len() >= KEEP {
            self.last.pop_front();
        }
        self.last.push_back(v.clone());
        v
    }

    pub fn recent(&self) -> Value {
        Value::Array(self.last.iter().cloned().collect())
    }
}

// ---------------------------------------------------------------- Sitzung
#[derive(Clone, Debug, PartialEq, Default)]
pub struct Session {
    pub show: String,
    pub playhead: String,
    pub locked: bool,
    /// laufende Audio-Dateien, siehe `Runner::playing`
    pub playing: Vec<Saved>,
    /// stehende Bilder, siehe `Runner::pics_saved`
    pub pics: Value,
}

impl Session {
    pub fn json(&self, clean: bool) -> String {
        json!({"show": self.show, "playhead": self.playhead, "locked": self.locked, "clean": clean,
               "playing": self.playing, "pics": self.pics, "at": Local::now().timestamp_millis()}).to_string()
    }

    /// (Sitzung, abgebrochen): abgebrochen heißt, der Server wurde nicht ordentlich beendet und das ist keine 3 Stunden
    /// her – also mitten in der Vorstellung und nicht gestern Abend mit dem Hauptschalter.
    pub fn read(file: &Path) -> Option<(Session, bool)> {
        let v: Value = serde_json::from_str(&fs::read_to_string(file).ok()?).ok()?;
        let age = fs::metadata(file).ok()?.modified().ok()?.elapsed().unwrap_or(Duration::ZERO);
        let text = |k: &str| v[k].as_str().unwrap_or("").to_string();
        Some((Session { show: text("show"), playhead: text("playhead"), locked: v["locked"].as_bool().unwrap_or(false),
                        playing: playing(&v["playing"]), pics: v["pics"].clone() },
              !v["clean"].as_bool().unwrap_or(false) && age < Duration::from_secs(3 * 3600)))
    }
}

/// Stand laufender Audio-Dateien aus JSON
pub fn playing(v: &Value) -> Vec<Saved> {
    v.as_array().into_iter().flatten()
        .filter_map(|p| Some((p[0].as_str()?.into(), p[1].as_u64()? as usize, p[2].as_i64()?, p[3].as_i64()?, p[4].as_f64()?)))
        .collect()
}

/// Sekunden, seit die Sitzung geschrieben wurde
pub fn session_age(file: &Path) -> Option<f64> {
    let v: Value = serde_json::from_str(&fs::read_to_string(file).ok()?).ok()?;
    Some((Local::now().timestamp_millis() - v["at"].as_i64()?) as f64 / 1000.0)
}

// ---------------------------------------------------------------- Frühere Stände
fn version_dir(data: &Path, show: &str) -> PathBuf {
    data.join("shows/.verlauf").join(show)
}

fn version_files(dir: &Path) -> Vec<PathBuf> {
    let mut v: Vec<PathBuf> = fs::read_dir(dir).map(|d| {
        d.flatten().map(|f| f.path()).filter(|p| p.extension().is_some_and(|e| e == "json")).collect()
    }).unwrap_or_default();
    v.sort();
    v
}

/// Datei der Show als früheren Stand aufheben, wenn sie sich vom letzten aufgehobenen unterscheidet
pub fn keep_version(data: &Path, show: &str, now: DateTime<Local>) -> Result<bool, String> {
    let Ok(text) = fs::read_to_string(data.join(format!("shows/{show}.json"))) else { return Ok(false) };
    let dir = version_dir(data, show);
    let old = version_files(&dir);
    if old.last().and_then(|p| fs::read_to_string(p).ok()).is_some_and(|t| t == text) {
        return Ok(false);
    }
    fs::create_dir_all(&dir).map_err(|e| e.to_string())?;
    let file = dir.join(format!("{}.json", now.format(STAMP)));
    // zwei Stände in derselben Sekunde: der ältere ist der, zu dem man zurück will
    if !file.exists() {
        fs::write(&file, text).map_err(|e| e.to_string())?;
    }
    for p in old.iter().take((old.len() + 1).saturating_sub(VERSIONS)) {
        fs::remove_file(p).ok();
    }
    Ok(true)
}

/// Neueste zuerst: [{"file", "at" (ms), "cues"}]
pub fn versions(data: &Path, show: &str) -> Value {
    version_files(&version_dir(data, show)).iter().rev().filter_map(|p| {
        let name = p.file_stem()?.to_str()?;
        let at = NaiveDateTime::parse_from_str(name, STAMP).ok()?.and_local_timezone(Local).earliest()?;
        let v: Value = serde_json::from_str(&fs::read_to_string(p).ok()?).ok()?;
        Some(json!({"file": name, "at": at.timestamp_millis(), "cues": v["cues"].as_array().map(|a| a.len()).unwrap_or(0)}))
    }).collect()
}

pub fn read_version(data: &Path, show: &str, file: &str) -> Result<String, String> {
    if file.is_empty() || !file.chars().all(|c| c.is_ascii_digit() || c == '-' || c == '_') {
        return Err("früherer Stand: Name ungültig".into());
    }
    fs::read_to_string(version_dir(data, show).join(format!("{file}.json"))).map_err(|_| "Diesen Stand gibt es nicht mehr".into())
}

#[cfg(test)]
mod tests {
    use super::*;
    use chrono::TimeZone;

    fn dir(name: &str) -> PathBuf {
        let d = std::env::temp_dir().join(format!("stagesync-{name}-{}", std::process::id()));
        fs::remove_dir_all(&d).ok();
        fs::create_dir_all(d.join("shows")).unwrap();
        d
    }

    #[test]
    fn staende_aufheben_und_lesen() {
        let d = dir("verlauf");
        let at = |s: u32| Local.with_ymd_and_hms(2026, 12, 24, 20, s / 60, s % 60).unwrap();
        let save = |n: usize| fs::write(d.join("shows/x.json"), json!({"cues": vec![json!({}); n]}).to_string()).unwrap();
        assert_eq!(keep_version(&d, "x", at(0)), Ok(false), "noch keine Datei");
        save(1);
        assert_eq!(keep_version(&d, "x", at(1)), Ok(true));
        assert_eq!(keep_version(&d, "x", at(2)), Ok(false), "unverändert");
        for i in 2..80 {
            save(i);
            keep_version(&d, "x", at(i as u32 + 10)).unwrap();
        }
        let v = versions(&d, "x");
        assert_eq!((v.as_array().unwrap().len(), &v[0]["cues"]), (VERSIONS, &json!(79)));
        let f = v[1]["file"].as_str().unwrap();
        assert!(read_version(&d, "x", f).unwrap().contains("cues"));
        assert!(read_version(&d, "x", "../../geheim").is_err());
        fs::remove_dir_all(&d).ok();
    }

    #[test]
    fn sitzung_und_protokoll() {
        let d = dir("sitzung");
        let f = d.join("session.json");
        assert!(Session::read(&f).is_none());
        let s = Session { show: "x".into(), playhead: "c4".into(), locked: true, playing: vec![("c1".into(), 0, 0, -1, 2.5)], pics: json!([["b", {}, 1.5]]) };
        fs::write(&f, s.json(false)).unwrap();
        assert_eq!(Session::read(&f), Some((s.clone(), true)));
        fs::write(&f, s.json(true)).unwrap();
        assert_eq!(Session::read(&f), Some((s, false)));
        let mut j = Journal::new(&d);
        for i in 0..KEEP + 5 {
            j.add(Local::now(), "info", &format!("Eintrag {i}"));
        }
        let r = j.recent();
        assert_eq!((r.as_array().unwrap().len(), &r[0][2]), (KEEP, &json!("Eintrag 5")));
        let text = fs::read_dir(d.join("logs")).unwrap().flatten().map(|f| fs::read_to_string(f.path()).unwrap()).collect::<String>();
        assert_eq!(text.lines().count(), KEEP + 5);
        fs::remove_dir_all(&d).ok();
    }
}
