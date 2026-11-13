//! Vergleich mit dem alten Pult: dasselbe Szenario wie tools/show_golden.py, aber mit gedachter Zeit.
//! Die Folge aller Ausgaben (Engine, fremde Geräte, MIDI, Meldungen, Zwischenstände) muss mit golden.json übereinstimmen.
use serde_json::{json, Value};
use stagecore::show::{Out, Runner, Val};

fn vals(v: &Value) -> Vec<Val> {
    v.as_array()
        .unwrap()
        .iter()
        .map(|x| match x {
            Value::String(s) => Val::S(s.clone()),
            Value::Number(n) if n.is_i64() => Val::I(n.as_i64().unwrap()),
            Value::Number(n) => Val::F(n.as_f64().unwrap()),
            other => Val::S(other.to_string()),
        })
        .collect()
}

fn args_json(a: &[Val]) -> Value {
    Value::Array(
        a.iter()
            .map(|v| match v {
                Val::I(i) => json!(i),
                Val::F(f) => json!(f),
                Val::S(s) => json!(s),
            })
            .collect(),
    )
}

/// Zahlen als Zahlen vergleichen (1 == 1.0), alles andere genau.
fn same(a: &Value, b: &Value) -> bool {
    match (a, b) {
        (Value::Number(x), Value::Number(y)) => (x.as_f64().unwrap() - y.as_f64().unwrap()).abs() < 1e-9,
        (Value::Array(x), Value::Array(y)) => x.len() == y.len() && x.iter().zip(y).all(|(p, q)| same(p, q)),
        (Value::Object(x), Value::Object(y)) => {
            x.len() == y.len() && x.iter().all(|(k, v)| y.get(k).map(|w| same(v, w)).unwrap_or(false))
        }
        _ => a == b,
    }
}

fn drain(r: &mut Runner, trace: &mut Vec<Value>) {
    for o in r.take_out() {
        match o {
            Out::Engine { addr, args } => trace.push(json!(["eng", addr, args_json(&args)])),
            Out::Osc { host, port, addr, args } => trace.push(json!(["osc", host, port, addr, args_json(&args)])),
            Out::Midi { bytes } => trace.push(json!(["midi", bytes])),
            Out::Log { level, .. } => trace.push(json!(["log", level])),
            Out::Added { .. } | Out::Mirror { .. } => {}
        }
    }
}

