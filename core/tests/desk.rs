//! Pult als Ganzes: Cue-Liste treibt die Klang-Ebene, heraus kommen scsynth-Befehle.
use serde_json::json;
use stagecore::desk::Desk;
use stagecore::show::Val;
use stagecore::stage::{Config, Layout};

const LAYOUT: &str = r#"{"listener":[0,24],"speakers":[
 {"name":"L","x":-13.5,"y":-1,"role":"main"},{"name":"C","x":0,"y":-1,"role":"main"},{"name":"R","x":13.5,"y":-1,"role":"main"},
 {"name":"SL","x":-14.5,"y":24,"role":"surr"},{"name":"SR","x":14.5,"y":24,"role":"surr"},{"name":"SUB","x":0,"y":1,"role":"sub"}]}"#;
const LIB: &str = r#"{"sounds":{
 "pfiff":{"mode":"oneshot","channels":1,"gain_db":0,"seconds":2.0,"files":["pfiff/01.wav"]},
 "atmo":{"mode":"loop","channels":2,"gain_db":-3,"seconds":30,"files":["atmo/01.wav"]},
 "rufe":{"mode":"scatter","channels":1,"gain_db":0,"seconds":1,"files":["rufe/01.wav","rufe/02.wav","rufe/03.wav"]}}}"#;

/// (Zeit, Adresse, erste Zeichenkette der Argumente)
fn decode(ev: &[stagecore::Event]) -> Vec<(f64, String, String)> {
    ev.iter()
        .map(|e| {
            let end = e.msg.iter().position(|b| *b == 0).unwrap();
            let addr = String::from_utf8_lossy(&e.msg[..end]).to_string();
            let tags_at = (end / 4 + 1) * 4;
            let tags_end = tags_at + e.msg[tags_at..].iter().position(|b| *b == 0).unwrap();
            let tags = &e.msg[tags_at + 1..tags_end];
            let data = (tags_end / 4 + 1) * 4;
            let first = if tags.first() == Some(&b's') {
                let n = e.msg[data..].iter().position(|b| *b == 0).unwrap();
                String::from_utf8_lossy(&e.msg[data..data + n]).to_string()
            } else {
                String::new()
            };
            (e.t, addr, first)
        })
        .collect()
}

fn desk() -> Desk {
    let mut d = Desk::new(Layout::parse(LAYOUT).unwrap(), Config { spk_bus: 0, mon_bus: 22, first_private: 36 }, 7);
    d.set_library(LIB).unwrap();
    d.stage.start(0.0);
    d
}

fn count(ev: &[(f64, String, String)], addr: &str, first: &str) -> usize {
    ev.iter().filter(|e| e.1 == addr && e.2 == first).count()
}

#[test]
fn aufbau_der_engine() {
    let mut d = desk();
    let ev = decode(&d.advance(0.0));
    assert_eq!(count(&ev, "/g_new", ""), 6);
    for def in ["fdn", "align", "sub", "master", "monitor", "agDiffuse"] {
        assert_eq!(count(&ev, "/s_new", def), 1, "{def}");
    }
}

#[test]
fn audio_cue_spielt_einzelton_und_raeumt_auf() {
    let mut d = desk();
    d.advance(0.0);
    let op = json!({"op": "add", "cue": {"type": "audio", "src": "lib:pfiff", "x": -5, "y": -4}}).to_string();
    d.command("/show/op", &[Val::S(op)], 1.0);
    d.command("/show/go", &[], 1.0);
    let ev = decode(&d.advance(1.0));
    assert_eq!(d.take_loads().len(), 1, "ein Mono-Puffer");
    assert_eq!(count(&ev, "/s_new", "smp_shot"), 1);
    assert_eq!(count(&ev, "/s_new", "spatSP"), 1, "Aufnahmen außer Schleifen laufen zweikanalig");
    assert!(d.runner.is_active("c1"));
    // nach 2 s ist der Einzelton zu Ende: Objekt ausblenden, danach Quelle freigeben
    let ev = decode(&d.advance(3.2));
    assert!(!d.runner.is_active("c1"));
    assert_eq!(count(&ev, "/n_set", ""), 1, "Ausblenden: {ev:?}");
    assert!((ev[0].0 - 3.0).abs() < 1e-9);
    let ev = decode(&d.advance(4.0));
    assert_eq!(count(&ev, "/n_free", ""), 1);
    assert!((ev[0].0 - 3.5).abs() < 1e-9, "frei nach Ausblendzeit + 0,3 s");
}

#[test]
fn szene_gestreute_rufe_bewegung_und_panic() {
    let mut d = desk();
    d.advance(0.0);
    let scene = json!({"room": "salon", "objects": [
        {"id": "a", "src": "lib:atmo", "x": -8, "y": 5, "gain": -6, "width": 4},
        {"id": "r", "src": "lib:rufe", "x": 6, "y": -10, "density": 1.0},
        {"id": "m", "src": "src_mic", "kind": "mic", "x": 0, "y": -3, "ch": 2}]});
    d.stage.set_scene("s", &scene.to_string());
    d.command("/scene/load", &[Val::S("s".into()), Val::F(1.0)], 0.5);
    let ev = decode(&d.advance(0.5));
    assert_eq!(d.take_loads().len(), 2 + 3, "Stereo-Schleife zwei Puffer, drei Mono-Rufe");
    assert_eq!(count(&ev, "/s_new", "smp_loop"), 1);
    assert_eq!(count(&ev, "/s_new", "spatSW"), 1, "Stereo + Breite");
    assert_eq!(count(&ev, "/s_new", "spatMic"), 1);
    // Dichte 1 → etwa 3 Rufe je Sekunde (unregelmäßig)
    let shots = count(&decode(&d.advance(20.5)), "/s_new", "smp_shot");
    assert!((35..=90).contains(&shots), "{shots} Rufe in 20 s");
    d.command("/obj/r/density", &[Val::F(0.0)], 20.5);
    assert_eq!(count(&decode(&d.advance(40.0)), "/s_new", "smp_shot"), 0, "Dichte 0 = Ruhe");
    // Bewegung: 2 s mit 30 Schritten je Sekunde
    d.command("/obj/a/move", &[Val::F(8.0), Val::F(5.0), Val::F(2.0)], 40.0);
    let ev = decode(&d.advance(43.0));
    assert_eq!(count(&ev, "/n_setn", ""), 60 * 2, "je Schritt Laufzeiten und Pegel");
    let st: serde_json::Value = serde_json::from_str(&d.stage.state_json()).unwrap();
    assert_eq!(st["objects"][0]["x"], 8.0);
    assert_eq!(st["room"], "salon");
    // Alles aus lässt das Mikro stehen
    d.command("/show/panic", &[Val::F(1.0)], 43.0);
    d.advance(45.0);
    let st: serde_json::Value = serde_json::from_str(&d.stage.state_json()).unwrap();
    let ids: Vec<&str> = st["objects"].as_array().unwrap().iter().map(|o| o["id"].as_str().unwrap()).collect();
    assert_eq!(ids, ["m"]);
    // gespeicherte Szene lässt sich wieder laden
    let saved = d.stage.scene_data(true).to_string();
    d.stage.apply_scene(&saved, 0.5, 46.0).unwrap();
}

#[test]
fn steuergraph_bewegt_objekte_und_folgt_der_timeline() {
    let mut d = desk();
    d.advance(0.0);
    // Kreisbahn um (0, 10), Radius 5, 4 s je Umlauf; Raum-Hall folgt einer Kurve über die Timeline
    let scene = json!({"objects": [{"id": "a", "src": "lib:atmo", "x": 0, "y": 0}],
        "graph": {"len": 10, "nodes": [
            {"id": "o", "type": "orbit", "p": {"cx": 0, "cy": 10, "rx": 5, "ry": 5, "period": 4}},
            {"id": "k", "type": "curve", "p": {"keys": [[0, 1], [5, 3]]}}],
          "links": [{"from": ["o", "pos"], "to": ["obj:a", "pos"]}, {"from": ["k", "val"], "to": ["room", "t60"]},
                    {"from": ["o", "pos"], "to": ["obj:fehlt", "pos"]}]}});
    d.stage.set_scene("g", &scene.to_string());
    d.command("/scene/load", &[Val::S("g".into()), Val::F(0.5)], 0.0);
    d.advance(1.0);
    let pos = |d: &Desk| {
        let st: serde_json::Value = serde_json::from_str(&d.stage.state_json()).unwrap();
        (st["objects"][0]["x"].as_f64().unwrap(), st["objects"][0]["y"].as_f64().unwrap(), st["tl"]["t"].as_f64().unwrap())
    };
    let (x, y, t) = pos(&d);
    assert!((t - 1.0).abs() < 0.05, "Timeline läuft: {t}");
    assert!((x - 5.0).abs() < 0.2 && (y - 10.0).abs() < 0.2, "Viertelumlauf nach 1 s: {x} {y}");
    // Hall-Kurve: bei t ≈ 2,5 liegt sie bei 2 → /n_set an den Hall
    let ev = decode(&d.advance(2.5));
    assert!(ev.iter().any(|e| e.1 == "/n_set"), "Hall folgt der Kurve");
    // angehalten steht alles, auch der Graph
    d.command("/tl/play", &[Val::I(0)], 2.5);
    let before = pos(&d);
    let ev = decode(&d.advance(5.0));
    assert!(ev.is_empty(), "angehalten keine Befehle: {}", ev.len());
    assert_eq!(pos(&d), before);
    d.command("/tl/play", &[Val::I(1)], 5.0);
    d.command("/tl/seek", &[Val::F(9.0)], 5.0);
    d.advance(6.5);
    assert!(pos(&d).2 < 1.0, "Schleife über das Ende");
    // neues Dokument vom Bedienplatz; der Stand der Bahn bleibt erhalten, weil Kennung und Typ gleich sind
    let doc = json!({"len": 20, "nodes": [{"id": "o", "type": "orbit", "p": {"cx": 0, "cy": 10, "rx": 1, "ry": 1, "period": 4}}],
                     "links": [{"from": ["o", "pos"], "to": ["obj:a", "pos"]}]});
    d.command("/graph/set", &[Val::S(doc.to_string()), Val::S("ui1".into())], 6.5);
    d.advance(7.0);
    let (x, y, _) = pos(&d);
    assert!(((x * x) + (y - 10.0) * (y - 10.0)).sqrt() - 1.0 < 0.05, "kleiner Kreis: {x} {y}");
    assert!(d.stage.graph.dirty && d.stage.graph.tag == "ui1");
    assert_eq!(d.stage.scene_data(false)["graph"]["len"], 20.0);
    // Alles aus leert den Graphen
    d.command("/panic", &[Val::F(0.1)], 7.0);
    assert!(d.stage.graph.is_empty());
}

