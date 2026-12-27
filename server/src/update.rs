//! Updates vom Bedienplatz aus. Gesucht wird von selbst (abschaltbar), installiert nur auf Knopfdruck und nie im Show-Modus.
//!
//! Laden und Auspacken laufen nebenher; erst zum Umschalten endet der Server mit `RESTART`, und `stagectl` startet die neue
//! Version. Backup- und Bildrechner holen sich das Paket bei diesem Server, sie brauchen kein Internet.

use serde_json::{json, Value};
use stageupdate::{Home, Release, Source, Version, VERSION};
use std::collections::HashMap;
use std::path::{Path, PathBuf};
use std::sync::{Arc, Mutex};
use std::thread;

/// zweimal am Tag nachsehen
const EVERY: f64 = 12.0 * 3600.0;
/// So lange nach dem Start gilt eine neue Version als lauffähig (s)
const PROVEN: f64 = 8.0;
/// So lange darf ein anderer Rechner für sein Update brauchen (s)
const PATIENCE: f64 = 300.0;

#[derive(Clone, Default, PartialEq)]
struct State {
    /// "" | check | load | ready
    phase: &'static str,
    /// neuere Version, wenn es eine gibt
    latest: Option<Version>,
    mb: u64,
    err: String,
    /// Uhrzeit der letzten erfolgreichen Suche (ms)
    at: i64,
}

pub struct Updater {
    home: Option<Arc<Home>>,
    /// warum es hier nicht geht
    why: String,
    st: Arc<Mutex<State>>,
    file: PathBuf,
    /// von selbst suchen
    auto: bool,
    next: f64,
    /// nach dem Laden gleich umschalten
    go: bool,
    proven: bool,
    /// Rechner, denen ein Update aufgetragen wurde: Name → (bisherige Version, wann)
    asked: HashMap<String, (String, f64)>,
}

/// Kann dieses Programm sich selbst aktualisieren? Err = Erklärung
pub fn able() -> Result<Home, String> {
    let h = Home::find().ok_or("Diese Fassung stammt nicht aus einem Paket")?;
    if !stageupdate::started_by_ctl() {
        return Err("Dafür den Server mit start-show starten".into());
    }
    if !h.writable() {
        return Err(format!("Kein Schreibrecht in {}", h.dir.display()));
    }
    Ok(h)
}

impl Updater {
    pub fn new(data: &Path) -> Updater {
        let file = data.join("update.json");
        let auto = std::fs::read_to_string(&file).ok().and_then(|t| serde_json::from_str::<Value>(&t).ok()).is_none_or(|v| v["check"] != false);
        let (home, why) = match able() {
            Ok(h) => (Some(Arc::new(h)), String::new()),
            Err(e) => (None, e),
        };
        Updater { home, why, st: Default::default(), file, auto, next: 20.0, go: false, proven: false, asked: HashMap::new() }
    }

    /// Meldung, falls die neue Version nicht startete
    pub fn fallback(&self) -> String {
        self.home.as_ref().map(|h| h.fallback()).unwrap_or_default()
    }

    fn busy(&self) -> bool {
        matches!(self.st.lock().unwrap().phase, "check" | "load")
    }

    pub fn set_auto(&mut self, on: bool) {
        self.auto = on;
        std::fs::write(&self.file, json!({"check": on}).to_string()).ok();
    }

    /// Im Hintergrund suchen. `quiet`: ohne Netz kein Fehler, das ist am Spielort normal
    pub fn check(&mut self, quiet: bool) {
        if self.busy() || self.home.is_none() {
            return;
        }
        let st = self.st.clone();
        let old = std::mem::replace(&mut *st.lock().unwrap(), State { phase: "check", ..Default::default() });
        thread::spawn(move || {
            let r = Source::Web.newer(Version::own());
            let mut s = st.lock().unwrap();
            // schon Geladenes bleibt bereit
            *s = State { phase: if old.phase == "ready" { "ready" } else { "" }, latest: old.latest, at: old.at, ..Default::default() };
            match r {
                Ok(r) => {
                    s.at = chrono::Local::now().timestamp_millis();
                    if s.phase != "ready" {
                        s.latest = r.map(|r| r.version);
                    }
                }
                Err(e) if quiet => eprintln!("[info] Suche nach Updates: {e}"),
                Err(e) => s.err = e,
            }
        });
    }

