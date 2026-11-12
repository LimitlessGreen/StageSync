//! Verkabelung der Engine über PipeWire, portiert aus `tools/audio_io.py`: Lautsprecher-Ausgänge und Vorhören auf
//! Wiedergabegeräte, beliebige Quellen auf die Eingänge. Einstellung in `config/audio.json` (Format wie bisher):
//!   {"manage": true, "main": {"node": "<Gerät>", "offset": 0}, "monitor": {"node": "@default"}, "inputs": {"1": "<Knoten>:<Port>"}}
//! Der Server gleicht alle 2 s ab, damit Verbindungen nach einem Engine-Neustart von selbst wiederkommen.
//! Ein echter JACK-Server (Show am WING) wird hier noch nicht verkabelt.

use serde_json::{json, Value};
use std::path::Path;
use std::process::Command;

const MON: (i32, i32) = (23, 24);

pub struct Port {
    pub id: String,
    pub node: String,
    pub label: String,
    pub cls: String,
    pub port: String,
    pub out: bool,
    pub monitor: bool,
}

pub struct Snap {
    pub ports: Vec<Port>,
    pub links: Vec<(String, String)>,
    pub default: String,
}

pub fn snapshot() -> Result<Snap, String> {
    let raw = Command::new("pw-dump").output().map_err(|e| format!("pw-dump: {e}"))?.stdout;
    let all: Value = serde_json::from_slice(&raw).map_err(|e| format!("pw-dump: {e}"))?;
    let s = |v: &Value| v.as_str().unwrap_or("").to_string();
    let mut nodes: Vec<(i64, String, String, String)> = Vec::new();
    let mut ports: Vec<(i64, i64, i64, Port)> = Vec::new(); // (Port, Knoten, Stelle am Knoten, …)
    let mut links: Vec<(i64, i64)> = Vec::new();
    let mut default = String::new();
    for o in all.as_array().cloned().unwrap_or_default() {
        let ty = s(&o["type"]);
        let info = &o["info"];
        let pr = &info["props"];
        let id = o["id"].as_i64().unwrap_or(-1);
        if ty.ends_with(":Node") {
            let name = pr["node.name"].as_str().map(String::from).unwrap_or_else(|| id.to_string());
            let label = ["node.description", "node.nick", "application.name", "node.name"].iter()
                .find_map(|k| pr[*k].as_str().filter(|x| !x.is_empty())).unwrap_or("").to_string();
            nodes.push((id, name, label, s(&pr["media.class"])));
        } else if ty.ends_with(":Port") {
            if pr["format.dsp"].as_str().is_some_and(|f| f.contains("midi")) {
                continue;
            }
            let dir = info["direction"].as_str().or(pr["port.direction"].as_str()).unwrap_or("");
            let mon = match &pr["port.monitor"] {
                Value::Bool(b) => *b,
                v => v.as_str().is_some_and(|x| x.eq_ignore_ascii_case("true")),
            };
            ports.push((id, pr["node.id"].as_i64().unwrap_or(-1), pr["port.id"].as_i64().unwrap_or(0),
                        Port { id: String::new(), node: String::new(), label: String::new(), cls: String::new(),
                               port: s(&pr["port.name"]), out: dir == "output" || dir == "out", monitor: mon }));
        } else if ty.ends_with(":Link") {
            links.push((info["output-port-id"].as_i64().unwrap_or(-1), info["input-port-id"].as_i64().unwrap_or(-1)));
        } else if ty.ends_with(":Metadata") && o["props"]["metadata.name"] == "default" {
            for m in o["metadata"].as_array().cloned().unwrap_or_default() {
                if m["key"] == "default.audio.sink" {
                    if let Some(n) = m["value"]["name"].as_str() {
                        default = n.to_string();
                    }
                }
            }
        }
    }
    ports.sort_by_key(|p| (p.1, p.2));
    let mut by_id = std::collections::HashMap::new();
    let mut out = Vec::new();
    for (pid, nid, _, mut p) in ports {
        let Some(n) = nodes.iter().find(|n| n.0 == nid) else { continue };
        p.node = n.1.clone();
        p.label = n.2.clone();
        p.cls = n.3.clone();
        p.id = format!("{}:{}", p.node, p.port);
        by_id.insert(pid, p.id.clone());
        out.push(p);
    }
    let links = links.iter().filter_map(|(a, b)| Some((by_id.get(a)?.clone(), by_id.get(b)?.clone()))).collect();
    Ok(Snap { ports: out, links, default })
}

/// Name des Engine-Clients: „SuperCollider“ oder nach Neustarts „SuperCollider-NN“ (der jüngste)
fn find_sc(snap: &Snap) -> String {
    let want = format!("out_{}", MON.1);
    snap.ports.iter().filter(|p| p.node.starts_with("SuperCollider") && p.port == want).map(|p| p.node.clone())
        .last().unwrap_or_else(|| "SuperCollider".into())
}

pub fn load_cfg(root: &Path) -> Value {
    std::fs::read_to_string(root.join("config/audio.json")).ok().and_then(|t| serde_json::from_str(&t).ok())
        .unwrap_or_else(|| json!({"manage": true, "main": {"node": "", "offset": 0}, "monitor": {"node": "@default"}, "inputs": {}}))
}