fn state(d: &Desk) -> serde_json::Value {
    serde_json::from_str(&d.stage.state_json()).unwrap()
}

fn obj<'a>(st: &'a serde_json::Value, id: &str) -> &'a serde_json::Value {
    st["objects"].as_array().unwrap().iter().find(|o| o["id"] == id).unwrap()
}

#[test]
fn lok_faehrt_auf_der_strecke() {
    let mut d = desk();
    d.stage.set_loco_samples(&["loco/chuff/a.wav".into()]);
    d.advance(0.0);
    d.command("/add", &[Val::S("src_loco".into()), Val::F(-6.0), Val::F(-8.0), Val::F(0.0)], 0.0);
    assert_eq!(d.take_loads().len(), 1, "Auspuffschlag geladen");
    for (k, v) in [("reg", 0.85), ("cutoff", 0.9), ("track", 1.0)] {
        d.command("/obj/loco1/loco", &[Val::S(k.into()), Val::F(v)], 0.0);
    }
    let ev = decode(&d.advance(10.0));
    let st = state(&d);
    let lc = &obj(&st, "loco1")["loco"];
    assert!(lc["speed"].as_f64().unwrap() > 3.0, "{lc}");
    assert!(obj(&st, "loco1")["x"].as_f64().unwrap() > 5.0);
    assert_eq!(obj(&st, "loco1")["y"], -8.0, "fährt auf der Spurhöhe");
    assert!(count(&ev, "/n_set", "") > 250, "Tempo geht 30-mal pro Sekunde an die Quelle");
    // Pfeife und Spurwechsel per Verschieben
    d.command("/obj/loco1/whistle", &[Val::I(1)], 10.0);
    d.command("/obj/loco1/pos", &[Val::F(0.0), Val::F(3.0)], 10.0);
    d.advance(11.0);
    let st = state(&d);
    assert_eq!(obj(&st, "loco1")["y"], 3.0);
    assert_eq!(obj(&st, "loco1")["loco"]["whistle"], 1.0);
    // gespeichert und wieder geladen: Zustand der Lok bleibt
    let saved = d.stage.scene_data(false);
    assert_eq!(saved["objects"][0]["loco"]["reg"], 0.85);
    d.stage.set_scene("l", &saved.to_string());
    d.command("/scene/load", &[Val::S("l".into())], 12.0);
    d.advance(12.5);
    let st = state(&d);
    assert_eq!(obj(&st, "loco1")["loco"]["cutoff"], 0.9);
}

#[test]
fn big_ben_laeutet_trennt_kreist_und_daempft() {
    let mut d = desk();
    let files: Vec<String> = (0..5).map(|i| format!("bigben/b{i}.wav")).chain((0..5).map(|i| format!("bigben/r{i}.wav"))).collect();
    d.stage.set_bigben_samples(&files);
    d.advance(0.0);
    d.command("/add", &[Val::S("src_bigben".into()), Val::F(0.0), Val::F(-20.0), Val::F(0.0)], 0.0);
    assert_eq!(d.take_loads().len(), 10);
    let bb = |a: &[&str]| -> Vec<Val> {
        a.iter().map(|x| x.parse::<f64>().map(Val::F).unwrap_or(Val::S(x.to_string()))).collect()
    };
    d.command("/obj/bigben1/bigben", &bb(&["play", "voll", "3"]), 1.0);
    let ev = decode(&d.advance(60.0));
    assert_eq!(count(&ev, "/s_new", "bb_smp"), 16 + 3, "vier Viertel + 3 Stundenschläge aus der Aufnahme");
    assert_eq!(state(&d)["objects"][0]["bigben"]["running"], false);
    // Hybrid: Synthese + Anschlag aus der Aufnahme
    d.command("/obj/bigben1/bigben", &bb(&["mode", "hybrid"]), 60.0);
    d.command("/obj/bigben1/bigben", &bb(&["strike", "2", "0.8"]), 60.0);
    assert_eq!(count(&decode(&d.advance(60.1)), "/s_new", "bb_smp"), 1);
    // getrennt: fünf Glocken-Objekte, die Synthese schreibt in deren Busse
    d.command("/obj/bigben1/bigben", &bb(&["orbit", "1", "10", "90"]), 61.0);
    let st = state(&d);
    assert_eq!(st["objects"].as_array().unwrap().len(), 6);
    let p0 = (obj(&st, "bigben1_glocke1")["x"].as_f64().unwrap(), obj(&st, "bigben1_glocke1")["y"].as_f64().unwrap());
    d.advance(62.0);
    let st = state(&d);
    let p1 = (obj(&st, "bigben1_glocke1")["x"].as_f64().unwrap(), obj(&st, "bigben1_glocke1")["y"].as_f64().unwrap());
    assert!((p1.0 * p1.0 + (p1.1 + 20.0) * (p1.1 + 20.0)).sqrt() - 10.0 < 0.01, "Kreis mit 10 m um Big Ben: {p1:?}");
    assert_ne!(p0, p1, "kreist");
    // Abdämpfen: Steuerbus an, nach 1,2 s wieder aus
    d.command("/obj/bigben1/bigben", &bb(&["play", "probe"]), 62.0);
    d.command("/obj/bigben1/bigben", &bb(&["damp"]), 62.5);
    let ev = decode(&d.advance(64.0));
    assert_eq!(count(&ev, "/c_set", ""), 2);
    assert_eq!(state(&d)["objects"][0]["bigben"]["running"], false);
    // Szene mit getrennten, kreisenden Glocken speichern und wieder laden
    let saved = d.stage.scene_data(false);
    d.stage.set_scene("b", &saved.to_string());
    d.command("/scene/load", &[Val::S("b".into()), Val::F(0.5)], 65.0);
    d.advance(66.0);
    let st = state(&d);
    assert_eq!(st["objects"].as_array().unwrap().len(), 6);
    assert_eq!(obj(&st, "bigben1")["bigben"]["orbit"]["on"], true);
    assert_eq!(obj(&st, "bigben1")["bigben"]["mode"], "hybrid");
    // Big Ben entfernen nimmt die Glocken mit
    d.command("/obj/bigben1/remove", &[Val::F(0.5)], 66.0);
    assert!(state(&d)["objects"].as_array().unwrap().is_empty());
}

#[test]
fn ton_graph_routet_ueber_hall_und_echo() {
    let mut d = desk();
    d.advance(0.0);
    let scene = json!({"objects": [{"id": "a", "src": "lib:atmo", "x": 0, "y": 0}, {"id": "b", "src": "src_bell", "x": 5, "y": 0}],
        "graph": {"nodes": [{"id": "v", "type": "verb", "p": {"t60": 4}}, {"id": "e", "type": "echo"},
                            {"id": "l", "type": "lfo", "p": {"min": 0.2, "max": 0.8, "period": 2}}],
          "links": [{"from": ["obj:a", "snd"], "to": ["v", "snd"]}, {"from": ["v", "snd"], "to": ["e", "snd"]},
                    {"from": ["e", "snd"], "to": ["obj:b", "snd"]}, {"from": ["e", "snd"], "to": ["out", "snd"]},
                    {"from": ["obj:b", "snd"], "to": ["room", "snd"]}, {"from": ["l", "val"], "to": ["e", "mix"]}]}});
    d.stage.set_scene("t", &scene.to_string());
    d.command("/scene/load", &[Val::S("t".into()), Val::F(0.5)], 0.0);
    let ev = decode(&d.advance(0.0));
    assert_eq!(count(&ev, "/s_new", "agVerb"), 1);
    assert_eq!(count(&ev, "/s_new", "agEcho"), 1);
    assert_eq!(count(&ev, "/s_new", "agPatch"), 5, "a→Hall, Hall→Echo, Echo→b, Echo→diffus, a→Bühne (alte Szene ergänzt)");
    assert_eq!(count(&ev, "/s_new", "agPatchMono"), 1, "b → Raumhall");
    assert_eq!(count(&ev, "/s_new", "spatSP"), 3, "a (zweikanalig) wechselt auf den Graph-Eingang, b wird dafür zweikanalig");
    // Hall vor Echo: Gruppen in Verarbeitungsreihenfolge
    let tails: Vec<usize> = ev.iter().enumerate().filter(|e| e.1 .1 == "/g_tail").map(|e| e.0).collect();
    assert_eq!(tails.len(), 2);
    // Regler aus dem Steuergraphen: LFO → Echo-Mischung, nur Änderungen
    let ev = decode(&d.advance(1.0));
    let sets = count(&ev, "/n_set", "");
    assert!((25..=40).contains(&sets), "{sets}");
    // Struktur unverändert → kein Neuaufbau; Objekt dazu → Verbindungen neu
    let same = d.stage.scene_data(false)["graph"].to_string();
    d.command("/graph/set", &[Val::S(same)], 1.0);
    assert_eq!(count(&decode(&d.advance(1.0)), "/s_new", "agPatch"), 0);
    d.command("/obj/a/remove", &[Val::F(0.1)], 1.0);
    let ev = decode(&d.advance(1.0));
    assert_eq!(count(&ev, "/s_new", "agPatch"), 3, "ohne a: Hall→Echo, Echo→b, Echo→diffus");
    // Graph leer: Knoten und Eingänge weg, b wieder einkanalig
    d.command("/graph/set", &[Val::S("{}".into())], 2.0);
    let ev = decode(&d.advance(2.5));
    assert_eq!(count(&ev, "/n_free", ""), 2 + 1, "zwei Knotengruppen, Quelle von a");
    assert_eq!(count(&ev, "/s_new", "spatMP"), 1);
}