#[test]
fn gleiche_ausgaben_wie_das_alte_pult() {
    let dir = concat!(env!("CARGO_MANIFEST_DIR"), "/tests/");
    let scenario: Value = serde_json::from_str(&std::fs::read_to_string(format!("{dir}scenario.json")).unwrap()).unwrap();
    let golden: Value = serde_json::from_str(&std::fs::read_to_string(format!("{dir}golden.json")).unwrap()).unwrap();

    let mut r = Runner::new();
    r.set_library(&golden["library"].to_string()).unwrap();
    let mut now = 0.0;
    let mut trace: Vec<Value> = Vec::new();
    for step in scenario.as_array().unwrap() {
        if let Some(o) = step.get("op") {
            r.command("/show/op", &[Val::S(o.to_string())], false, now);
        } else if let Some(c) = step.get("cmd") {
            r.command(c[0].as_str().unwrap(), &vals(&c[1]), false, now);
        } else if let Some(c) = step.get("mirrored") {
            r.command(c[0].as_str().unwrap(), &vals(&c[1]), true, now);
        } else if let Some(s) = step.get("sleep") {
            now += s.as_f64().unwrap();
            r.tick(now);
        } else if let Some(b) = step.get("standby") {
            r.standby = b.as_bool().unwrap();
        } else if let Some(a) = step.get("remote") {
            r.on_remote(a[0].as_str().unwrap(), a[1].as_str().unwrap(), now);
        } else if let Some(a) = step.get("osc") {
            r.on_osc(a.as_str().unwrap(), now);
        } else if let Some(k) = step.get("trigger") {
            r.on_trigger(k.as_str().unwrap(), now);
        } else if let Some(t) = step.get("tc") {
            r.on_timecode(t[0].as_i64().unwrap(), t[1].as_str().unwrap(), now);
        } else if let Some(label) = step.get("snap") {
            r.tick(now);
            drain(&mut r, &mut trace);
            let st: Value = serde_json::from_str(&r.state_json(now)).unwrap();
            let mut active = r.active_ids();
            active.sort();
            let col = |k: &str| -> Vec<Value> { r.doc["cues"].as_array().unwrap().iter().map(|c| c[k].clone()).collect() };
            trace.push(json!(["snap", label, {
                "playhead": r.playhead, "active": active, "tc": r.tc, "undo": st["undo"],
                "ids": col("id"), "numbers": col("number"), "groups": col("group")}]));
            continue;
        }
        drain(&mut r, &mut trace);
    }

    let want = golden["trace"].as_array().unwrap();
    for (i, (got, want)) in trace.iter().zip(want).enumerate() {
        assert!(same(got, want), "Eintrag {i} weicht ab\n  neu: {got}\n  alt: {want}\n  davor: {}",
                if i > 0 { trace[i - 1].to_string() } else { String::new() });
    }
    assert_eq!(trace.len(), want.len(), "Anzahl der Einträge");
    // Bewusste Abweichung: eine abgelehnte Änderung (hier der Cue mit unbekannter Art) wird im Kern ganz zurückgenommen;
    // das alte Pult zählt dabei trotzdem die nächste Cue-Nummer hoch. Deshalb "next" nicht vergleichen.
    let mut doc: Value = serde_json::from_str(&r.doc_json()).unwrap();
    let mut old = golden["doc"].clone();
    doc["next"] = Value::Null;
    old["next"] = Value::Null;
    assert_eq!(golden["doc"]["next"].as_i64().unwrap() - 1, r.doc["next"].as_i64().unwrap());
    let golden = json!({"doc": old});
    assert!(same(&doc, &golden["doc"]), "Show-Datei weicht ab\n  neu: {doc}\n  alt: {}", golden["doc"]);
}

/// Probe eines Ziels (`/show/patchtest`): MA3-Kommandozeile an das Ziel, ohne Cue; im Mitlauf und ohne Ziel nichts.
#[test]
fn probe_an_ein_ziel() {
    let mut r = Runner::new();
    let osc = |r: &mut Runner| -> Vec<Value> {
        r.take_out()
            .into_iter()
            .filter_map(|o| match o {
                Out::Osc { host, port, addr, args } => Some(json!([host, port, addr, args_json(&args)])),
                _ => None,
            })
            .collect()
    };
    let set = json!({"op": "settings", "patch": {"patches": [
        {"id": "ma", "name": "MA3", "host": "10.0.0.5", "port": 8000, "prefix": "/gma3/"},
        {"id": "roh", "name": "ohne", "host": "10.0.0.6", "port": 9000, "prefix": ""}]}});
    r.command("/show/op", &[Val::S(set.to_string())], false, 0.0);
    r.take_out();
    let cues = r.doc["cues"].as_array().map(|a| a.len());

    r.command("/show/patchtest", &[Val::S("ma".into()), Val::S("Go+ Sequence 1".into())], false, 1.0);
    assert_eq!(osc(&mut r), vec![json!(["10.0.0.5", 8000, "/gma3/cmd", ["Go+ Sequence 1"]])]);
    r.command("/show/patchtest", &[Val::S("roh".into()), Val::S("Off Sequence 1".into())], false, 1.0);
    assert_eq!(osc(&mut r), vec![json!(["10.0.0.6", 9000, "/cmd", ["Off Sequence 1"]])]);

    r.command("/show/patchtest", &[Val::S("fehlt".into()), Val::S("Go+".into())], false, 1.0);
    r.command("/show/patchtest", &[Val::S("ma".into()), Val::S("  ".into())], false, 1.0);
    assert!(osc(&mut r).is_empty());
    r.standby = true;
    r.command("/show/patchtest", &[Val::S("ma".into()), Val::S("Go+".into())], false, 1.0);
    assert!(osc(&mut r).is_empty());
    assert_eq!(r.doc["cues"].as_array().map(|a| a.len()), cues);
}
