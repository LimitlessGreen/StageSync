//! Abläufe: aufgezeichnete Steuerbewegungen, portiert aus `engine/show.scd`.
//!
//! Während einer Aufnahme wird jeder Befehl an die Klang-Ebene mit Zeitstempel festgehalten (Objekte, Raum, Szene laden,
//! Master, Mikroports, `/add`, Timeline). Abgespielt werden die Befehle mit denselben Abständen wieder eingespeist.
//! Dateiformat wie im alten Pult: `{"steps":[{"t":<Sekunden ab dem ersten Schritt>,"m":[<Adresse>,<Argumente…>]}]}`.
//! Dateien liest und schreibt der Wirt (`Desk::set_seq`, `HostJob::SaveSeq`).

use crate::show::Val;
use serde_json::{json, Value};
use std::collections::BTreeMap;

const TAPPED: [&str; 7] = ["/obj/", "/room/", "/scene/load", "/master/", "/mic/", "/add", "/tl/"];

#[derive(Clone, Debug, PartialEq)]
pub struct Step {
    pub t: f64,
    pub addr: String,
    pub args: Vec<Val>,
}

struct Run {
    name: String,
    start: f64,
    next: usize,
}

#[derive(Default)]
pub struct Seqs {
    store: BTreeMap<String, Vec<Step>>,
    rec: Option<(String, Vec<Step>)>,
    run: Vec<Run>,
}

/// Namen werden beim Wirt zu Dateinamen
pub fn name_ok(name: &str) -> bool {
    !name.is_empty() && name != "stop" && !name.starts_with('.') && !name.contains(['/', '\\', ':'])
}

fn parse(json: &str) -> Result<Vec<Step>, String> {
    let v: Value = serde_json::from_str(json).map_err(|e| e.to_string())?;
    let num = |x: &Value| x.as_f64().or_else(|| x.as_str().and_then(|s| s.parse().ok())).unwrap_or(0.0);
    let mut steps = Vec::new();
    for st in v.get("steps").and_then(Value::as_array).ok_or("steps fehlt")? {
        let m = st.get("m").and_then(Value::as_array).ok_or("m fehlt")?;
        let Some(addr) = m.first().and_then(Value::as_str) else { continue };
        let args = m[1..].iter().map(|x| match x {
            Value::Number(n) if n.is_i64() => Val::I(n.as_i64().unwrap()),
            Value::Number(n) => Val::F(n.as_f64().unwrap_or(0.0)),
            Value::String(s) => Val::S(s.clone()),
            other => Val::S(other.to_string()),
        }).collect();
        steps.push(Step { t: num(&st["t"]), addr: addr.to_string(), args });
    }
    Ok(steps)
}

fn to_json(steps: &[Step]) -> String {
    let list: Vec<Value> = steps.iter().map(|s| {
        let mut m = vec![json!(s.addr)];
        m.extend(s.args.iter().map(|a| match a {
            Val::I(i) => json!(i),
            Val::F(f) => json!(f),
            Val::S(s) => json!(s),
        }));
        json!({"t": s.t, "m": m})
    }).collect();
    json!({"steps": list}).to_string()
}

impl Seqs {
    /// Ablauf aus einer Datei bekannt machen
    pub fn set(&mut self, name: &str, json: &str) -> Result<(), String> {
        self.store.insert(name.to_string(), parse(json)?);
        Ok(())
    }

    pub fn names(&self) -> Vec<String> {
        self.store.keys().cloned().collect()
    }

    /// Befehl an die Klang-Ebene: während einer Aufnahme festhalten
    pub fn tap(&mut self, addr: &str, args: &[Val], t: f64) {
        if let Some((_, steps)) = self.rec.as_mut() {
            if TAPPED.iter().any(|p| addr.starts_with(p)) {
                steps.push(Step { t, addr: addr.to_string(), args: args.to_vec() });
            }
        }
    }

    pub fn start_rec(&mut self, name: &str) {
        self.rec = Some((name.to_string(), Vec::new()));
    }

    /// Aufnahme beenden: (Name, Datei-Inhalt, Schritte, Dauer) – nichts, wenn kein Befehl kam
    pub fn stop_rec(&mut self) -> Option<(String, String, usize, f64)> {
        let (name, mut steps) = self.rec.take()?;
        let t0 = steps.first()?.t;
        for s in steps.iter_mut() {
            s.t -= t0;
        }
        let (n, dur, json) = (steps.len(), steps.last().unwrap().t, to_json(&steps));
        self.store.insert(name.clone(), steps);
        Some((name, json, n, dur))
    }

    /// Ablauf starten (läuft er schon: von vorn). false = unbekannt
    pub fn play(&mut self, name: &str, now: f64) -> bool {
        self.stop(Some(name));
        match self.store.get(name) {
            None => return false,
            Some(steps) if steps.is_empty() => return true,
            _ => {}
        }
        self.run.push(Run { name: name.to_string(), start: now, next: 0 });
        true
    }

    /// Einen oder alle laufenden Abläufe anhalten
    pub fn stop(&mut self, name: Option<&str>) {
        self.run.retain(|r| name.is_some_and(|n| n != r.name));
    }

    pub fn delete(&mut self, name: &str) -> bool {
        self.stop(Some(name));
        self.store.remove(name).is_some()
    }

    /// Nächster bis `now` fälliger Schritt aller laufenden Abläufe (frühester zuerst), mit seinem Zeitpunkt
    pub fn next_due(&mut self, now: f64) -> Option<(f64, String, Vec<Val>)> {
        let mut best: Option<(f64, usize)> = None;
        for (i, r) in self.run.iter().enumerate() {
            let t = r.start + self.store[&r.name][r.next].t.max(0.0);
            if t <= now && best.map(|b| t < b.0).unwrap_or(true) {
                best = Some((t, i));
            }
        }
        let (t, i) = best?;
        let r = &mut self.run[i];
        let steps = &self.store[&r.name];
        let s = steps[r.next].clone();
        r.next += 1;
        if r.next >= steps.len() {
            self.run.remove(i);
        }
        Some((t, s.addr, s.args))
    }

    pub fn recording(&self) -> Option<&str> {
        self.rec.as_ref().map(|r| r.0.as_str())
    }

    pub fn running(&self) -> Vec<String> {
        self.run.iter().map(|r| r.name.clone()).collect()
    }
}
