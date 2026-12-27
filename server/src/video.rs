//! Bildausgabe: der Aufbau vor Ort (Leinwände, Ausgänge auf Beamer und Bildschirme) und die angemeldeten Bildrechner.
//!
//! Der Aufbau liegt in `<data>/video.json` und gehört zum Ort, nicht zur Show: Cues zählen in Teilen der Leinwand.
//! Bildrechner sind Programme `stagevideo` – auf diesem Rechner (vom Server gestartet, wenn `local` gesetzt ist) oder
//! irgendwo im Netz. Sie melden sich über den WebSocket mit `/video/hello` und bekommen den ganzen Zustand.

use serde_json::{json, Value};
use std::collections::HashMap;
use std::path::{Path, PathBuf};
use std::process::{Child, Command, Stdio};
use std::sync::Mutex;

pub struct Video {
    pub rig: Value,
    /// Verbindung → Meldung des Bildrechners ({name, screens, cams, gpu, …})
    pub players: HashMap<u64, Value>,
    /// zuletzt verschickter Zustand
    pub last: String,
    /// zuletzt verschickte Dateiliste
    pub media: String,
    pub soon: Value,
    /// Testbild: Bedienplatz, der es eingeschaltet hat, und Leinwand („“ = alle)
    pub test: Option<(u64, String)>,
    child: Option<Child>,
    /// frühester Zeitpunkt für den nächsten Start
    retry: f64,
    fails: u32,
    since: f64,
}

/// Kontrollbilder der Ausgänge: Ausgang → (JPEG, wann zuletzt angesehen)
#[derive(Default)]
pub struct Previews(Mutex<HashMap<String, (Vec<u8>, Option<std::time::Instant>)>>);

impl Previews {
    pub fn put(&self, id: &str, jpg: Vec<u8>) {
        let mut m = self.0.lock().unwrap();
        if m.len() < 64 || m.contains_key(id) {
            m.entry(id.to_string()).or_default().0 = jpg;
        }
    }
    pub fn get(&self, id: &str) -> Vec<u8> {
        let mut m = self.0.lock().unwrap();
        if m.len() >= 64 && !m.contains_key(id) {
            return Vec::new();
        }
        let e = m.entry(id.to_string()).or_default();
        e.1 = Some(std::time::Instant::now());
        e.0.clone()
    }
    /// sieht gerade jemand zu?
    pub fn watched(&self) -> bool {
        self.0.lock().unwrap().values().any(|e| e.1.is_some_and(|t| t.elapsed().as_secs() < 5))
    }
}

pub fn default_rig() -> Value {
    json!({"local": false, "stages": [{"id": "main", "name": "Leinwand", "w": 1920, "h": 1080}], "outputs": [], "delay": 0.0, "hw": false})
}

fn num(v: &Value, def: f64, lo: f64, hi: f64) -> f64 {
    v.as_f64().filter(|x| x.is_finite()).unwrap_or(def).clamp(lo, hi)
}
fn text(v: &Value, n: usize) -> String {
    v.as_str().unwrap_or("").chars().take(n).collect()
}
fn point(p: &Value) -> Option<Value> {
    Some(json!([p[0].as_f64()?.clamp(-4.0, 5.0), p[1].as_f64()?.clamp(-4.0, 5.0)]))
}