/// Knoten-Nummer des ersten /u_cmd mit diesem Befehl
fn u_cmd_node(ev: &[stagecore::Event], cmd: &str) -> Option<i32> {
    ev.iter().find_map(|e| {
        let m = &e.msg;
        if !m.starts_with(b"/u_cmd\0") {
            return None;
        }
        // /u_cmd ,iis… : Knoten, UGen, Befehl
        let tags_end = 8 + m[8..].iter().position(|b| *b == 0).unwrap();
        let data = (tags_end / 4 + 1) * 4;
        let node = i32::from_be_bytes(m[data..data + 4].try_into().unwrap());
        let c = &m[data + 8..];
        let end = c.iter().position(|b| *b == 0).unwrap();
        (std::str::from_utf8(&c[..end]).unwrap() == cmd).then_some(node)
    })
}

#[test]
fn vst3_effekte_auf_objekt_raum_und_ton_knoten() {
    let mut d = desk();
    d.stage.set_defs_info(r#"{"vstIndex": {"fxVst": 3, "fxRoomVst": 2}}"#).unwrap();
    d.stage.set_plugins(include_str!("plugins.ini"));
    d.stage.set_fx_paths(Some("/tmp/presets"), Some("/tmp/plugins.ini"));
    let fxs: serde_json::Value = d.stage.fx_state();
    assert_eq!(fxs["plugins"].as_array().unwrap().len(), 4);
    d.advance(0.0);
    d.command("/add", &[Val::S("src_bell".into()), Val::F(0.0), Val::F(0.0), Val::F(0.0)], 0.0);
    decode(&d.advance(0.0));
    let s = |x: &str| Val::S(x.into());
    d.command("/obj/bell1/fx", &[s("add"), s("Dragonfly Hall Reverb.vst3")], 1.0);
    let raw = d.advance(1.0);
    let ev = decode(&raw);
    assert_eq!(count(&ev, "/s_new", "fxVst"), 1);
    assert_eq!(count(&ev, "/s_new", "spatSP"), 1, "mit Effekt zweikanalig verräumlichen");
    let node = u_cmd_node(&raw, "/open").expect("/open");
    // Antwort von scsynth: geöffnet → Regler abfragen, Namen aus der Plugin-Liste
    d.engine_reply("/vst_open", &[Val::I(node as i64), Val::I(3), Val::F(1.0), Val::F(1.0), Val::F(0.0)], 1.1);
    let raw = d.advance(1.1);
    assert!(u_cmd_node(&raw, "/param_query").is_some());
    d.engine_reply("/vst_param", &[Val::I(node as i64), Val::I(3), Val::F(1.0), Val::F(0.25)], 1.2);
    let st = d.stage.fx_state();
    let ch = &st["chains"]["obj:bell1"][0];
    assert_eq!(ch["ready"], true);
    assert_eq!(ch["nparams"], 18);
    assert_eq!(ch["params"][1], json!(["Early Level", 0.25]));
    // Regler vom Pult und aus dem Steuergraphen (dort nur Änderungen)
    d.command("/obj/bell1/fx", &[s("param"), s("f1"), Val::I(1), Val::F(0.5)], 2.0);
    assert!(u_cmd_node(&d.advance(2.0), "/set").is_some());
    let g = json!({"nodes": [{"id": "k", "type": "num", "p": {"value": 0.5}}],
                   "links": [{"from": ["k", "val"], "to": ["obj:bell1", "fx.f1.1"]}]});
    d.command("/graph/set", &[Val::S(g.to_string())], 2.0);
    assert!(u_cmd_node(&d.advance(3.0), "/set").is_none(), "Wert unverändert → nichts senden");
    // Raum-Effekt hinter dem Hall
    d.command("/room/fx", &[s("add"), s("Dragonfly Plate Reverb.vst3")], 3.0);
    let ev = decode(&d.advance(3.0));
    assert_eq!(count(&ev, "/s_new", "fxRoomVst"), 1);
    // Szene speichern: Presets schreiben lassen, Pfade in der Szene
    d.stage.write_presets(true, 4.0);
    let raw = d.advance(4.0);
    assert!(u_cmd_node(&raw, "/program_write").is_some());
    let saved = d.stage.scene_data(false);
    assert_eq!(saved["objects"][0]["fx"][0]["preset"], "/tmp/presets/obj_bell1_f1.vstpreset");
    assert_eq!(saved["roomFx"][0]["key"], "Dragonfly Plate Reverb.vst3");
    // wieder laden: Plugins neu öffnen, nach dem Öffnen das Preset lesen
    d.stage.set_scene("v", &saved.to_string());
    d.command("/scene/load", &[s("v"), Val::F(0.5)], 5.0);
    let raw = d.advance(5.0);
    let ev = decode(&raw);
    assert_eq!(count(&ev, "/s_new", "fxVst"), 1);
    assert_eq!(count(&ev, "/s_new", "fxRoomVst"), 1);
    let node = u_cmd_node(&raw, "/open").unwrap();
    d.engine_reply("/vst_open", &[Val::I(node as i64), Val::I(3), Val::F(1.0), Val::F(1.0), Val::F(0.0)], 5.1);
    assert!(u_cmd_node(&d.advance(5.1), "/program_read").is_some());
    // Effektkette als Ton-Knoten
    let g = json!({"nodes": [{"id": "c", "type": "fxchain"}],
                   "links": [{"from": ["obj:bell1", "snd"], "to": ["c", "snd"]}, {"from": ["c", "snd"], "to": ["out", "snd"]}]});
    d.command("/graph/set", &[Val::S(g.to_string())], 6.0);
    d.command("/ag/c/fx", &[s("add"), s("Dragonfly Room Reverb.vst3")], 6.0);
    let ev = decode(&d.advance(6.0));
    assert_eq!(count(&ev, "/s_new", "fxVst"), 1);
    assert!(d.stage.fx_state()["chains"]["ag:c"].as_array().unwrap().len() == 1);
    // Objekt weg: Plugins schließen
    d.command("/obj/bell1/remove", &[Val::F(0.1)], 7.0);
    let raw = d.advance(7.5);
    assert!(u_cmd_node(&raw, "/close").is_some());
}

fn atmo_scene(d: &mut Desk) {
    let scene = json!({"room": "salon", "objects": [
        {"id": "a", "src": "lib:atmo", "x": -8, "y": 5, "gain": -6},
        {"id": "b", "src": "lib:atmo", "x": 4, "y": 2, "gain": -3},
        {"id": "m", "src": "src_mic", "kind": "mic", "x": 0, "y": -3, "ch": 2}]});
    d.stage.set_scene("s", &scene.to_string());
    d.command("/scene/load", &[Val::S("s".into()), Val::F(0.5)], 0.5);
    d.advance(0.5);
}

#[test]
fn ablauf_aufnehmen_abspielen_und_aus_der_cue_liste_starten() {
    use stagecore::desk::HostJob;
    let mut d = desk();
    d.advance(0.0);
    atmo_scene(&mut d);
    // Aufnahme: nur Befehle an die Klang-Ebene zählen, die Zeit läuft ab dem ersten Schritt
    d.command("/seq/rec", &[Val::S("fahrt".into())], 10.0);
    d.command("/monitor/gain", &[Val::F(-3.0)], 10.5);
    d.command("/obj/a/gain", &[Val::F(-20.0), Val::F(0.1)], 11.0);
    d.command("/obj/a/pos", &[Val::F(3.0), Val::F(7.0)], 12.5);
    d.command("/master/gain", &[Val::F(-10.0)], 13.0);
    assert_eq!(serde_json::from_str::<serde_json::Value>(&d.io_state()).unwrap()["seqRec"], "fahrt");
    d.command("/seq/rec", &[Val::S("stop".into())], 14.0);
    let jobs = d.take_host();
    let HostJob::SaveSeq { name, json: file } = &jobs[0] else { panic!("{jobs:?}") };
    assert_eq!(name, "fahrt");
    let j: serde_json::Value = serde_json::from_str(file).unwrap();
    assert_eq!(j["steps"].as_array().unwrap().len(), 3);
    assert_eq!(j["steps"][0], json!({"t": 0.0, "m": ["/obj/a/gain", -20.0, 0.1]}));
    assert_eq!(j["steps"][2]["t"], 2.0);
    // zurückstellen, dann abspielen: jeder Schritt kommt zu seiner Zeit, auch wenn der Wirt später taktet
    d.command("/obj/a/gain", &[Val::F(-6.0)], 20.0);
    d.command("/obj/a/pos", &[Val::F(-8.0), Val::F(5.0)], 20.0);
    d.command("/master/gain", &[Val::F(0.0)], 20.0);
    d.advance(20.0);
    d.command("/seq/run", &[Val::S("fahrt".into())], 30.0);
    d.advance(30.5);
    let st = state(&d);
    assert_eq!(obj(&st, "a")["gain"], -20.0);
    assert_eq!(obj(&st, "a")["x"], -8.0, "Position folgt erst nach 1,5 s");
    assert_eq!(d.seqs.running(), ["fahrt"]);
    let ev = d.advance(40.0);
    assert!(ev.iter().any(|e| (e.t - 31.5).abs() < 1e-9), "Schritt 2 zu seiner Zeit");
    assert!(ev.iter().any(|e| (e.t - 32.0).abs() < 1e-9), "Schritt 3 zu seiner Zeit");
    let st = state(&d);
    assert_eq!(obj(&st, "a")["x"], 3.0);
    assert_eq!(st["master"], -10.0);
    assert!(d.seqs.running().is_empty(), "am Ende von selbst fertig");
    // anhalten mitten im Ablauf
    d.command("/master/gain", &[Val::F(0.0)], 50.0);
    d.command("/seq/run", &[Val::S("fahrt".into())], 50.0);
    d.advance(50.5);
    d.command("/seq/stop", &[], 50.5);
    d.advance(60.0);
    assert_eq!(state(&d)["master"], 0.0, "Schritt 3 kam nicht mehr");
    // aus einer Datei, gestartet von einem Cue; Zahlen als Text wie im alten Pult
    let mut d = desk();
    d.advance(0.0);
    atmo_scene(&mut d);
    d.set_seq("fahrt", r#"{"steps":[{"t":0,"m":["/obj/b/gain","-12","0.1"]},{"t":1.0,"m":["/room/preset","bahnhof"]}]}"#).unwrap();
    let op = json!({"op": "add", "cue": {"type": "seq", "seq": "fahrt"}}).to_string();
    d.command("/show/op", &[Val::S(op)], 1.0);
    d.command("/show/go", &[], 2.0);
    d.advance(2.5);
    assert_eq!(obj(&state(&d), "b")["gain"], -12.0);
    assert_eq!(state(&d)["room"], "salon");
    d.advance(3.5);
    assert_eq!(state(&d)["room"], "bahnhof");
    // unbekannt → Meldung; löschen → Auftrag an den Wirt
    d.take_ext();
    d.command("/seq/run", &[Val::S("gibtsnicht".into())], 4.0);
    assert!(d.take_ext().iter().any(|o| matches!(o, stagecore::show::Out::Log { level, .. } if level == "warn")));
    d.command("/seq/delete", &[Val::S("fahrt".into())], 4.0);
    assert_eq!(d.take_host(), [HostJob::DeleteSeq { name: "fahrt".into() }]);
    d.command("/seq/rec", &[Val::S("../boese".into())], 4.0);
    assert!(d.seqs.recording().is_none());
}

#[test]
fn sicherung_nur_bei_aenderung_und_wiederherstellen() {
    use stagecore::desk::HostJob;
    let mut d = desk();
    d.set_autosave(true);
    d.advance(0.0);
    atmo_scene(&mut d);
    d.command("/spk/SL/trim", &[Val::F(-4.5)], 1.0);
    d.command("/spk/R/mute", &[Val::F(1.0)], 1.0);
    d.command("/master/gain", &[Val::F(-7.0)], 1.0);
    d.advance(3.9);
    assert!(d.take_host().is_empty(), "erste Sicherung nach 4 s");
    d.advance(4.1);
    let jobs = d.take_host();
    let [HostJob::Autosave { json: saved }] = jobs.as_slice() else { panic!("{jobs:?}") };
    for t in [7.2, 10.3, 13.4] {
        d.advance(t);
    }
    assert!(d.take_host().is_empty(), "ohne Änderung keine neue Sicherung");
    d.command("/obj/a/gain", &[Val::F(-9.0)], 14.0);
    d.advance(16.5);
    assert_eq!(d.take_host().len(), 1);
    // Start ohne Neustart-Fall: nur Lautsprecher-Trim/Stumm
    let mut e = desk();
    e.advance(0.0);
    e.restore(saved, false, 0.1).unwrap();
    let st = state(&e);
    assert_eq!(st["speakers"][3], json!({"name": "SL", "trim": -4.5, "mute": false, "test": 0.0}));
    assert_eq!(st["speakers"][2]["mute"], true);
    assert_eq!(st["objects"].as_array().unwrap().len(), 0);
    assert_eq!(st["master"], 0.0);
    // Neustart im Betrieb: alles zurück, auch das Mikro
    let mut e = desk();
    e.advance(0.0);
    e.restore(saved, true, 0.1).unwrap();
    let ev = decode(&e.advance(0.2));
    assert_eq!(count(&ev, "/s_new", "smp_loop"), 2);
    assert_eq!(count(&ev, "/s_new", "spatMic"), 1);
    let st = state(&e);
    assert_eq!(st["master"], -7.0);
    assert_eq!(st["scene"], "s");
    assert_eq!(st["room"], "salon");
    let mut a: serde_json::Value = serde_json::from_str(saved).unwrap();
    let mut b = e.stage.autosave_data(0.3);
    assert_eq!(a.as_object_mut().unwrap().remove("objects"), b.as_object_mut().unwrap().remove("objects"));
    assert_eq!(a, b, "wiederhergestellter Zustand sichert sich gleich");
    // Neustart-Befehl: sofort sichern, dann Auftrag an den Wirt
    e.command("/engine/restart", &[], 1.0);
    assert!(matches!(e.take_host().as_slice(), [HostJob::Autosave { .. }, HostJob::Restart]));
    assert!(e.restore("kein json", true, 1.0).is_err());
}

#[test]
fn mitschnitt_lautsprecher_und_kopfhoerer() {
    let mut d = desk();
    d.advance(0.0);
    d.command("/rec/start", &[], 1.0);
    assert_eq!(state(&d)["rec"], 0, "ohne Ordner kein Mitschnitt (Browser)");
    assert!(d.advance(2.0).is_empty());
    d.stage.set_rec_dir(Some("/tmp/rec/"));
    d.stage.set_wall_clock(19.0 * 3600.0 + 30.0 * 60.0, 0.0);
    d.command("/rec/start", &[], 5.0);
    d.command("/rec/start", &[], 5.0); // läuft schon
    d.command("/rec/start", &[Val::S("bin".into()), Val::S("probe1".into())], 5.0);
    assert_eq!(state(&d)["rec"], 3);
    let raw = d.advance(6.0);
    let ev = decode(&raw);
    assert_eq!(count(&ev, "/b_alloc", ""), 2);
    assert_eq!(count(&ev, "/s_new", "recSpk"), 1);
    assert_eq!(count(&ev, "/s_new", "recBin"), 1);
    let syn = ev.iter().find(|e| e.2 == "recSpk").unwrap();
    assert!((syn.0 - 5.2).abs() < 1e-9, "Aufnahme-Synth erst, wenn der Puffer steht");
    let text = |m: &[u8]| String::from_utf8_lossy(m).to_string();
    let writes: Vec<String> = raw.iter().filter(|e| e.msg.starts_with(b"/b_write")).map(|e| text(&e.msg)).collect();
    assert!(writes[0].contains("/tmp/rec/mitschnitt_193005_1.wav"), "{}", writes[0]);
    assert!(writes[1].contains("/tmp/rec/binaural_probe1.wav"), "{}", writes[1]);
    // 6 Lautsprecher im Test-Layout → 6 Kanäle; Vorschau 2 Kanäle
    let chans: Vec<i32> = raw.iter().filter(|e| e.msg.starts_with(b"/b_alloc"))
        .map(|e| i32::from_be_bytes(e.msg[e.msg.len() - 4..].try_into().unwrap())).collect();
    assert_eq!(chans, [6, 2]);
    d.command("/rec/stop", &[], 9.0);
    assert_eq!(state(&d)["rec"], 2);
    let ev = decode(&d.advance(10.0));
    let order: Vec<&str> = ev.iter().map(|e| e.1.as_str()).collect();
    assert_eq!(order, ["/n_free", "/b_close", "/b_free"]);
    d.command("/rec/stop", &[Val::S("bin".into())], 11.0);
    assert_eq!(serde_json::from_str::<serde_json::Value>(&d.io_state()).unwrap()["rec"], 0);
}

#[test]
fn midi_fader_master_und_objekte() {
    let mut d = desk();
    d.advance(0.0);
    atmo_scene(&mut d);
    d.set_midi_map(r#"{"master": 7, "objects": [1, 2, 3]}"#).unwrap();
    d.midi_cc(7, 127, 1.0);
    assert_eq!(state(&d)["master"], 6.0);
    d.midi_cc(7, 1, 1.0);
    assert_eq!(state(&d)["master"], -50.0);
    d.midi_cc(7, 0, 1.0);
    assert_eq!(state(&d)["master"], -90.0);
    d.midi_cc(2, 127, 1.0); // zweites Objekt ohne Mikros: b
    d.midi_cc(1, 64, 1.0);
    d.midi_cc(3, 100, 1.0); // kein drittes Objekt
    let st = state(&d);
    assert_eq!(obj(&st, "b")["gain"], 10.0);
    assert_eq!(obj(&st, "a")["gain"], -20.0);
    assert_eq!(obj(&st, "m")["gain"], 0.0);
}

/// Alle (Regler, Wert)-Paare der /n_set-Befehle, in Reihenfolge
fn sets(ev: &[stagecore::Event]) -> Vec<(String, f64)> {
    let mut out = Vec::new();
    for e in ev {
        let m = &e.msg;
        if !m.starts_with(b"/n_set\0") {
            continue;
        }
        let tags_at = 8;
        let tags_end = tags_at + m[tags_at..].iter().position(|b| *b == 0).unwrap();
        let mut at = (tags_end / 4 + 1) * 4;
        let mut key = String::new();
        for tag in &m[tags_at + 1..tags_end] {
            match tag {
                b's' => {
                    let n = m[at..].iter().position(|b| *b == 0).unwrap();
                    key = String::from_utf8_lossy(&m[at..at + n]).to_string();
                    at += (n / 4 + 1) * 4;
                }
                b'f' => {
                    out.push((std::mem::take(&mut key), f32::from_be_bytes(m[at..at + 4].try_into().unwrap()) as f64));
                    at += 4;
                }
                b'i' => at += 4,
                _ => break,
            }
        }
    }
    out
}

fn last_gain(ev: &[stagecore::Event]) -> Option<f64> {
    sets(ev).iter().rev().find(|s| s.0 == "gain").map(|s| 20.0 * s.1.log10())
}

/// Der Graph liefert den Pegel, der Fader bleibt als Trim obendrauf; ohne Verbindung gilt der Fader allein.
#[test]
fn fader_ist_trim_hinter_dem_graphen() {
    let mut d = desk();
    d.advance(0.0);
    let scene = json!({"objects": [{"id": "a", "src": "lib:atmo", "x": 0, "y": 5, "gain": -6}],
        "graph": {"nodes": [{"id": "n", "type": "num", "p": {"value": -10}}],
                  "links": [{"from": ["n", "val"], "to": ["obj:a", "gain"]}, {"from": ["n", "val"], "to": ["master", "gain"]}]}});
    d.stage.set_scene("g", &scene.to_string());
    d.command("/scene/load", &[Val::S("g".into()), Val::F(0.1)], 0.0);
    let ev = d.advance(0.5);
    let gains: Vec<f64> = sets(&ev).iter().filter(|s| s.0 == "gain").map(|s| 20.0 * s.1.log10()).collect();
    assert!(gains.iter().any(|g| (g + 16.0).abs() < 0.01), "Klang: Graph −10 plus Fader −6: {gains:?}");
    assert!(gains.iter().any(|g| (g + 10.0).abs() < 0.01), "Master: Graph −10 plus Fader 0: {gains:?}");
    // der Fader wirkt weiter und wird nicht vom Graphen zurückgestellt
    d.command("/obj/a/gain", &[Val::F(-3.0)], 0.5);
    let g = last_gain(&d.advance(1.0)).unwrap();
    assert!((g + 13.0).abs() < 0.01, "{g}");
    assert_eq!(obj(&state(&d), "a")["gain"], -3.0);
    assert!(sets(&d.advance(2.0)).iter().all(|s| s.0 != "gain"), "gleichbleibender Pegel wird nicht wiederholt");
    // Stumm bleibt stumm, auch wenn der Graph weiter Pegel liefert
    d.command("/obj/a/mute", &[Val::I(1)], 2.0);
    d.command("/graph/set", &[Val::S(json!({"nodes": [{"id": "n", "type": "num", "p": {"value": -20}}],
        "links": [{"from": ["n", "val"], "to": ["obj:a", "gain"]}]}).to_string())], 2.0);
    let ev = d.advance(2.5);
    let own: Vec<f64> = sets(&ev).iter().filter(|s| s.0 == "gain").map(|s| s.1).collect();
    assert!(own.contains(&0.0) && own.iter().all(|g| *g == 0.0 || (20.0 * g.log10()).abs() < 0.01), "{own:?}");
    d.command("/obj/a/mute", &[Val::I(0)], 2.5);
    let g = last_gain(&d.advance(3.0)).unwrap();
    assert!((g + 23.0).abs() < 0.01, "{g}");
    // Verbindung gelöst: zurück auf den Fader allein
    d.command("/graph/set", &[Val::S("{}".into())], 3.0);
    let g = last_gain(&d.advance(3.5)).unwrap();
    assert!((g + 3.0).abs() < 0.01, "{g}");
    assert_eq!(d.stage.scene_data(false)["objects"][0]["gain"], -3.0);
}

/// Gruppe: mehrere Klänge durch einen Filter/Pegel-Knoten zur „Bühne“ – je Klang eine eigene Instanz, damit
/// jeder an seiner Stelle bleibt. Ein Klang mit verbundenem Ton spielt nur noch über den Graphen.
#[test]
fn stimmen_buendel_gruppe_und_buehne() {
    let mut d = desk();
    d.advance(0.0);
    let scene = json!({"objects": [{"id": "a", "src": "lib:atmo", "x": -5, "y": 5}, {"id": "b", "src": "src_bell", "x": 5, "y": 5},
                                   {"id": "c", "src": "src_bell", "x": 0, "y": 9}],
        "graph": {"v": 2, "nodes": [{"id": "f", "type": "filter", "p": {"gain": -6, "lpf": 4000}}, {"id": "v", "type": "verb"},
                                    {"id": "l", "type": "lfo", "p": {"min": -12, "max": 0, "period": 2}}],
          "links": [{"from": ["obj:a", "snd"], "to": ["f", "snd"]}, {"from": ["obj:b", "snd"], "to": ["f", "snd"]},
                    {"from": ["f", "snd"], "to": ["stage", "snd"]}, {"from": ["f", "snd"], "to": ["v", "snd"]},
                    {"from": ["v", "snd"], "to": ["out", "snd"]}, {"from": ["l", "val"], "to": ["f", "gain"]}]}});
    d.stage.set_scene("g", &scene.to_string());
    d.command("/scene/load", &[Val::S("g".into()), Val::F(0.1)], 0.0);
    let raw = d.advance(0.0);
    let ev = decode(&raw);
    assert_eq!(count(&ev, "/s_new", "agFilter"), 3, "Summen-Instanz des Knotens und je eine für a und b");
    // a→f(a), b→f(b), f(a)→Bühne a, f(b)→Bühne b, f(a)→Hall, f(b)→Hall, Hall→diffus
    assert_eq!(count(&ev, "/s_new", "agPatch"), 7);
    // a und b lesen jetzt ihren Graph-Eingang (zweikanalig), c spielt direkt weiter
    assert_eq!(count(&ev, "/s_new", "spatMP"), 2, "b und c zuerst einkanalig");
    assert!(count(&ev, "/s_new", "spatSP") >= 2, "a und b aus dem Graphen");
    let warns = |d: &mut Desk| d.take_ext().iter()
        .filter(|o| matches!(o, stagecore::show::Out::Log { level, text } if level == "warn" && text.contains("Bühne"))).count();
    assert_eq!(warns(&mut d), 0);
    // der Regler des Knotens wirkt auf alle Instanzen: /n_set geht an die Gruppe des Knotens
    let gains: Vec<f64> = sets(&d.advance(0.5)).iter().filter(|s| s.0 == "gain").map(|s| s.1).collect();
    assert!(gains.len() > 5 && gains.iter().all(|g| (-12.0..=0.0).contains(g)), "{gains:?}");
    // b aus der Gruppe nehmen: seine Instanz verschwindet, b spielt wieder direkt
    let mut doc = d.stage.scene_data(false)["graph"].clone();
    assert_eq!(doc["v"], 2);
    doc["links"].as_array_mut().unwrap().retain(|l| l["from"][0] != "obj:b");
    d.command("/graph/set", &[Val::S(doc.to_string())], 1.0);
    let ev = decode(&d.advance(1.5));
    assert_eq!(count(&ev, "/s_new", "agFilter"), 0);
    assert_eq!(count(&ev, "/s_new", "agPatch"), 4, "a→f(a), f(a)→Bühne, f(a)→Hall, Hall→diffus");
    assert_eq!(count(&ev, "/s_new", "spatMP"), 1, "b wieder direkt");
    assert_eq!(count(&ev, "/n_free", ""), 1, "Instanz von b");
    // nur Send, keine Bühne: a ist an seiner Stelle still (liest den leeren Graph-Eingang), der Hall bekommt ihn
    doc["links"].as_array_mut().unwrap().retain(|l| l["to"][0] != "stage");
    d.command("/graph/set", &[Val::S(doc.to_string())], 2.0);
    let ev = decode(&d.advance(2.5));
    assert_eq!(count(&ev, "/s_new", "agPatch"), 3);
    assert_eq!(count(&ev, "/s_new", "spatSP") + count(&ev, "/s_new", "spatMP"), 0, "a bleibt am Graph-Eingang");
    // eine Summe an der Bühne hat keine Position: Hinweis statt Verbindung
    doc["links"].as_array_mut().unwrap().push(json!({"from": ["v", "snd"], "to": ["stage", "snd"]}));
    d.command("/graph/set", &[Val::S(doc.to_string())], 3.0);
    let ev = decode(&d.advance(3.5));
    assert_eq!(count(&ev, "/s_new", "agPatch"), 3);
    assert_eq!(warns(&mut d), 1);
}

/// Alte Szenen: Klang mit Hall-Send spielte weiter direkt – beim Laden kommt die Verbindung zur Bühne dazu.
#[test]
fn alte_szene_bekommt_verbindung_zur_buehne() {
    let mut d = desk();
    d.advance(0.0);
    let scene = json!({"objects": [{"id": "a", "src": "src_bell", "x": 0, "y": 5}, {"id": "b", "src": "src_bell", "x": 3, "y": 5}],
        "graph": {"nodes": [{"id": "v", "type": "verb"}, {"id": "e", "type": "echo"}],
          "links": [{"from": ["obj:a", "snd"], "to": ["v", "snd"]}, {"from": ["v", "snd"], "to": ["out", "snd"]},
                    {"from": ["obj:b", "snd"], "to": ["e", "snd"]}, {"from": ["e", "snd"], "to": ["obj:b", "snd"]}]}});
    d.stage.set_scene("alt", &scene.to_string());
    d.command("/scene/load", &[Val::S("alt".into()), Val::F(0.1)], 0.0);
    d.advance(0.5);
    let g = d.stage.scene_data(false)["graph"].clone();
    let to_stage: Vec<&str> = g["links"].as_array().unwrap().iter().filter(|l| l["to"][0] == "stage")
        .map(|l| l["from"][0].as_str().unwrap()).collect();
    assert_eq!(to_stage, ["obj:a"], "a (Send) ja, b (Insert über das Echo) nein");
    assert_eq!(g["v"], 2);
    // noch einmal laden ändert nichts mehr
    d.stage.set_scene("neu", &json!({"objects": scene["objects"], "graph": g}).to_string());
    d.command("/scene/load", &[Val::S("neu".into()), Val::F(0.1)], 1.0);
    d.advance(1.5);
    assert_eq!(d.stage.scene_data(false)["graph"]["links"].as_array().unwrap().len(), 5);
}

/// alle `/u_cmd` mit diesem Befehl: (Engine-Knoten, erste Zahl dahinter falls vorhanden)
fn u_cmds(ev: &[stagecore::Event], cmd: &str) -> Vec<i32> {
    ev.iter().filter_map(|e| u_cmd_node(std::slice::from_ref(e), cmd)).collect()
}

/// Plugin-Knoten: ein Plugin je Knoten, Regler aus dem Graphen, je Stimme eine eigene Instanz, die der ersten folgt
#[test]
fn plugin_knoten_summe_und_je_stimme() {
    let mut d = desk();
    d.stage.set_defs_info(r#"{"vstIndex": {"fxVst": 5, "fxRoomVst": 4}}"#).unwrap();
    d.stage.set_plugins(include_str!("plugins.ini"));
    d.stage.set_fx_paths(Some("/tmp/presets"), Some("/tmp/plugins.ini"));
    d.advance(0.0);
    let hall = "Dragonfly Hall Reverb.vst3";
    let graph = |plugin: &str, voices: bool, extra: serde_json::Value| {
        let mut links = vec![json!({"from": ["obj:a", "snd"], "to": ["v", "snd"]}), json!({"from": ["obj:b", "snd"], "to": ["v", "snd"]}),
                             json!({"from": ["v", "snd"], "to": [if voices { "stage" } else { "out" }, "snd"]})];
        links.extend(extra.as_array().cloned().unwrap_or_default());
        json!({"v": 2, "nodes": [{"id": "v", "type": "vst", "p": {"plugin": plugin, "voices": voices, "show": [1, 15], "mix": 0.5}},
                                 {"id": "k", "type": "num", "p": {"value": 0.25}}], "links": links})
    };
    let scene = json!({"objects": [{"id": "a", "src": "lib:atmo", "x": -5, "y": 5}, {"id": "b", "src": "src_bell", "x": 5, "y": 5}],
                       "graph": graph(hall, false, json!([]))});
    d.stage.set_scene("p", &scene.to_string());
    d.command("/scene/load", &[Val::S("p".into()), Val::F(0.1)], 0.0);
    let raw = d.advance(0.0);
    let ev = decode(&raw);
    // Summe: eine Instanz auf dem Bus des Knotens, zwei Klänge hinein, Summe nach „diffus“
    assert_eq!(count(&ev, "/s_new", "fxVst"), 1);
    assert_eq!(count(&ev, "/s_new", "agPatch"), 3);
    let first = u_cmd_node(&raw, "/open").expect("/open");
    let open = |d: &mut Desk, node: i32, t: f64| d.engine_reply("/vst_open", &[Val::I(node as i64), Val::I(5), Val::F(1.0), Val::F(1.0), Val::F(0.0)], t);
    open(&mut d, first, 0.1);
    d.engine_reply("/vst_latency", &[Val::I(first as i64), Val::I(5), Val::F(240.0)], 0.1);
    d.engine_reply("/vst_param", &[Val::I(first as i64), Val::I(5), Val::F(15.0), Val::F(0.7)], 0.1);
    d.advance(0.2);
    let st = d.stage.fx_state();
    let f = &st["chains"]["ag:v"][0];
    assert_eq!((f["fid"].as_str(), f["ready"].as_bool(), f["latency"].as_f64(), f["voices"].as_i64()), (Some("p"), Some(true), Some(240.0), Some(0)));
    assert_eq!(f["params"][15], json!(["Decay", 0.7]));
    // freigegebener Regler aus dem Steuergraphen
    d.command("/graph/set", &[Val::S(graph(hall, false, json!([{"from": ["k", "val"], "to": ["v", "fx.p.1"]}])).to_string())], 1.0);
    let raw = d.advance(1.5);
    assert_eq!(u_cmds(&raw, "/set"), vec![first]);
    assert_eq!(count(&decode(&raw), "/s_new", "fxVst"), 0, "gleiches Plugin bleibt stehen");
    // je Stimme: zwei weitere Instanzen (a, b), jede Stimme über ihre Instanz an die Bühne
    d.command("/graph/set", &[Val::S(graph(hall, true, json!([{"from": ["k", "val"], "to": ["v", "fx.p.1"]}])).to_string())], 2.0);
    let raw = d.advance(2.5);
    let ev = decode(&raw);
    assert_eq!(count(&ev, "/s_new", "fxVst"), 2);
    assert_eq!(count(&ev, "/s_new", "agPatch"), 4, "a→v(a), b→v(b), v(a)→Bühne a, v(b)→Bühne b");
    let mirrors = u_cmds(&raw, "/open");
    assert_eq!(mirrors.len(), 2);
    // Instanz geöffnet → bekommt alle Werte der ersten (18 Regler)
    open(&mut d, mirrors[0], 2.6);
    let raw = d.advance(2.7);
    assert_eq!(u_cmds(&raw, "/set"), vec![mirrors[0]; 18]);
    open(&mut d, mirrors[1], 2.8);
    d.advance(2.9);
    assert_eq!(d.stage.fx_state()["chains"]["ag:v"][0]["voices"], 2);
    // Regler vom Pult und aus dem Plugin-Fenster gehen an alle Instanzen
    d.command("/ag/v/fx", &[Val::S("param".into()), Val::S("p".into()), Val::I(15), Val::F(0.3)], 3.0);
    let mut got = u_cmds(&d.advance(3.0), "/set");
    got.sort();
    let mut all = vec![first, mirrors[0], mirrors[1]];
    all.sort();
    assert_eq!(got, all);
    d.engine_reply("/vst_auto", &[Val::I(first as i64), Val::I(5), Val::F(3.0), Val::F(0.9)], 3.1);
    let mut got = u_cmds(&d.advance(3.2), "/set");
    got.sort();
    assert_eq!(got, { let mut m = mirrors.clone(); m.sort(); m });
    assert_eq!(d.stage.fx_state()["chains"]["ag:v"][0]["touched"], json!([3]));
    // Szene: Plugin und Preset des Knotens, nach dem Laden wieder genau eine Summen-Instanz und zwei Stimmen
    let saved = d.stage.scene_data(false);
    assert_eq!(saved["agFx"]["v"][0]["key"], hall);
    assert_eq!(saved["agFx"]["v"][0]["preset"], "/tmp/presets/ag_v_p.vstpreset");
    d.stage.set_scene("q", &saved.to_string());
    d.command("/scene/load", &[Val::S("q".into()), Val::F(0.1)], 4.0);
    let raw = d.advance(4.5);
    assert_eq!(count(&decode(&raw), "/s_new", "fxVst"), 3);
    assert_eq!(d.stage.fx_state()["chains"]["ag:v"].as_array().unwrap().len(), 1);
    // b aus dem Knoten nehmen: seine Instanz schließt; anderes Plugin: alles neu
    let mut doc = d.stage.scene_data(false)["graph"].clone();
    doc["links"].as_array_mut().unwrap().retain(|l| l["from"][0] != "obj:b");
    d.command("/graph/set", &[Val::S(doc.to_string())], 5.0);
    let raw = d.advance(5.5);
    assert_eq!(u_cmds(&raw, "/close").len(), 1);
    assert_eq!(d.stage.fx_state()["chains"]["ag:v"][0]["voices"], 1);
    doc["nodes"][0]["p"]["plugin"] = json!("Dragonfly Room Reverb.vst3");
    d.command("/graph/set", &[Val::S(doc.to_string())], 6.0);
    let raw = d.advance(6.5);
    assert_eq!(u_cmds(&raw, "/close").len(), 2);
    assert_eq!(u_cmds(&raw, "/open").len(), 2);
    assert_eq!(d.stage.fx_state()["chains"]["ag:v"][0]["key"], "Dragonfly Room Reverb.vst3");
    // kein Plugin gewählt: Knoten lässt den Ton durch, nichts geöffnet
    doc["nodes"][0]["p"]["plugin"] = json!("");
    d.command("/graph/set", &[Val::S(doc.to_string())], 7.0);
    let raw = d.advance(7.5);
    assert_eq!(u_cmds(&raw, "/open").len(), 0);
    assert!(d.stage.fx_state()["chains"]["ag:v"].as_array().unwrap().is_empty());
}

/// `/s_new` einer Klangdefinition: (Knoten, Aktion, Ziel, Regler)
fn snews(ev: &[stagecore::Event], def: &str) -> Vec<(i64, i64, i64, std::collections::HashMap<String, f64>)> {
    ev.iter().filter_map(|e| {
        let (addr, a) = stagecore::osc::decode(&e.msg)?;
        if addr != "/s_new" || !matches!(&a[0], Val::S(s) if s == def) {
            return None;
        }
        let i = |v: &Val| if let Val::I(x) = v { *x } else { panic!() };
        let ctl = a[4..].chunks(2).filter_map(|c| match (&c[0], &c[1]) {
            (Val::S(k), Val::F(x)) => Some((k.clone(), *x)),
            _ => None,
        }).collect();
        Some((i(&a[1]), i(&a[2]), i(&a[3]), ctl))
    }).collect()
}

/// Sidechain: was in den Eingang „Sidechain“ geht, landet als Summe auf einem eigenen Bus, den alle Instanzen
/// des Plugin-Knotens als zweiten Eingang lesen; der Steuergraph übergeht diese Verbindungen.
#[test]
fn plugin_knoten_mit_sidechain() {
    let mut d = desk();
    d.stage.set_defs_info(r#"{"vstIndex": {"fxVst": 5, "fxVstSc": 6, "fxRoomVst": 4}}"#).unwrap();
    d.stage.set_plugins(include_str!("plugins.ini"));
    d.stage.set_fx_paths(Some("/tmp/presets"), Some("/tmp/plugins.ini"));
    d.advance(0.0);
    let comp = "Dragonfly Hall Reverb.vst3";
    let graph = |voices: bool, sc: bool| {
        let mut links = vec![json!({"from": ["obj:a", "snd"], "to": ["v", "snd"]}),
                             json!({"from": ["v", "snd"], "to": [if voices { "stage" } else { "out" }, "snd"]})];
        if sc {
            links.push(json!({"from": ["obj:b", "snd"], "to": ["v", "sc"]}));
            links.push(json!({"from": ["obj:b", "snd"], "to": ["stage", "snd"]}));
        }
        json!({"v": 2, "nodes": [{"id": "v", "type": "vst", "p": {"plugin": comp, "voices": voices}}], "links": links})
    };
    let scene = json!({"objects": [{"id": "a", "src": "lib:atmo", "x": -5, "y": 5}, {"id": "b", "src": "src_bell", "x": 5, "y": 5}],
                       "graph": graph(false, true)});
    d.stage.set_scene("s", &scene.to_string());
    d.command("/scene/load", &[Val::S("s".into()), Val::F(0.1)], 0.0);
    let raw = d.advance(0.0);
    let inst = snews(&raw, "fxVstSc");
    assert_eq!(inst.len(), 1, "Plugin-Knoten nimmt die Definition mit Sidechain");
    assert_eq!(snews(&raw, "fxVst").len(), 0);
    let (sc, bus) = (inst[0].3["sc"], inst[0].3["bus"]);
    assert!(sc > 0.0 && sc != bus);
    // /open an die richtige UGen-Stelle (6)
    let open = raw.iter().find_map(|e| {
        let (addr, a) = stagecore::osc::decode(&e.msg)?;
        (addr == "/u_cmd" && matches!(&a[2], Val::S(s) if s == "/open")).then(|| a[1].clone())
    });
    assert!(matches!(open, Some(Val::I(6))));
    // b → Sidechain-Bus, an den Kopf der Knoten-Gruppe (vor dem Plugin); a → Hauptbus
    let patches = snews(&raw, "agPatch");
    let to_sc: Vec<_> = patches.iter().filter(|p| p.3["out"] == sc).collect();
    assert_eq!(to_sc.len(), 1);
    assert_eq!(to_sc[0].1, 0, "addToHead");
    assert_eq!(patches.iter().filter(|p| p.3["out"] == bus).count(), 1);
    // je Stimme: die Stimmen-Instanz liest denselben Sidechain-Bus
    d.command("/graph/set", &[Val::S(graph(true, true).to_string())], 1.0);
    let raw = d.advance(1.5);
    let inst = snews(&raw, "fxVstSc");
    assert_eq!(inst.len(), 1);
    assert_eq!(inst[0].3["sc"], sc);
    // Sidechain-Verbindung lösen: Verbindungen neu, Plugin bleibt offen
    d.command("/graph/set", &[Val::S(graph(true, false).to_string())], 2.0);
    let raw = d.advance(2.5);
    assert!(snews(&raw, "agPatch").iter().all(|p| p.3["out"] != sc));
    assert_eq!(u_cmds(&raw, "/close").len(), 0);
    // Knoten weg: alle Instanzen an UGen 6 geschlossen
    d.command("/graph/set", &[Val::S(json!({"v": 2, "nodes": [], "links": []}).to_string())], 3.0);
    let raw = d.advance(3.5);
    let closes: Vec<Val> = raw.iter().filter_map(|e| {
        let (addr, a) = stagecore::osc::decode(&e.msg)?;
        (addr == "/u_cmd" && matches!(&a[2], Val::S(s) if s == "/close")).then(|| a[1].clone())
    }).collect();
    assert_eq!(closes.len(), 2);
    assert!(closes.iter().all(|c| matches!(c, Val::I(6))));
}

/// Plugin-Liste: Plugins mit zweitem Eingangsbus können einen Sidechain bekommen
#[test]
fn plugin_liste_meldet_sidechain() {
    let mut d = desk();
    let ini = "[plugins]\nn=2\n[plugin]\nname=Comp\nvendor=X\ncategory=Fx\nflags=0\n[inputs]\nn=2\n2,0,Input\n2,1,Sidechain\n\
               [outputs]\nn=1\n2,0,Output\n[parameters]\nn=0\n[keys]\nn=1\nComp.vst3\n\
               [plugin]\nname=Hall\nvendor=X\ncategory=Fx\nflags=0\n[inputs]\nn=1\n2,0,Input\n[outputs]\nn=1\n2,0,Output\n\
               [parameters]\nn=0\n[keys]\nn=1\nHall.vst3\n";
    d.stage.set_plugins(ini);
    let st = d.stage.fx_state();
    let sc: Vec<(String, bool)> = st["plugins"].as_array().unwrap().iter()
        .map(|p| (p["key"].as_str().unwrap().to_string(), p["sidechain"].as_bool().unwrap())).collect();
    assert_eq!(sc, vec![("Comp.vst3".into(), true), ("Hall.vst3".into(), false)]);
}

/// Gruppen-Fader im Mischer: „Filter / Pegel“ mit `p.trim` (kommt zum Pegel, auch zum verbundenen) und `p.mute`.
#[test]
fn gruppen_fader_trim_und_stumm() {
    let mut d = desk();
    d.advance(0.0);
    let graph = |p: serde_json::Value, lfo: bool| {
        let mut links = vec![json!({"from": ["obj:a", "snd"], "to": ["f", "snd"]}), json!({"from": ["obj:b", "snd"], "to": ["f", "snd"]}),
                             json!({"from": ["f", "snd"], "to": ["stage", "snd"]})];
        if lfo {
            links.push(json!({"from": ["n", "val"], "to": ["f", "gain"]}));
        }
        json!({"v": 2, "nodes": [{"id": "f", "type": "filter", "p": p}, {"id": "n", "type": "num", "p": {"value": -10}}], "links": links})
    };
    let scene = json!({"objects": [{"id": "a", "src": "lib:atmo", "x": -5, "y": 5}, {"id": "b", "src": "src_bell", "x": 5, "y": 5}],
                       "graph": graph(json!({"gain": -6}), false)});
    d.stage.set_scene("g", &scene.to_string());
    d.command("/scene/load", &[Val::S("g".into()), Val::F(0.1)], 0.0);
    d.advance(0.0);
    let gains = |d: &mut Desk, t: f64| -> Vec<f64> { sets(&d.advance(t)).iter().filter(|s| s.0 == "gain").map(|s| s.1).collect() };
    let mut t = 0.5;
    for (p, lfo, want) in [(json!({"gain": -6, "trim": 2}), false, -4.0), (json!({"gain": -6, "trim": 2}), true, -8.0),
                           (json!({"gain": -6, "trim": 2, "mute": true}), true, -90.0), (json!({"gain": -6, "trim": -3}), true, -13.0)] {
        d.command("/graph/set", &[Val::S(graph(p.clone(), lfo).to_string())], t);
        t += 0.5;
        let g = gains(&mut d, t);
        assert_eq!(g.last().copied(), Some(want), "{p} lfo={lfo}: {g:?}");
    }
}

// ------------------------------------------------------------ Show-Betrieb
fn add(d: &mut Desk, cue: serde_json::Value, now: f64) {
    d.command("/show/op", &[Val::S(json!({"op": "add", "cue": cue}).to_string())], now);
}

fn logs(d: &mut Desk) -> Vec<String> {
    d.take_ext().into_iter().filter_map(|o| match o {
        stagecore::show::Out::Log { text, .. } => Some(text),
        _ => None,
    }).collect()
}

/// Ein Szenenwechsel darf laufende Audio-Cues nicht abschalten, und eine Szene speichert sie nicht mit.
#[test]
fn audio_cue_ueberlebt_szenenwechsel() {
    let mut d = desk();
    d.stage.set_scene("s", r#"{"objects":[{"id":"a","src":"lib:atmo","x":0,"y":0}]}"#);
    add(&mut d, json!({"type": "audio", "src": "lib:atmo"}), 0.0);
    d.command("/show/fire", &[Val::S("c1".into())], 0.0);
    d.advance(0.5);
    d.command("/scene/load", &[Val::S("s".into()), Val::F(0.5)], 1.0);
    d.advance(3.0);
    assert!(d.stage.has_obj("cue_c1") && d.stage.has_obj("a"));
    let ids: Vec<_> = d.stage.scene_data(false)["objects"].as_array().unwrap().iter().map(|o| o["id"].clone()).collect();
    assert_eq!(ids, vec![json!("a")]);
}

#[test]
fn doppeltes_go_zaehlt_einmal() {
    let mut d = desk();
    d.runner.go_lock = 0.3;
    for _ in 0..4 {
        add(&mut d, json!({"type": "memo"}), 0.0);
    }
    d.command("/show/go", &[], 1.0);
    d.command("/show/go", &[], 1.1);
    assert_eq!(d.runner.playhead, "c2");
    assert!(logs(&mut d).iter().any(|t| t.contains("Doppel-GO")));
    d.command("/show/go", &[], 1.4);
    assert_eq!(d.runner.playhead, "c3");
    // zwei Bedienplätze drücken für denselben Cue: nur einer zählt
    d.command("/show/go", &[Val::S("c2".into())], 1.8);
    assert_eq!(d.runner.playhead, "c3");
    // einstellbar je Show, 0 = aus
    d.command("/show/op", &[Val::S(json!({"op": "settings", "patch": {"goLock": 0}}).to_string())], 2.0);
    d.command("/show/go", &[], 2.0);
    d.command("/show/go", &[], 2.01);
    assert_eq!(d.runner.playhead, "");
}

#[test]
fn show_modus_sperrt_nur_das_bearbeiten() {
    let mut d = desk();
    add(&mut d, json!({"type": "memo"}), 0.0);
    add(&mut d, json!({"type": "memo"}), 0.0);
    d.command("/show/lock", &[Val::I(1)], 1.0);
    add(&mut d, json!({"type": "memo"}), 1.0);
    d.command("/show/undo", &[], 1.0);
    assert_eq!(d.runner.doc["cues"].as_array().unwrap().len(), 2);
    d.command("/show/go", &[], 1.0);
    assert_eq!(d.runner.playhead, "c2");
    d.command("/show/lock", &[Val::I(0)], 1.0);
    add(&mut d, json!({"type": "memo"}), 1.0);
    assert_eq!(d.runner.doc["cues"].as_array().unwrap().len(), 3);
}

/// Pause hält Klang, Restzeit und Wartezeiten an; weiter geht es an derselben Stelle.
#[test]
fn pause_und_weiter() {
    let mut d = desk();
    add(&mut d, json!({"type": "audio", "src": "lib:pfiff"}), 0.0);
    add(&mut d, json!({"type": "wait", "time": 3.0, "cont": "follow"}), 0.0);
    add(&mut d, json!({"type": "memo"}), 0.0);
    d.command("/show/fire", &[Val::S("c1".into())], 0.0);
    d.command("/show/fire", &[Val::S("c2".into())], 0.0);
    d.advance(0.5);
    d.command("/show/pause", &[], 1.0);
    let ev = decode(&d.advance(1.5));
    assert_eq!(count(&ev, "/n_run", ""), 1, "Quelle steht: {ev:?}");
    d.advance(60.0);
    let st: serde_json::Value = serde_json::from_str(&d.runner.state_json(60.0)).unwrap();
    assert_eq!((&st["active"][0]["hold"], &st["active"][0]["el"]), (&json!(true), &json!(1.0)));
    d.command("/show/pause", &[], 61.0);
    let ev = decode(&d.advance(61.9));
    assert_eq!(count(&ev, "/n_run", ""), 1, "Quelle läuft wieder: {ev:?}");
    assert!(d.runner.is_active("c1") && d.runner.is_active("c2"));
    d.advance(62.1); // Einzelton 2 s: 1 s vor, 1 s nach der Pause
    assert!(!d.runner.is_active("c1") && d.runner.is_active("c2"));
    d.advance(63.1);
    assert!(!d.runner.is_active("c2"));
    // schnell hin und her: die Quelle bleibt an
    d.command("/show/fire", &[Val::S("c1".into())], 70.0);
    d.advance(70.1);
    d.command("/show/pause", &[Val::S("c1".into())], 70.2);
    d.command("/show/pause", &[Val::S("c1".into())], 70.25);
    let runs = d.advance(71.0).into_iter().filter(|e| e.msg.starts_with(b"/n_run")).map(|e| e.msg[e.msg.len() - 1]).collect::<Vec<_>>();
    assert_eq!(runs, vec![1]);
}

/// Cues, die sich gegenseitig starten, dürfen den Server nicht festfahren.
#[test]
fn kreis_wird_abgebrochen() {
    let mut d = desk();
    add(&mut d, json!({"type": "start", "target": "c2"}), 0.0);
    add(&mut d, json!({"type": "start", "target": "c1"}), 0.0);
    add(&mut d, json!({"type": "audio", "src": "lib:atmo"}), 0.0);
    d.command("/show/fire", &[Val::S("c3".into())], 0.5);
    d.command("/show/fire", &[Val::S("c1".into())], 1.0);
    d.advance(1.1);
    assert!(logs(&mut d).iter().any(|t| t.contains("im Kreis")));
    assert!(d.runner.is_active("c3") && !d.runner.is_active("c1"));
}

/// Neustart des ganzen Rechners: die wiederhergestellte Atmo lässt sich weiter aus der Cue-Liste anhalten.
#[test]
fn neustart_fuehrt_laufende_cues_weiter() {
    let show = json!({"next": 3, "cues": [{"id": "c1", "type": "audio", "src": "lib:atmo"},
                                          {"id": "c2", "type": "audio", "src": "lib:pfiff"}]}).to_string();
    let mut d = desk();
    d.open_show(&show, "x", 0.0).unwrap();
    assert_eq!(d.take_loads().len(), 3, "beim Öffnen geladen, nicht erst beim GO");
    d.command("/show/fire", &[Val::S("c1".into())], 0.0);
    d.command("/show/fire", &[Val::S("c2".into())], 0.0);
    d.advance(0.5);
    let saved = d.stage.autosave_data(0.5).to_string();
    let mut n = desk();
    n.open_show(&show, "x", 0.0).unwrap();
    n.restore(&saved, true, 0.0).unwrap();
    n.advance(1.0);
    assert_eq!(n.runner.active_ids(), vec!["c1".to_string()]);
    assert!(n.stage.has_obj("cue_c1") && !n.stage.has_obj("cue_c2"));
    n.command("/show/stop", &[Val::S("c1".into())], 2.0);
    n.advance(3.0);
    assert!(!n.stage.has_obj("cue_c1"));
}

#[test]
fn pruefung_nennt_was_nicht_gehen_wird() {
    let mut d = desk();
    d.stage.set_scene("da", r#"{"objects":[{"id":"a","src":"lib:weg","x":0,"y":0}]}"#);
    for c in [json!({"type": "audio"}), json!({"type": "audio", "src": "lib:fehlt"}), json!({"type": "scene", "scene": "da"}),
              json!({"type": "scene", "scene": "nix"}), json!({"type": "fade"}), json!({"type": "ma3", "cmd": "Go+"}),
              json!({"type": "msc"}), json!({"type": "audio", "src": "lib:atmo", "number": "1"}),
              json!({"type": "goto", "target": "c99"}), json!({"type": "audio", "src": "lib:atmo", "armed": false}),
              json!({"type": "stop"})] {
        add(&mut d, c, 0.0);
    }
    let got = d.check();
    let of = |id: &str| got.iter().filter(|x| x["id"] == id).map(|x| x["level"].as_str().unwrap()).collect::<Vec<_>>();
    for id in ["c2", "c3", "c4", "c5", "c6", "c7", "c9"] {
        assert_eq!(of(id), vec!["err"], "{id}");
    }
    assert_eq!((of("c1"), of("c8"), of("c10"), of("c11")), (vec!["err", "warn"], vec!["warn"], vec!["info"], vec![]));
}

#[test]
fn frueherer_stand_laesst_sich_zurueckholen() {
    let mut d = desk();
    add(&mut d, json!({"type": "memo", "name": "alt"}), 0.0);
    let old = d.runner.doc_json();
    add(&mut d, json!({"type": "memo", "name": "neu"}), 0.0);
    add(&mut d, json!({"type": "audio", "src": "lib:atmo"}), 0.0);
    d.command("/show/fire", &[Val::S("c3".into())], 0.5);
    d.runner.replace_doc(&old, 1.0).unwrap();
    assert_eq!(d.runner.doc["cues"].as_array().unwrap().len(), 1);
    assert_eq!(d.runner.doc["next"], 4, "Kennungen nicht doppelt vergeben");
    assert!(d.runner.active_ids().is_empty(), "ein Klang, den es damals nicht gab, läuft nicht unsichtbar weiter");
    d.command("/show/undo", &[], 1.0);
    assert_eq!(d.runner.doc["cues"].as_array().unwrap().len(), 3);
}
