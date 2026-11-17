//! Effekte: VST3-Plugins über die scsynth-Erweiterung VSTPlugin (IEM), portiert aus `engine/fx.scd` / `fx_vst.scd`.
//! Nur nativ – SuperSonic im Browser kennt die Erweiterung nicht.
//!
//! Gesteuert wird über `/u_cmd <Knoten> <UGen-Stelle> /open|/set|/vis|/close|/program_read|/program_write|/param_query`.
//! Antworten von scsynth (`/vst_open`, `/vst_param`, `/vst_auto`) reicht der Wirt über `Stage::engine_reply` herein.
//! Die Plugin-Liste schreibt scsynth bei `/cmd /vst_search` in eine Datei; deren Inhalt übergibt der Wirt mit
//! `Stage::set_plugins`. Parameternamen stammen aus dieser Liste.

use crate::osc::{self, Arg};
use serde_json::{json, Value};

/// so viele Regler je Plugin gehen an die Bedienplätze (der Rest über das Plugin-Fenster)
pub const MAX_PARAMS: usize = 256;

#[derive(Clone, Debug, Default)]
pub struct PluginInfo {
    pub key: String,
    pub name: String,
    pub vendor: String,
    pub category: String,
    pub editor: bool,
    pub synth: bool,
    /// Zahl der Eingangsbusse; ab 2 kann der Plugin-Knoten einen Sidechain liefern
    pub inputs: usize,
    pub params: Vec<String>,
}

/// Suchergebnis von `/vst_search` (Format von VSTPlugin: `[plugins] n=…`, je Plugin `[plugin]`, `[parameters]`, `[keys]`)
pub fn parse_plugins(text: &str) -> Vec<PluginInfo> {
    let mut out = Vec::new();
    let mut lines = text.lines().map(str::trim).filter(|l| !l.is_empty() && !l.starts_with('#')).peekable();
    let count = |l: Option<&str>| l.and_then(|x| x.strip_prefix("n=")).and_then(|x| x.trim().parse::<usize>().ok()).unwrap_or(0);
    let mut cur: Option<PluginInfo> = None;
    while let Some(l) = lines.next() {
        match l {
            "[plugin]" => cur = Some(PluginInfo::default()),
            "[parameters]" => {
                let n = count(lines.next());
                let names: Vec<String> =
                    (0..n).filter_map(|_| lines.next()).map(|x| x.split(',').next().unwrap_or("").trim().to_string()).collect();
                if let Some(p) = cur.as_mut() {
                    p.params = names;
                }
            }
            "[inputs]" => {
                let n = count(lines.next());
                for _ in 0..n {
                    lines.next();
                }
                if let Some(p) = cur.as_mut() {
                    p.inputs = n;
                }
            }
            "[outputs]" | "[programs]" => {
                let n = count(lines.next());
                for _ in 0..n {
                    lines.next();
                }
            }
            "[keys]" => {
                let n = count(lines.next());
                let keys: Vec<&str> = (0..n).filter_map(|_| lines.next()).collect();
                if let Some(mut p) = cur.take() {
                    p.key = keys.first().map(|k| k.to_string()).unwrap_or_else(|| p.name.clone());
                    out.push(p);
                }
            }
            _ => {
                if let (Some(p), Some((k, v))) = (cur.as_mut(), l.split_once('=')) {
                    let v = v.trim().to_string();
                    match k.trim() {
                        "name" => p.name = v,
                        "vendor" => p.vendor = v,
                        "category" => p.category = v,
                        "flags" => {
                            let f = u64::from_str_radix(&v, 16).unwrap_or(0);
                            p.editor = f & 1 != 0;
                            p.synth = f & 2 != 0;
                        }
                        _ => {}
                    }
                }
            }
        }
    }
    out
}

/// Ein Plugin in einer Kette
#[derive(Clone, Debug)]
pub struct Fx {
    pub fid: String,
    pub key: String,
    pub mix: f64,
    pub bypass: f64,
    pub node: i32,
    pub ready: bool,
    pub failed: bool,
    pub editor: bool,
    pub names: Vec<String>,
    pub vals: Vec<f64>,
    /// Werte seit dem letzten Speichern geändert
    pub dirty: bool,
    /// nach dem Öffnen zu ladendes Preset
    pub preset: Option<String>,
    /// vom Plugin gemeldete Verzögerung in Samples (`/vst_latency`)
    pub latency: f64,
    /// weitere Instanzen desselben Plugins, je Stimme eine (Plugin-Knoten „je Stimme“); sie folgen `node`
    pub mirrors: Vec<Mirror>,
    /// im Plugin-Fenster zuletzt bewegte Regler (neueste zuerst) – Vorschlag zum Freigeben
    pub touched: Vec<usize>,
}

/// Instanz eines Plugins für eine einzelne Stimme
#[derive(Clone, Debug)]
pub struct Mirror {
    pub voice: String,
    pub node: i32,
    pub ready: bool,
}

/// Effektkette eines Objekts, des Raums oder eines Effekt-Knotens im Ton-Graphen
#[derive(Clone, Debug, Default)]
pub struct Chain {
    pub fx: Vec<Fx>,
    /// eigene Gruppe (Objekt, Ton-Knoten); der Raum hängt hinter dem Hall
    pub grp: Option<i32>,
}

impl Chain {
    pub fn find(&mut self, fid: &str) -> Option<&mut Fx> {
        self.fx.iter_mut().find(|f| f.fid == fid)
    }

    pub fn state(&self) -> Value {
        Value::Array(self.fx.iter().map(|f| json!({
            "fid": f.fid, "key": f.key, "name": f.key.trim_end_matches(".vst3"), "mix": f.mix, "bypass": f.bypass,
            "ready": f.ready, "failed": f.failed, "editor": f.editor, "nparams": f.names.len(),
            "latency": f.latency, "voices": f.mirrors.len(), "touched": f.touched,
            "params": f.names.iter().take(MAX_PARAMS).enumerate()
                .map(|(i, n)| json!([n, f.vals.get(i).copied().unwrap_or(0.0)])).collect::<Vec<_>>()
        })).collect())
    }

    /// Beschreibung für die Szenen-Datei; mit `dir` die Preset-Dateien `<dir>/<name>_<fid>.vstpreset`
    pub fn data(&self, name: &str, dir: Option<&str>) -> Value {
        Value::Array(self.fx.iter().map(|f| {
            let mut d = json!({"fid": f.fid, "key": f.key, "mix": f.mix, "bypass": f.bypass});
            if let Some(dir) = dir {
                d["preset"] = json!(preset_path(dir, name, &f.fid));
            }
            d
        }).collect())
    }
}

pub fn preset_path(dir: &str, holder: &str, fid: &str) -> String {
    format!("{}/{}_{}.vstpreset", dir.trim_end_matches('/'), holder.replace(':', "_"), fid)
}

/// `/u_cmd <node> <ugen> <cmd> args…`
pub fn u_cmd(node: i32, ugen: i32, cmd: &str, args: &[Arg]) -> Vec<u8> {
    let mut a = vec![Arg::I(node), Arg::I(ugen), Arg::S(cmd)];
    a.extend_from_slice(args);
    osc::msg("/u_cmd", &a)
}