/// Aufbau in gültige Form bringen
pub fn clean_rig(d: &Value) -> Result<Value, String> {
    let mut stages: Vec<Value> = Vec::new();
    for s in d["stages"].as_array().into_iter().flatten().take(16) {
        let id = text(&s["id"], 20);
        if id.is_empty() || stages.iter().any(|x| x["id"] == id.as_str()) {
            return Err("Leinwand ohne oder mit doppelter Kennung".into());
        }
        stages.push(json!({"id": id, "name": text(&s["name"], 40), "w": num(&s["w"], 1920.0, 16.0, 16384.0) as i64,
                           "h": num(&s["h"], 1080.0, 16.0, 16384.0) as i64}));
    }
    if stages.is_empty() {
        return Err("mindestens eine Leinwand nötig".into());
    }
    let mut outputs: Vec<Value> = Vec::new();
    for o in d["outputs"].as_array().into_iter().flatten().take(32) {
        let id = text(&o["id"], 20);
        if id.is_empty() || outputs.iter().any(|x| x["id"] == id.as_str()) {
            return Err("Ausgang ohne oder mit doppelter Kennung".into());
        }
        let stage = text(&o["stage"], 20);
        let stage = if stages.iter().any(|s| s["id"] == stage.as_str()) { json!(stage) } else { stages[0]["id"].clone() };
        let r = &o["src"];
        let (x, y) = (num(&r[0], 0.0, 0.0, 0.99), num(&r[1], 0.0, 0.0, 0.99));
        let src = json!([x, y, num(&r[2], 1.0, 0.01, 1.0 - x), num(&r[3], 1.0, 0.01, 1.0 - y)]);
        // Gitter für das Verzerren: cols × rows Punkte in Teilen des Ausgangs, zeilenweise; 2 × 2 = nur die Ecken
        let (cols, rows) = (num(&o["cols"], 2.0, 2.0, 9.0) as usize, num(&o["rows"], 2.0, 2.0, 9.0) as usize);
        let grid: Vec<Value> = o["grid"].as_array().into_iter().flatten().filter_map(point).collect();
        let grid = if grid.len() == cols * rows { grid } else {
            (0..cols * rows).map(|k| json!([(k % cols) as f64 / (cols - 1) as f64, (k / cols) as f64 / (rows - 1) as f64])).collect()
        };
        let edge: Vec<f64> = (0..4).map(|k| num(&o["edge"][k], 0.0, 0.0, 0.9)).collect();
        let masks: Vec<Value> = o["masks"].as_array().into_iter().flatten().take(20).filter_map(|m| {
            let p: Vec<Value> = m["pts"].as_array()?.iter().take(200).filter_map(point).collect();
            (p.len() > 2).then(|| json!({"pts": p, "keep": m["keep"] == true, "soft": num(&m["soft"], 0.0, 0.0, 0.5)}))
        }).collect();
        outputs.push(json!({
            "id": id, "name": text(&o["name"], 40), "host": text(&o["host"], 60), "screen": text(&o["screen"], 80),
            "mode": if o["mode"] == "window" { "window" } else { "full" }, "on": o["on"] != false, "stage": stage, "src": src,
            "cols": cols, "rows": rows, "grid": grid, "edge": edge, "gamma": num(&o["gamma"], 1.0, 0.2, 5.0),
            "edgeGamma": num(&o["edgeGamma"], 2.2, 0.5, 4.0), "bright": num(&o["bright"], 1.0, 0.0, 2.0),
            "turn": (num(&o["turn"], 0.0, 0.0, 270.0) / 90.0).round() as i64 * 90, "flip": o["flip"] == true, "masks": masks,
        }));
    }
    Ok(json!({"local": d["local"] == true, "stages": stages, "outputs": outputs, "delay": num(&d["delay"], 0.0, -1.0, 1.0), "hw": d["hw"] == true}))
}

/// `stagevideo` neben dem Server (Paket) oder aus SC80_STAGEVIDEO
pub fn program() -> Option<PathBuf> {
    if let Ok(p) = std::env::var("SC80_STAGEVIDEO") {
        return (!p.is_empty() && p != "0").then(|| PathBuf::from(p));
    }
    let dir = std::env::current_exe().ok()?.parent()?.to_path_buf();
    Some(dir.join(if cfg!(windows) { "stagevideo.exe" } else { "stagevideo" })).filter(|p| p.is_file())
}

impl Video {
    pub fn new(data: &Path) -> Video {
        let rig = std::fs::read_to_string(data.join("video.json")).ok().and_then(|t| serde_json::from_str(&t).ok())
            .and_then(|v: Value| clean_rig(&v).ok()).unwrap_or_else(default_rig);
        Video { rig, players: HashMap::new(), last: String::new(), media: String::new(), soon: json!([]), test: None, child: None, retry: 0.0, fails: 0, since: 0.0 }
    }

    /// eigenen Bildrechner starten, am Leben halten oder beenden; zurück kommt eine Meldung
    pub fn keep(&mut self, now: f64, ws_port: u16, pin: &str, data: &Path) -> Option<(&'static str, String)> {
        let want = self.rig["local"] == true;
        if let Some(c) = &mut self.child {
            match c.try_wait() {
                Ok(None) if want => return None,
                Ok(None) => {
                    c.kill().ok();
                    c.wait().ok();
                    self.child = None;
                    return Some(("info", "Bildausgabe beendet".into()));
                }
                r => {
                    self.child = None;
                    // einmal gleich wieder, danach mit wachsendem Abstand
                    self.fails = if now - self.since > 30.0 { 0 } else { self.fails + 1 };
                    self.retry = now + (self.fails as f64).min(10.0);
                    let why = r.ok().flatten().map(|s| s.to_string()).unwrap_or_default();
                    return Some(("err", format!("Bildausgabe ist ausgefallen ({why}) – startet neu")));
                }
            }
        }
        if !want || now < self.retry {
            return None;
        }
        self.retry = now + 5.0;
        let Some(p) = program() else {
            self.retry = now + 60.0;
            return Some(("err", "Bildausgabe: Programm „stagevideo“ fehlt neben dem Server".into()));
        };
        let mut c = Command::new(p);
        c.env_remove(stageupdate::STARTER); // gehört zum Server und wechselt mit ihm die Version
        c.args(["--server", &format!("127.0.0.1:{ws_port}"), "--name", &crate::find::host_name()]).arg("--media").arg(data.join("media"));
        if !pin.is_empty() {
            c.env("PULT_PIN", pin);
        }
        #[cfg(target_os = "linux")]
        unsafe {
            use std::os::unix::process::CommandExt;
            c.pre_exec(|| {
                libc::prctl(libc::PR_SET_PDEATHSIG, libc::SIGTERM);
                Ok(())
            });
        }
        match c.stdin(Stdio::null()).spawn() {
            Ok(c) => {
                self.child = Some(c);
                self.since = now;
                Some(("info", "Bildausgabe auf diesem Rechner gestartet".into()))
            }
            Err(e) => Some(("err", format!("Bildausgabe startet nicht: {e}"))),
        }
    }

