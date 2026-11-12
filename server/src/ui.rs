//! Meldungen an die Bedienplätze in der Form des alten Pults (`/setup/…`, `/state/…` aus `engine/live.scd`),
//! gebaut aus dem Zustand des Kerns.

use crate::net::msg;
use serde_json::{json, Value};

const SYNTH_SOURCES: [(&str, &str); 7] = [
    ("src_loco", "Dampflok (Simulation)"), ("src_bigben", "Big Ben"), ("src_engine", "Dampfmaschine (synth.)"),
    ("src_waves", "Wellen (synth.)"), ("src_gulls", "Möwen (synth.)"), ("src_bell", "Schiffsglocke (synth.)"),
    ("src_whistle", "Dampfpfeife (synth.)"),
];

/// Wahrheitswerte als 0/1, wie sie das Pult erwartet
fn n(v: &Value) -> Value {
    match v {
        Value::Bool(b) => json!(*b as i32),
        Value::Null => json!(0),
        other => other.clone(),
    }
}

fn r2(v: &Value) -> Value {
    v.as_f64().map(|x| json!((x * 100.0).round() / 100.0)).unwrap_or_else(|| n(v))
}

pub struct SetupIn<'a> {
    pub layout: &'a Value,
    pub library: &'a Value,
    pub scenes: Vec<String>,
    pub seqs: Vec<String>,
    pub rooms: Vec<String>,
    pub inputs: i32,
    pub fx: bool,
    pub plugins: &'a Value,
}

/// (Adresse, Nachricht) – der Wirt schickt nur, was sich geändert hat
pub fn setup(s: &SetupIn) -> Vec<(&'static str, String)> {
    let strs = |v: &[String]| v.iter().map(|x| json!(x)).collect::<Vec<_>>();
    let spk: Vec<Value> = s.layout["speakers"].as_array().map(|a| {
        a.iter().flat_map(|sp| [sp["name"].clone(), sp["x"].clone(), sp["y"].clone(), sp["role"].clone()]).collect()
    }).unwrap_or_default();
    // erst die importierten Aufnahmen (nach Namen), dann die synthetischen Quellen
    let mut lib: Vec<(String, String, String)> = s.library["sounds"].as_object().map(|m| {
        m.iter().map(|(id, e)| (e["name"].as_str().unwrap_or(id).to_string(), format!("lib:{id}"),
                                e["mode"].as_str().unwrap_or("loop").to_string())).collect()
    }).unwrap_or_default();
    lib.sort();
    let mut src: Vec<Value> = lib.into_iter().flat_map(|(name, id, mode)| [json!(id), json!(name), json!(mode)]).collect();
    src.extend(SYNTH_SOURCES.iter().flat_map(|(d, name)| [json!(d), json!(name), json!("synth")]));
    vec![
        ("/setup/speakers", msg("/setup/speakers", spk)),
        ("/setup/sources", msg("/setup/sources", src)),
        ("/setup/scenes", msg("/setup/scenes", strs(&s.scenes))),
        ("/setup/seqs", msg("/setup/seqs", strs(&s.seqs))),
        ("/setup/rooms", msg("/setup/rooms", strs(&s.rooms))),
        ("/setup/inputs", msg("/setup/inputs", vec![json!(s.inputs), json!(s.fx as i32)])),
        ("/setup/plugins", msg("/setup/plugins", vec![json!(s.plugins.to_string())])),
    ]
}

/// Laufender Zustand (10-mal je Sekunde): Objekte, Lautsprecher, Kopfzeile, Lok, Big Ben, Timeline
pub fn state(st: &Value, cpu: f64) -> Vec<String> {
    let objs = st["objects"].as_array().cloned().unwrap_or_default();
    let mut out = Vec::new();
    let flat: Vec<Value> = objs.iter().flat_map(|o| {
        [o["id"].clone(), o["src"].clone(), o["kind"].clone(), r2(&o["x"]), r2(&o["y"]), o["gain"].clone(),
         o["density"].clone(), n(&o["mute"]), n(&o["trigger"]), o["width"].clone(), o["rev"].clone(), o["lpf"].clone(),
         o["hpf"].clone(), o["pitch"].clone(), o["lfe"].clone(), o["mode"].clone(), o["doppler"].clone()]
    }).collect();
    out.push(msg("/state/objs", flat));
    let spk = st["speakers"].as_array().cloned().unwrap_or_default();
    let col = |k: &str| spk.iter().map(|s| n(&s[k])).collect::<Vec<_>>();
    out.push(msg("/state/spk", [col("trim"), col("mute"), col("test")].concat()));
    out.push(msg("/state/meta", vec![
        st["scene"].as_str().map(|s| json!(s)).unwrap_or(json!("none")), st["room"].clone(), st["master"].clone(),
        st["monitor"].clone(), st["monPos"][0].clone(), st["monPos"][1].clone(), json!((cpu * 10.0).round() / 10.0)]));
    for o in &objs {
        let lc = &o["loco"];
        if lc.is_object() {
            out.push(msg("/state/loco", vec![
                o["id"].clone(), r2(&lc["speed"]), n(&lc["reg"]), n(&lc["cutoff"]), n(&lc["brake"]), n(&lc["cocks"]),
                n(&lc["safety"]), n(&lc["injector"]), n(&lc["physics"]), n(&lc["track"]), n(&lc["dir"]), n(&lc["target"]),
                n(&lc["sampleMix"]), n(&lc["samples"])]));
        }
        let b = &o["bigben"];
        if b.is_object() {
            out.push(msg("/state/bigben", vec![
                o["id"].clone(), b["anlass"].clone(), b["h"].clone(), b["m"].clone(), b["muffle"].clone(), b["tempo"].clone(),
                n(&b["running"]), b["clock"].clone(), b["mode"].clone(), n(&b["samples"]), n(&b["split"]),
                n(&b["orbit"]["on"]), b["orbit"]["r"].clone(), b["orbit"]["v"].clone()]));
        }
    }
    let tl = &st["tl"];
    out.push(msg("/state/tl", vec![r2(&tl["t"]), tl["len"].clone(), n(&tl["playing"])]));
    out
}

/// Mitschnitt und Abläufe: Bit 0 Mehrkanal, Bit 1 binaural; Name der laufenden Aufnahme; laufende Abläufe
pub fn show_io(io: &Value) -> String {
    let mut a = vec![io["rec"].clone(), io["seqRec"].clone()];
    a.extend(io["seqRun"].as_array().cloned().unwrap_or_default());
    msg("/state/show", a)
}
