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
    assert_eq!(count(&ev, "/s_new", "agPatch"), 4, "a→Hall, Hall→Echo, Echo→b, Echo→diffus");
    assert_eq!(count(&ev, "/s_new", "agPatchMono"), 1, "b → Raumhall");
    assert_eq!(count(&ev, "/s_new", "spatSP"), 2, "b hat jetzt einen Ton-Eingang und wird zweikanalig");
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