    pub fn stop(&mut self) {
        if let Some(mut c) = self.child.take() {
            c.kill().ok();
            c.wait().ok();
        }
    }

    /// Bildrechner für die Bedienplätze
    pub fn players_json(&self) -> Value {
        let mut v: Vec<Value> = self.players.values().cloned().collect();
        v.sort_by_key(|p| p["name"].as_str().unwrap_or("").to_string());
        for p in &mut v {
            if let Some(o) = p.as_object_mut() {
                o.remove("fonts");
            }
            // grob gerundet: kleines Schwanken soll nicht jede Sekunde alle Bedienplätze neu zeichnen lassen
            if let Some(f) = p["status"]["fps"].as_f64() {
                p["status"]["fps"] = json!((f / 5.0).round() as i64 * 5);
            }
        }
        json!(v)
    }

    /// Schriften, die mindestens ein Bildrechner hat
    pub fn fonts_json(&self) -> Value {
        let all: std::collections::BTreeSet<&str> = self.players.values().flat_map(|p| p["fonts"].as_array().into_iter().flatten()).filter_map(Value::as_str).collect();
        json!(all)
    }

    /// Was an der Bildausgabe nicht stimmt, für die Prüfung vor der Vorstellung
    pub fn check(&self, cues: &Value) -> Vec<Value> {
        let mut out = Vec::new();
        let mut say = |id: &Value, level: &str, t: String| out.push(json!({"id": id, "level": level, "text": t}));
        let none = json!("");
        if self.test.is_some() {
            say(&none, "warn", "Testbild ist an und verdeckt die Show".into());
        }
        let mut any = false;
        for c in cues.as_array().into_iter().flatten().filter(|c| c["type"] == "video") {
            any = true;
            let st = c["stage"].as_str().unwrap_or("");
            if !st.is_empty() && !self.rig["stages"].as_array().is_some_and(|a| a.iter().any(|s| s["id"] == st)) {
                say(&c["id"], "warn", "Leinwand gibt es hier nicht – läuft auf der ersten".into());
            }
        }
        let outs: Vec<&Value> = self.rig["outputs"].as_array().into_iter().flatten().filter(|o| o["on"] == true).collect();
        if any && outs.is_empty() {
            say(&none, "warn", "Bild-Cues, aber kein Bild-Ausgang ist eingerichtet".into());
        }
        for o in outs {
            let name = o["name"].as_str().filter(|n| !n.is_empty()).unwrap_or("Ausgang");
            let Some(p) = self.players.values().find(|p| p["name"] == o["host"] || o["host"] == "") else {
                say(&none, "err", format!("Bild-Ausgang „{name}“: Bildrechner „{}“ ist nicht verbunden", o["host"].as_str().unwrap_or("")));
                continue;
            };
            if let Some(e) = p["status"]["outputs"][o["id"].as_str().unwrap_or("")].as_str().filter(|e| *e != "ok") {
                say(&none, "err", format!("Bild-Ausgang „{name}“: {e}"));
            }
        }
        out
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn aufbau_wird_gerade_gerueckt() {
        let r = clean_rig(&json!({"stages": [{"id": "a", "w": 99999}], "outputs": [
            {"id": "o", "stage": "weg", "src": [0.5, 0, 0.9, 1], "cols": 3, "rows": 2, "grid": [[0, 0]], "turn": 100, "masks": [{"pts": [[0, 0]]}]}]})).unwrap();
        let o = &r["outputs"][0];
        assert_eq!((r["stages"][0]["w"].as_i64(), o["stage"].as_str()), (Some(16384), Some("a")));
        assert_eq!(o["src"], json!([0.5, 0.0, 0.5, 1.0]));
        assert_eq!((o["grid"].as_array().unwrap().len(), &o["grid"][4], &o["turn"]), (6, &json!([0.5, 1.0]), &json!(90)));
        assert_eq!(o["masks"], json!([]));
        assert_eq!(clean_rig(&r).unwrap(), r, "noch einmal ändert nichts");
        assert!(clean_rig(&json!({"stages": []})).is_err());
        assert_eq!(clean_rig(&default_rig()).unwrap(), default_rig());
    }
}
