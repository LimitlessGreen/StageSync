//! Ablauf-Maschine: Gruppenarten, Ketten mit Nachlauf, zweites Auslösen, Laden auf Zeit, Dateien, Listen, Carts.
use serde_json::{json, Value};
use stagecore::show::{variant, Out, Runner, Val};
use std::collections::HashMap;

struct T {
    r: Runner,
    now: f64,
    /// (Zeit, Adresse, Argumente) aller Befehle an die Klang-Ebene
    log: Vec<(f64, String, Vec<Val>)>,
    warn: Vec<String>,
}

impl T {
    fn new(cues: Value) -> T {
        T::with(json!({"cues": cues}))
    }
    fn with(doc: Value) -> T {
        let mut r = Runner::new();
        r.set_library(r#"{"sounds":{"kurz":{"mode":"oneshot","seconds":2.0},"meer":{"mode":"loop","seconds":9.0}}}"#).unwrap();
        r.set_media(HashMap::from([("a.wav".into(), 10.0), ("b.wav".into(), 20.0), ("c.wav".into(), 4.0), (variant("a.wav", 2.0), 5.0)]));
        r.open(&doc.to_string(), "t", 0.0).unwrap();
        r.take_out();
        T { r, now: 0.0, log: vec![], warn: vec![] }
    }
    fn take(&mut self) {
        for (t, o) in self.r.take_out_timed() {
            match o {
                Out::Engine { addr, args } => self.log.push((t, addr, args)),
                Out::Log { level, text } if level != "info" => self.warn.push(text),
                _ => {}
            }
        }
    }
    fn cmd(&mut self, addr: &str, args: &[Val]) {
        self.r.command(addr, args, false, self.now);
        self.take();
    }
    fn fire(&mut self, id: &str) {
        self.cmd("/show/fire", &[id.into()]);
    }
    fn go(&mut self) {
        self.cmd("/show/go", &[]);
    }
    /// bis `t` in 5-ms-Schritten, wie der Server
    fn to(&mut self, t: f64) {
        while self.now < t - 1e-9 {
            self.now = (self.now + 0.005).min(t);
            self.r.tick(self.now);
            self.take();
        }
    }
    fn on(&self) -> Vec<String> {
        let mut v = self.r.active_ids();
        v.sort();
        v
    }
    fn state(&self) -> Value {
        serde_json::from_str(&self.r.state_json(self.now)).unwrap()
    }
    /// wann was gestartet wurde: Memo-Cues melden sich über ihre Engine-Adresse
    fn starts(&self) -> Vec<(f64, String)> {
        self.log
            .iter()
            .filter(|l| l.1.starts_with("/t/") || l.1 == "/cue/play" || l.1 == "/cue/add")
            .map(|l| ((l.0 * 1000.0).round() / 1000.0, if l.1.starts_with("/t/") { l.1[3..].to_string() } else { l.2[0].text()[4..].to_string() }))
            .collect()
    }
    fn at(&self, addr: &str) -> Vec<(f64, Vec<Val>)> {
        self.log.iter().filter(|l| l.1 == addr).map(|l| (l.0, l.2.clone())).collect()
    }
}
trait Text {
    fn text(&self) -> String;
    fn num(&self) -> f64;
}
impl Text for Val {
    fn text(&self) -> String {
        if let Val::S(s) = self { s.clone() } else { String::new() }
    }
    fn num(&self) -> f64 {
        match self {
            Val::F(f) => *f,
            Val::I(i) => *i as f64,
            _ => f64::NAN,
        }
    }
}

/// kurzer Cue, der sich mit seiner Kennung meldet
fn t(id: &str, more: Value) -> Value {
    with(json!({"id": id, "type": "engine", "addr": format!("/t/{id}")}), more)
}
fn wait(id: &str, sec: f64, more: Value) -> Value {
    with(json!({"id": id, "type": "wait", "time": sec}), more)
}
fn file(id: &str, name: &str, more: Value) -> Value {
    with(json!({"id": id, "type": "audio", "src": format!("file:{name}")}), more)
}
fn with(mut a: Value, b: Value) -> Value {
    for (k, v) in b.as_object().unwrap() {
        a[k] = v.clone();
    }
    a
}
fn at(v: &[(f64, &str)]) -> Vec<(f64, String)> {
    v.iter().map(|(t, s)| (*t, s.to_string())).collect()
}
fn near(a: f64, b: f64) -> bool {
    (a - b).abs() < 1e-6
}

#[test]
fn zusatzfelder_nur_wenn_gesetzt() {
    let t = T::new(json!([
        {"id": "a", "type": "audio", "src": "lib:kurz", "post": 0, "second": "", "loops": 1, "rate": 1.0, "quatsch": 5},
        {"id": "b", "type": "audio", "src": "lib:kurz", "post": "2.5", "loops": 0, "env": [[1, -3]], "levels": [1]},
        {"id": "m", "type": "msc", "list": "7"},
        {"id": "g", "type": "group", "mode": "unsinn"}]));
    let c = &t.r.doc["cues"];
    for k in ["post", "second", "loops", "rate", "quatsch", "env", "inlist"] {
        assert!(c[0].get(k).is_none(), "{k} hat den Vorgabewert");
    }
    assert_eq!((c[1]["post"].as_f64(), c[1]["loops"].as_i64()), (Some(2.5), Some(0)));
    assert_eq!(c[1]["env"], json!([[1, -3]]));
    assert!(c[1].get("levels").is_none(), "falscher Typ zählt nicht");
    assert_eq!((c[2]["list"].as_str(), c[3]["mode"].as_str()), (Some("7"), Some("all")));
}

#[test]
fn nachlauf_wartet_vor_dem_naechsten() {
    let mut x = T::new(json!([
        t("a", json!({"cont": "continue", "post": 2.0})), wait("w", 1.0, json!({"cont": "follow", "post": 0.5})), t("b", json!({})), t("c", json!({}))]));
    x.go();
    assert_eq!(x.r.playhead, "c", "GO springt hinter die ganze Kette");
    x.to(1.0);
    assert_eq!(x.state()["post"], json!([{"id": "a", "el": 1.0, "of": 2.0}]));
    x.cmd("/show/pause", &[]);
    x.to(4.0);
    x.cmd("/show/pause", &[]);
    x.to(10.0);
    // 3 s Pause: Kette läuft bei 5 weiter, Ende des Wartens 6, Nachlauf 0,5
    assert_eq!(x.starts(), at(&[(0.0, "a"), (6.5, "b")]));
    // Stopp nimmt auch den Nachlauf mit
    x.fire("a");
    x.cmd("/show/stop", &[]);
    x.to(20.0);
    assert_eq!(x.starts().len(), 3);
}

#[test]
fn gruppe_laeuft_bis_alles_darin_fertig_ist() {
    let mut x = T::new(json!([
        {"id": "g", "type": "group", "mode": "all", "cont": "follow"},
        file("a", "a.wav", json!({"group": "g", "loops": 2})),
        {"id": "h", "type": "group", "mode": "one", "group": "g"},
        t("k1", json!({"group": "h", "cont": "continue", "post": 24.0})), t("k2", json!({"group": "h", "cont": "continue"})),
        t("z", json!({}))]));
    x.go();
    assert_eq!(x.r.playhead, "", "weder der Inhalt der Gruppe noch z, das von selbst folgt");
    assert_eq!(x.state()["active"][0]["dur"], json!(24.0));
    x.to(21.0);
    assert_eq!(x.on(), ["g", "h"], "der Nachlauf in der inneren Gruppe hält beide offen");
    x.to(30.0);
    // die Kette endet an der Gruppengrenze, „folgt danach“ der Gruppe startet z – genau einmal
    assert_eq!(x.starts(), at(&[(0.0, "a"), (0.0, "k1"), (24.0, "k2"), (24.0, "z")]));
    assert!(x.on().is_empty());
}

#[test]
fn der_reihe_nach_geht_hinter_der_gruppe_weiter() {
    let mut x = T::new(json!([
        {"id": "g", "type": "group", "mode": "first", "cont": "continue"}, t("a", json!({"group": "g"})),
        t("b", json!({"group": "g", "cont": "continue"})), t("c", json!({}))]));
    x.go();
    assert_eq!((x.r.playhead.as_str(), x.starts().len()), ("b", 1), "die Gruppe startet ihren ersten Cue nur einmal");
    x.go();
    assert_eq!(x.starts(), at(&[(0.0, "a"), (0.0, "b"), (0.0, "c")]));
}

#[test]
fn zufall_zieht_jeden_einmal_je_runde() {
    let kids: Vec<Value> = ["a", "b", "c", "d"].iter().map(|k| t(k, json!({"group": "g"}))).collect();
    let mut cues = vec![json!({"id": "g", "type": "group", "mode": "random"})];
    cues.extend(kids);
    let mut x = T::new(json!(cues));
    for _ in 0..12 {
        x.fire("g");
    }
    let s: Vec<String> = x.starts().into_iter().map(|s| s.1).collect();
    assert_eq!(s.len(), 12);
    let mut first = s[..4].to_vec();
    first.sort();
    assert_eq!(first, ["a", "b", "c", "d"]);
    assert!(s.windows(2).all(|w| w[0] != w[1]), "nie zweimal derselbe: {s:?}");
    assert!(x.on().is_empty());
}

#[test]
fn playlist_blendet_ueber() {
    let mut x = T::new(json!([
        {"id": "p", "type": "group", "mode": "playlist", "xfade": 2.0, "loop": true, "second": "next"},
        file("a", "a.wav", json!({"group": "p"})), file("u", "b.wav", json!({"group": "p", "armed": false})),
        file("c", "c.wav", json!({"group": "p", "fadeIn": 0.0}))]));
    x.go();
    assert_eq!(x.state()["active"][0]["track"], json!([1, 2]));
    x.to(11.0);
    // a: 10 s, Überblendung bei 8; c: 4 s lang, also höchstens 2 s Überblendung → 10
    assert_eq!(x.starts(), at(&[(0.0, "a"), (8.0, "c"), (10.0, "a")]));
    let p: Value = serde_json::from_str(&x.at("/cue/play")[1].1[1].text()).unwrap();
    assert_eq!(p["fadeIn"], json!(2.0));
    let rm = x.at("/obj/cue_a/remove");
    assert!(near(rm[0].0, 8.0) && rm[0].1[0].num() == 2.0);
    // zweites Auslösen: nächster Titel
    x.fire("p");
    assert_eq!(x.starts().last().unwrap(), &(11.0, "c".to_string()));
    x.cmd("/show/stop", &["p".into()]);
    x.to(30.0);
    assert!(x.on().is_empty() && x.starts().len() == 4);
}

#[test]
fn playlist_ohne_blende_schliesst_genau_an_und_endet() {
    let mut x = T::new(json!([
        {"id": "p", "type": "group", "mode": "playlist", "cont": "follow"}, file("a", "a.wav", json!({"group": "p"})),
        file("c", "c.wav", json!({"group": "p"})), t("z", json!({}))]));
    x.go();
    x.to(5.0);
    x.cmd("/show/pause", &["p".into()]);
    x.to(6.15);
    x.cmd("/show/pause", &["p".into()]);
    x.to(20.0);
    // 1,15 s Pause, davon klingt der Ton 0,15 s aus und läuft so lange noch weiter
    assert_eq!(x.starts(), at(&[(0.0, "a"), (11.0, "c"), (15.0, "z")]));
}

#[test]
fn zweites_ausloesen() {
    let mut x = T::new(json!([
        file("n", "a.wav", json!({"second": "none"})), file("s", "a.wav", json!({"second": "stop"})),
        file("d", "a.wav", json!({"second": "devamp", "loops": 0})), file("r", "a.wav", json!({}))]));
    for id in ["n", "s", "d", "r"] {
        x.fire(id);
    }
    x.to(1.0);
    for id in ["n", "s", "d", "r"] {
        x.fire(id);
    }
    assert_eq!(x.on(), ["d", "n", "r"]);
    assert_eq!(x.starts().last().unwrap(), &(1.0, "r".to_string()), "ohne Angabe: neu starten, wie bisher");
    x.to(10.5);
    assert_eq!(x.on(), ["r"], "die Endlosschleife hört nach dem Durchgang auf");
    // in der Pause heißt Auslösen: weiter
    x.fire("n");
    x.cmd("/show/pause", &["n".into()]);
    x.to(12.0);
    x.fire("n");
    assert!(!x.r.is_held("n"));
}

#[test]
fn andere_ausblenden_und_absenken() {
    let mut x = T::new(json!([
        {"id": "m", "type": "audio", "src": "lib:meer"}, {"id": "g", "type": "group", "mode": "all"},
        file("b", "b.wav", json!({"group": "g"})),
        file("v", "c.wav", json!({"duck": -12.0, "duckTime": 0.5})),
        file("n", "a.wav", json!({"over": "peers", "overTime": 3.0}))]));
    x.fire("m");
    x.to(1.0);
    x.fire("v");
    x.fire("g");
    x.to(8.0);
    let d = |x: &T, o: &str| -> Vec<(f64, f64, f64)> {
        x.at(&format!("/obj/cue_{o}/duck")).iter().map(|e| ((e.0 * 100.0).round() / 100.0, e.1[0].num(), e.1[1].num())).collect()
    };
    assert_eq!(d(&x, "m"), [(1.0, -12.0, 0.5), (5.0, 0.0, 0.5)]);
    assert_eq!(d(&x, "b"), [(1.0, -12.0, 0.0), (5.0, 0.0, 0.5)], "startet schon leise");
    assert!(d(&x, "v").is_empty());
    x.fire("n");
    assert_eq!(x.on(), ["n"], "Nachbarn samt Gruppeninhalt");
    assert_eq!(x.at("/obj/cue_b/remove")[0].1[0].num(), 3.0);
}

#[test]
fn laden_auf_zeit_geht_durch_die_ganze_folge() {
    let mut x = T::new(json!([
        {"id": "g", "type": "group", "mode": "one"},
        wait("w", 5.0, json!({"group": "g", "cont": "follow", "pre": 1.0})), t("e", json!({"group": "g", "cont": "continue"})),
        {"id": "s", "type": "scene", "scene": "wald", "fade": 4.0, "group": "g", "cont": "continue", "post": 3.0},
        file("a", "a.wav", json!({"group": "g"})), {"id": "l", "type": "load", "target": "g", "at": -6.0}]));
    x.fire("l");
    assert_eq!(x.state()["loaded"], json!({"g": -6.0}));
    x.fire("g");
    // Folge: 1 + 5 + 3 + 10 = 19 s, Einstieg bei 13: Datei seit 4 s, Szene längst fertig geblendet
    let p: Value = serde_json::from_str(&x.at("/cue/play")[0].1[1].text()).unwrap();
    assert!(near(p["at"].as_f64().unwrap(), 4.0));
    assert_eq!(x.at("/scene/load")[0].1, [Val::S("wald".into()), Val::F(0.05)]);
    assert!(x.at("/t/e").is_empty(), "einmalige Befehle davor werden nicht nachgeholt");
    x.to(6.1);
    assert!(x.on().is_empty());
    x.fire("g");
    assert_eq!(x.on(), ["g", "w"], "gilt nur für das nächste Auslösen");
}

#[test]
fn devamp_startet_den_naechsten_im_takt() {
    let mut x = T::new(json!([
        file("a", "a.wav", json!({"slices": [[2.0, -1], [4.0, 1]]})),
        {"id": "d", "type": "devamp", "target": "a", "next": true}, t("z", json!({})), {"id": "h", "type": "devamp", "target": "a", "halt": true}]));
    x.go();
    x.to(5.0);
    let s = x.state();
    assert!(near(s["active"][0]["pos"].as_f64().unwrap(), 3.0) && s["active"][0]["dur"] == json!(-1.0));
    x.go();
    assert_eq!(x.r.playhead, "z");
    assert_eq!(x.at("/cue/seg").last().unwrap().1[1..], [Val::F(4.0), Val::F(6.0)], "nächster Abschnitt neu vorgemerkt");
    x.to(20.0);
    assert_eq!(x.starts(), at(&[(0.0, "a"), (6.0, "z")]));
    assert!(near(x.at("/obj/cue_a/remove")[0].0, 12.0));
    // „Ziel anhalten“: Schluss am Ende des Durchgangs
    x.log.clear();
    x.fire("a");
    x.to(23.0);
    x.fire("h");
    x.to(30.0);
    assert!(near(x.at("/obj/cue_a/remove")[0].0, 24.0));
    assert_eq!(x.at("/cue/seg").last().unwrap().1[2], Val::F(-1.0));
    // läuft das Ziel nicht, kommt der nächste trotzdem – mit Hinweis
    x.fire("d");
    assert_eq!((x.starts().last().unwrap().1.as_str(), x.warn.len()), ("z", 1));
}

#[test]
fn springen_pause_und_rueckmeldung() {
    let mut x = T::new(json!([file("a", "a.wav", json!({"env": [[0.0, 0.0], [10.0, -20.0]]})), {"id": "p", "type": "pause", "target": "a"},
                              {"id": "s", "type": "start", "target": "a"}]));
    x.fire("a");
    x.to(1.0);
    x.cmd("/show/seek", &["a".into(), Val::F(6.0)]);
    let p: Value = serde_json::from_str(&x.at("/cue/play")[1].1[1].text()).unwrap();
    assert!(near(p["at"].as_f64().unwrap(), 6.0) && near(p["env"].as_f64().unwrap(), -12.0));
    x.to(2.0);
    x.fire("p");
    x.fire("p"); // hält an, schaltet nicht um
    assert!(x.r.is_held("a"));
    x.to(5.0);
    assert!(near(x.state()["active"][0]["pos"].as_f64().unwrap(), 7.0));
    x.fire("s");
    x.to(7.8);
    assert_eq!(x.on(), ["a"]);
    x.to(7.86);
    assert!(x.on().is_empty());
    // hinter dem Ende: fertig
    x.fire("a");
    x.cmd("/show/seek", &["a".into(), Val::F(99.0)]);
    assert!(x.on().is_empty());
}

#[test]
fn tempo_mit_gleicher_tonhoehe_und_tempo_blende() {
    let mut x = T::new(json!([
        file("a", "a.wav", json!({"rate": 2.0, "keep": true, "start": 4.0})), file("b", "b.wav", json!({"rate": 1.5, "keep": true})),
        file("c", "a.wav", json!({})), {"id": "f", "type": "fade", "target": "c", "rel": true, "gain": -6.0, "rate": 2.0, "time": 1.0, "stop": false, "curve": "s"}]));
    assert_eq!(x.r.wanted(), [("b.wav".to_string(), 1.5)]);
    x.fire("a");
    let p: Value = serde_json::from_str(&x.at("/cue/play")[0].1[1].text()).unwrap();
    assert_eq!((p["src"].as_str().unwrap(), p["at"].as_f64(), p["rate"].as_f64()), ("file:a.wav@2000", Some(2.0), Some(1.0)));
    x.to(1.0);
    assert!(near(x.state()["active"][0]["pos"].as_f64().unwrap(), 6.0), "Anzeige in Sekunden der Originaldatei");
    x.to(3.1);
    assert!(x.on().is_empty());
    x.fire("c");
    x.fire("f");
    x.to(20.0);
    assert_eq!(x.at("/obj/cue_c/gainby")[0].1, [Val::F(-6.0), Val::F(1.0), Val::S("s".into())]);
    let rates = x.at("/cue/rate");
    assert!(rates.len() >= 20 && near(rates.last().unwrap().1[1].num(), 2.0));
    // 1 s Blende von 1 auf 2 spielt 1/ln 2 s, dann doppelt so schnell
    let end = x.at("/obj/cue_c/remove")[0].0 - 3.1;
    assert!((end - (1.0 + (10.0 - 1.4427) / 2.0)).abs() < 0.03, "{end}");
}

#[test]
fn scharf_ziel_und_zuruecksetzen_nur_fuer_diesen_lauf() {
    let mut x = T::new(json!([
        {"id": "u", "type": "disarm", "target": "a"}, {"id": "z", "type": "target", "target": "s", "to": "b"}, t("a", json!({"cont": "continue", "skip": true})),
        t("b", json!({})), {"id": "s", "type": "start", "target": "a"}, {"id": "r", "type": "reset"}]));
    let before = x.r.doc_json();
    x.go();
    x.go();
    assert_eq!(x.r.playhead, "b", "übergangener Cue bekommt keinen Zeiger");
    x.fire("a");
    x.fire("s");
    assert_eq!(x.starts(), at(&[(0.0, "b"), (0.0, "b")]));
    assert_eq!((x.state()["arm"].clone(), x.state()["retarget"].clone()), (json!({"a": false}), json!({"s": "b"})));
    x.fire("r");
    x.fire("s");
    assert_eq!(x.starts().last().unwrap().1, "b", "a läuft wieder und nimmt b mit");
    assert_eq!(x.starts().len(), 4);
    assert_eq!(x.r.doc_json(), before);
}

#[test]
fn listen_und_carts() {
    let mut x = T::with(json!({"lists": [{"id": "l2", "name": "Zwei"}, {"id": "k", "name": "Tasten", "kind": "cart", "rows": 99}],
        "cues": [t("a", json!({})), t("x", json!({"inlist": "l2"})), t("b", json!({})), t("y", json!({"inlist": "l2"})),
                 t("k1", json!({"inlist": "k", "cont": "continue", "cell": 3})), t("k2", json!({"inlist": "k", "cell": 4}))]}));
    assert_eq!(x.r.doc["lists"][1], json!({"id": "k", "name": "Tasten", "kind": "cart", "rows": 15, "cols": 4}));
    x.go();
    assert_eq!(x.r.playhead, "b");
    x.cmd("/show/golist", &["l2".into()]);
    assert_eq!((x.r.playhead.as_str(), x.r.cur.as_str()), ("b", ""));
    x.cmd("/show/cuelist", &["l2".into()]);
    assert_eq!(x.r.playhead, "y", "jede Liste behält ihren Zeiger");
    assert_eq!(x.state()["heads"], json!({"": "b"}));
    x.fire("k1");
    assert_eq!(x.starts(), at(&[(0.0, "a"), (0.0, "x"), (0.0, "k1")]), "im Cart gibt es keine Ketten");
    x.cmd("/show/playhead", &["a".into()]);
    assert_eq!((x.r.cur.as_str(), x.r.playhead.as_str()), ("", "a"));
    x.cmd("/show/cuelist", &["l2".into()]);
    x.cmd("/show/op", &[json!({"op": "listdel", "id": "l2"}).to_string().as_str().into()]);
    assert_eq!((x.r.cur.as_str(), x.r.playhead.as_str(), x.r.doc["cues"].as_array().unwrap().len()), ("", "a", 4));
    x.cmd("/show/undo", &[]);
    assert_eq!(x.r.doc["lists"].as_array().unwrap().len(), 2);
    x.cmd("/show/redo", &[]);
    assert_eq!(x.r.doc["lists"].as_array().unwrap().len(), 1);
}

#[test]
fn tasten_und_uhrzeit() {
    let mut x = T::new(json!([file("a", "a.wav", json!({"key": "F1", "release": true})), t("t", json!({"key": "x"})),
        t("u", json!({"wall": "19:30", "days": "56"}))]));
    x.cmd("/show/key", &["f1".into(), Val::I(1)]);
    x.to(1.0);
    x.cmd("/show/key", &["f1".into(), Val::I(1)]); // Tastenwiederholung
    assert_eq!((x.on(), x.starts().len()), (vec!["a".to_string()], 1));
    x.cmd("/show/key", &["f1".into(), Val::I(0)]);
    assert!(x.on().is_empty());
    x.cmd("/show/key", &["x".into()]);
    assert_eq!(x.starts().last().unwrap().1, "t");
    let day = 19 * 3600 + 30 * 60;
    for (wd, n) in [(4, 0), (5, 1)] {
        for s in day - 2..day + 3 {
            x.r.on_clock(s, wd, x.now);
        }
        x.take();
        assert_eq!(x.at("/t/u").len(), n, "Wochentag {wd}");
    }
    x.r.on_clock(day - 60, 5, x.now);
    x.r.on_clock(day + 60, 5, x.now);
    x.take();
    assert_eq!(x.at("/t/u").len(), 1, "Uhr verstellt: nichts nachholen");
}

#[test]
fn bearbeiten_mehrere_einfuegen_gruppieren() {
    let mut x = T::new(json!([
        {"id": "g", "type": "group", "number": "1"}, t("a", json!({"group": "g", "number": "2"})),
        {"id": "s", "type": "start", "target": "a", "number": "3"}, t("z", json!({"number": "4"}))]));
    let op = |x: &mut T, o: Value| x.cmd("/show/op", &[o.to_string().as_str().into()]);
    let ids = |x: &T| -> Vec<String> { x.r.doc["cues"].as_array().unwrap().iter().map(|c| c["id"].as_str().unwrap().into()).collect() };
    op(&mut x, json!({"op": "set", "ids": ["a", "s"], "patch": {"color": "rot"}}));
    assert_eq!((&x.r.doc["cues"][1]["color"], &x.r.doc["cues"][2]["color"]), (&json!("rot"), &json!("rot")));
    op(&mut x, json!({"op": "set", "id": "g", "patch": {"group": "g"}}));
    assert_eq!(x.r.doc["cues"][0]["group"], "");
    let part: Vec<Value> = x.r.doc["cues"].as_array().unwrap()[..3].to_vec();
    op(&mut x, json!({"op": "paste", "cues": part, "after": "g"}));
    let n = ids(&x);
    assert_eq!((n.len(), &n[..2], n[5].as_str()), (7, &["g".to_string(), "a".into()][..], "s"), "hinter die Gruppe samt Inhalt");
    let c = x.r.doc["cues"].as_array().unwrap().clone();
    assert_eq!((&c[3]["group"], &c[4]["target"], &c[2]["number"]), (&c[2]["id"], &c[3]["id"], &json!("")));
    op(&mut x, json!({"op": "group", "ids": ["z", "g", "a"], "mode": "one", "name": "Neu"}));
    let c = x.r.doc["cues"].as_array().unwrap().clone();
    let at = c.iter().position(|c| c["name"] == "Neu").unwrap();
    assert_eq!((&c[at + 1]["id"], &c[at + 2]["id"], &c[at + 3]["id"]), (&json!("g"), &json!("a"), &json!("z")));
    assert_eq!((&c[at + 1]["group"], &c[at + 2]["group"], &c[at + 3]["group"]), (&c[at]["id"], &json!("g"), &c[at]["id"]));
    // eine Gruppe nicht in ihren eigenen Inhalt legen
    op(&mut x, json!({"op": "set", "id": c[at]["id"], "patch": {"group": "g"}}));
    assert_eq!(x.r.doc["cues"][at]["group"], "");
    op(&mut x, json!({"op": "renumber", "ids": ["s", "z"], "start": 10.0, "step": 0.5}));
    assert_eq!((x.r.cue("z").unwrap()["number"].clone(), x.r.cue("s").unwrap()["number"].clone()), (json!("10"), json!("10.5")));
    assert!(x.warn.is_empty(), "{:?}", x.warn);
}

#[test]
fn neustart_spielt_an_der_richtigen_stelle_weiter() {
    let doc = json!([file("a", "a.wav", json!({"loops": 0, "cont": "follow"})), t("b", json!({}))]);
    let mut x = T::new(doc.clone());
    x.fire("a");
    x.to(13.0);
    let saved = x.r.playing(13.0);
    let mut y = T::new(doc);
    assert!(y.r.resume_file(&saved[0], 4.0, 0.0));
    y.take();
    let p: Value = serde_json::from_str(&y.at("/cue/play")[0].1[1].text()).unwrap();
    assert!(near(p["at"].as_f64().unwrap(), 7.0), "13 + 4 = zweite Runde, 7 s");
    y.to(1.0);
    y.log.clear();
    y.r.replay(1.0);
    y.take();
    let p: Value = serde_json::from_str(&y.at("/cue/play")[0].1[1].text()).unwrap();
    assert!(near(p["at"].as_f64().unwrap(), 8.0));
    y.to(4.0);
    assert_eq!(y.on(), ["a"]);
}

#[test]
fn schleife_ohne_dauer_haengt_nicht() {
    let mut x = T::new(json!([{"id": "p", "type": "group", "mode": "playlist", "loop": true}, t("a", json!({"group": "p"})), t("b", json!({"group": "p"}))]));
    x.go();
    x.to(1.0);
    assert!(x.on().is_empty() && x.warn.iter().any(|w| w.contains("im Kreis")));
}

#[test]
fn aenderungen_am_laufenden_cue_wirken_sofort() {
    let mut x = T::new(json!([file("a", "a.wav", json!({}))]));
    let set = |x: &mut T, p: Value| x.cmd("/show/op", &[json!({"op": "set", "id": "a", "patch": p}).to_string().as_str().into()]);
    x.fire("a");
    x.to(3.0);
    set(&mut x, json!({"gain": -9.0}));
    assert_eq!(x.at("/obj/cue_a/gain")[0].1[0].num(), -9.0);
    assert_eq!(x.at("/cue/play").len(), 1, "ein Pegel setzt den Ton nicht neu an");
    set(&mut x, json!({"slices": [[2.0, -1], [4.0, 1]]}));
    let p: Value = serde_json::from_str(&x.at("/cue/play")[1].1[1].text()).unwrap();
    assert!(near(p["at"].as_f64().unwrap(), 3.0) && near(p["len"].as_f64().unwrap(), 1.0));
    x.to(30.0);
    assert_eq!(x.on(), ["a"], "läuft jetzt in der Schleife");
    set(&mut x, json!({"slices": [], "name": "neu"}));
    x.to(40.0);
    assert!(x.on().is_empty());
}

#[test]
fn sammelaenderung_ist_ein_schritt() {
    let mut x = T::new(json!([{"id": "a", "type": "memo", "number": "1"}, {"id": "b", "type": "memo", "number": "2"}]));
    let set = |id: &str, pre: f64| json!({"op": "set", "id": id, "patch": {"pre": pre}});
    x.r.op(&json!({"op": "batch", "ops": [set("a", 1.0), set("b", 2.0)]}), x.now).unwrap();
    let pre = |x: &T| x.r.doc["cues"].as_array().unwrap().iter().map(|c| c["pre"].as_f64().unwrap()).collect::<Vec<_>>();
    assert_eq!(pre(&x), [1.0, 2.0]);
    x.cmd("/show/undo", &[]);
    assert_eq!(pre(&x), [0.0, 0.0]);
    // geht eine Teiländerung schief, bleibt alles beim Alten
    let bad = json!({"op": "batch", "ops": [set("a", 1.0), set("weg", 2.0)]});
    assert!(x.r.op(&bad, x.now).is_err());
    assert_eq!(pre(&x), [0.0, 0.0]);
}