    /// Neueste Version laden und danach umschalten. Quellen der Reihe nach.
    pub fn install(&mut self, from: Vec<Source>) {
        if self.busy() {
            return;
        }
        let Some(home) = self.home.clone() else { return };
        self.go = true;
        if self.st.lock().unwrap().phase == "ready" {
            return;
        }
        let st = self.st.clone();
        {
            let mut s = st.lock().unwrap();
            (s.phase, s.mb, s.err) = ("load", 0, String::new());
        }
        thread::spawn(move || {
            let r = fetch(&home, &from, &|b| st.lock().unwrap().mb = b >> 20);
            let mut s = st.lock().unwrap();
            match r {
                Ok(r) => (s.phase, s.latest) = (if r.is_some() { "ready" } else { "" }, r.map(|r| r.version)),
                Err(e) => (s.phase, s.err) = ("", e),
            }
        });
    }

    pub fn forget_go(&mut self) {
        self.go = false;
    }

    /// Geladen und zum Umschalten bestellt?
    pub fn due(&self) -> bool {
        self.go && self.st.lock().unwrap().phase == "ready"
    }

    /// Neue Version einstellen; danach muss der Server mit `RESTART` enden
    pub fn switch(&mut self) -> Result<Version, String> {
        self.go = false;
        let v = self.st.lock().unwrap().latest.ok_or("Es ist kein Update geladen")?;
        self.home.as_ref().ok_or("kein Paket")?.activate(v, "show")?;
        Ok(v)
    }

    pub fn back(&self) -> Result<Version, String> {
        self.home.as_ref().ok_or(self.why.clone())?.back()
    }

    pub fn tick(&mut self, now: f64, free: bool) {
        if !self.proven && now > PROVEN {
            self.proven = true;
            if let Some(h) = &self.home {
                h.confirm("show");
            }
        }
        if self.auto && free && now >= self.next {
            self.next = now + EVERY;
            self.check(true);
        }
    }

    pub fn ask(&mut self, name: &str, version: &str, now: f64) {
        self.asked.insert(name.into(), (version.into(), now));
    }

    /// Stand für die Bedienplätze; `machines`: Backup- und Bildrechner als {name, role, version, upd}
    pub fn json(&self, mut machines: Vec<Value>, now: f64) -> Value {
        for m in &mut machines {
            if let Some((v, t)) = self.asked.get(m["name"].as_str().unwrap_or("")) {
                if m["version"] == v.as_str() {
                    m["state"] = json!(if now - t < PATIENCE { "busy" } else { "failed" });
                }
            }
        }
        let s = self.st.lock().unwrap().clone();
        json!({"version": VERSION, "latest": s.latest.map(|v| v.to_string()), "phase": s.phase, "mb": s.mb, "err": s.err, "at": s.at,
               "auto": self.auto, "can": self.home.is_some(), "why": self.why, "fallback": self.fallback(),
               "previous": self.home.as_ref().and_then(|h| h.previous()).map(|v| v.to_string()), "machines": machines})
    }
}

/// Aus der ersten Quelle installieren, die etwas Neueres hat. None = alles aktuell
fn fetch(home: &Home, from: &[Source], progress: &dyn Fn(u64)) -> Result<Option<Release>, String> {
    let mut err = None;
    for s in from {
        match s.newer(Version::own()) {
            Ok(Some(r)) => return home.install(&r, progress).map(|_| Some(r)),
            Ok(None) => {}
            Err(e) => err = Some(e),
        }
    }
    err.map_or(Ok(None), Err)
}
