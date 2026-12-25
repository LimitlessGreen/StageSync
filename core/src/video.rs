//! Bildzustand lesen: rechnet aus der Beschreibung des Kerns (`Runner::video_json`), was zu einer Zeit zu sehen ist.
//! `stagevideo` und die Prüfungen benutzen dieselbe Rechnung.

use crate::show::{shape, PIC};
use serde_json::Value;

/// Abspielstelle eines Films
#[derive(Clone, Debug, PartialEq)]
pub struct Play {
    /// zur Zeit `t` steht der Film bei `pos`
    pub t: f64,
    pub pos: f64,
    /// 0 = steht
    pub rate: f64,
    pub end: f64,
    /// Fortsetzung am Ende des Abschnitts
    pub next: Option<f64>,
}

impl Play {
    pub fn parse(v: &Value) -> Option<Play> {
        Some(Play { t: v["t"].as_f64()?, pos: v["pos"].as_f64()?, rate: v["rate"].as_f64()?, end: v["end"].as_f64()?,
                    next: v["next"].as_f64() })
    }

    /// Stelle zur Zeit `t`. Kommt die Meldung über den nächsten Sprung spät, läuft der Film trotzdem richtig weiter.
    pub fn at(&self, t: f64) -> f64 {
        let p = self.pos + (t - self.t) * self.rate;
        match self.next {
            _ if p < self.end => p.max(self.pos.min(self.end)),
            Some(n) if self.rate > 0.0 => n + (p - self.end),
            _ => self.end,
        }
    }
}

/// Wert von `k` (siehe `PIC`) zur Zeit `t`
pub fn value(layer: &Value, k: &str, t: f64) -> f64 {
    let def = PIC.iter().find(|p| p.0 == k).map(|p| p.1).unwrap_or(0.0);
    match &layer["pic"][k] {
        Value::Array(a) => {
            let n = |i: usize| a.get(i).and_then(Value::as_f64).unwrap_or(0.0);
            let x = if n(3) <= 0.0 { 1.0 } else { ((t - n(2)) / n(3)).clamp(0.0, 1.0) };
            n(0) + (n(1) - n(0)) * shape(a.get(4).and_then(Value::as_str).unwrap_or(""), x)
        }
        v => v.as_f64().unwrap_or(def),
    }
}

/// Deckkraft samt Ein- und Ausblenden
pub fn opacity(layer: &Value, t: f64) -> f64 {
    let ramp = |k: &str| {
        let v = &layer[k];
        let (t0, sec) = (v[0].as_f64()?, v[1].as_f64()?);
        Some(if sec <= 0.0 { if t >= t0 { 1.0 } else { 0.0 } } else { ((t - t0) / sec).clamp(0.0, 1.0) })
    };
    let up = ramp("in").unwrap_or(1.0);
    let down = (1.0 - ramp("out").unwrap_or(0.0)) * (1.0 - ramp("kill").unwrap_or(0.0));
    (value(layer, "opacity", t) * up * down).clamp(0.0, 1.0)
}

/// Hilfsprogramm `ffmpeg` oder `ffprobe`: aus dem Ordner von SC80_FFMPEG, neben dem eigenen Programm (Paket), an den üblichen
/// Stellen auf dem Mac (dort kennt ein per Symbol gestartetes Programm Homebrew nicht) oder aus dem Suchpfad
pub fn tool(name: &str) -> std::path::PathBuf {
    let file = format!("{name}{}", std::env::consts::EXE_SUFFIX);
    let mut dirs = Vec::new();
    if let Some(p) = std::env::var_os("SC80_FFMPEG").filter(|p| !p.is_empty()) {
        let p = std::path::PathBuf::from(p);
        if name == "ffmpeg" && p.is_file() {
            return p;
        }
        dirs.extend(p.parent().map(|d| d.to_path_buf()));
        dirs.push(p);
    }
    dirs.extend(std::env::current_exe().ok().and_then(|e| Some(e.parent()?.to_path_buf())));
    if cfg!(target_os = "macos") {
        dirs.extend(["/opt/homebrew/bin", "/usr/local/bin"].map(Into::into));
    }
    dirs.into_iter().map(|d| d.join(&file)).find(|p| p.is_file()).unwrap_or_else(|| file.into())
}