pub fn save_cfg(root: &Path, d: &Value) -> Result<Value, String> {
    let inputs: serde_json::Map<String, Value> = d["inputs"].as_object().map(|m| {
        m.iter().filter(|(k, v)| k.parse::<u32>().is_ok() && v.as_str().is_some_and(|x| !x.is_empty()))
            .map(|(k, v)| (k.clone(), v.clone())).collect()
    }).unwrap_or_default();
    let cfg = json!({"manage": d["manage"].as_bool().unwrap_or(true),
                     "main": {"node": d["main"]["node"].as_str().unwrap_or(""),
                              "offset": d["main"]["offset"].as_i64().unwrap_or(0).max(0)},
                     "monitor": {"node": d["monitor"]["node"].as_str().unwrap_or("")},
                     "inputs": inputs});
    std::fs::write(root.join("config/audio.json"), serde_json::to_string_pretty(&cfg).unwrap()).map_err(|e| e.to_string())?;
    Ok(cfg)
}

/// Wiedergabegeräte: (Knoten, Anzeige, Anschlüsse)
fn sinks(snap: &Snap) -> Vec<(String, String, Vec<String>)> {
    let mut v: Vec<(String, String, Vec<String>)> = Vec::new();
    for p in snap.ports.iter().filter(|p| !p.node.starts_with("SuperCollider") && !p.out && p.cls == "Audio/Sink") {
        match v.iter_mut().find(|s| s.0 == p.node) {
            Some(s) => s.2.push(p.id.clone()),
            None => v.push((p.node.clone(), p.label.clone(), vec![p.id.clone()])),
        }
    }
    v
}

/// Für das Pult: Geräte und Quellen gruppiert, Verbindungen der Engine
pub fn view(root: &Path, n_spk: usize) -> Value {
    let cfg = load_cfg(root);
    let Ok(snap) = snapshot() else {
        return json!({"backend": "off", "cfg": cfg, "sinks": [], "sources": [], "engine": false, "links": [], "default": ""});
    };
    let sc = find_sc(&snap);
    let mut sources: Vec<Value> = Vec::new();
    for p in snap.ports.iter().filter(|p| !p.node.starts_with("SuperCollider") && p.out && !p.monitor) {
        match sources.iter_mut().find(|s| s["node"] == p.node.as_str()) {
            Some(s) => s["ports"].as_array_mut().unwrap().push(json!(p.id)),
            None => sources.push(json!({"node": p.node, "label": p.label,
                                        "kind": if p.cls == "Audio/Source" { "Gerät" } else { "Programm" }, "ports": [p.id]})),
        }
    }
    let pre = format!("{sc}:");
    json!({"backend": "pw", "cfg": cfg, "speakers": n_spk,
           "sinks": sinks(&snap).iter().map(|s| json!({"node": s.0, "label": s.1, "ports": s.2})).collect::<Vec<_>>(),
           "sources": sources, "default": snap.default, "engine": snap.ports.iter().any(|p| p.node == sc),
           "links": snap.links.iter().filter(|l| l.0.starts_with(&pre) || l.1.starts_with(&pre))
               .map(|l| json!([l.0, l.1])).collect::<Vec<_>>()})
}

/// Soll/Ist abgleichen. Gibt die Zahl der Änderungen zurück.
pub fn apply(root: &Path, n_spk: usize) -> Result<usize, String> {
    let cfg = load_cfg(root);
    let snap = snapshot()?;
    let sc = find_sc(&snap);
    if !cfg["manage"].as_bool().unwrap_or(true) || !snap.ports.iter().any(|p| p.node == sc) {
        return Ok(0);
    }
    let sinks = sinks(&snap);
    let mut want: Vec<(String, String)> = Vec::new();
    if let Some(main) = sinks.iter().find(|s| Some(s.0.as_str()) == cfg["main"]["node"].as_str()) {
        let off = cfg["main"]["offset"].as_i64().unwrap_or(0).max(0) as usize;
        for (k, port) in main.2.iter().skip(off).take(n_spk).enumerate() {
            want.push((format!("{sc}:out_{}", k + 1), port.clone()));
        }
    }
    let mn = cfg["monitor"]["node"].as_str().unwrap_or("");
    let mn = if mn == "@default" { snap.default.as_str() } else { mn };
    if let Some(mon) = sinks.iter().find(|s| s.0 == mn && !s.2.is_empty()) {
        want.push((format!("{sc}:out_{}", MON.0), mon.2[0].clone()));
        want.push((format!("{sc}:out_{}", MON.1), mon.2[1.min(mon.2.len() - 1)].clone()));
    }
    for (n, src) in cfg["inputs"].as_object().cloned().unwrap_or_default() {
        if let Some(src) = src.as_str().filter(|s| snap.ports.iter().any(|p| p.id == *s)) {
            want.push((src.to_string(), format!("{sc}:in_{n}")));
        }
    }
    let pre = format!("{sc}:");
    let have: Vec<&(String, String)> = snap.links.iter().filter(|l| l.0.starts_with(&pre) || l.1.starts_with(&pre)).collect();
    let mut n = 0;
    for l in &have {
        if !want.contains(l) {
            Command::new("pw-link").args(["-d", &l.0, &l.1]).output().ok();
            n += 1;
        }
    }
    for l in &want {
        if !have.contains(&l) {
            Command::new("pw-link").args([&l.0, &l.1]).output().ok();
            n += 1;
        }
    }
    Ok(n)
}
