//! Bild-Cues: welche Ebenen der Kern beschreibt und was `stagevideo` daraus zu jeder Zeit macht.
use serde_json::{json, Value};
use stagecore::show::{Kind, Out, Runner, Val};
use stagecore::video::{opacity, value, Play};
use std::collections::HashMap;

struct T {
    r: Runner,
    now: f64,
    log: Vec<(String, Vec<Val>)>,
    warn: Vec<String>,
}

impl T {
    fn new(cues: Value) -> T {
        let mut r = Runner::new();
        r.set_media(HashMap::from([("film.mp4".into(), 10.0), ("stumm.mp4".into(), 6.0), ("ton.wav".into(), 5.0)]));
        let k = |pic, still, sound| Kind { pic, still, sound };
        r.set_kinds(HashMap::from([("film.mp4".into(), k(true, false, true)), ("stumm.mp4".into(), k(true, false, false)),
                                   ("bild.png".into(), k(true, true, false)), ("ton.wav".into(), k(false, false, true))]));
        r.open(&json!({"cues": cues}).to_string(), "t", 0.0).unwrap();
        r.take_out();
        T { r, now: 0.0, log: vec![], warn: vec![] }
    }
    fn take(&mut self) {
        for o in self.r.take_out() {
            match o {
                Out::Engine { addr, args } => self.log.push((addr, args)),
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
    fn to(&mut self, t: f64) {
        while self.now < t - 1e-9 {
            self.now = (self.now + 0.005).min(t);
            self.r.tick(self.now);
            self.take();
        }
    }
    fn layers(&self) -> Vec<Value> {
        self.r.video_json()["layers"].as_array().unwrap().clone()
    }
    /// (Cue, Deckkraft, Stelle) aller Ebenen jetzt
    fn seen(&self) -> Vec<(String, f64, Option<f64>)> {
        let r = |v: f64| (v * 100.0).round() / 100.0;
        self.layers().iter().map(|l| (l["id"].as_str().unwrap().to_string(), r(opacity(l, self.now)),
                                      Play::parse(&l["play"]).map(|p| r(p.at(self.now))))).collect()
    }
    fn addrs(&self) -> Vec<&str> {
        self.log.iter().map(|l| l.0.as_str()).collect()
    }
    fn on(&self) -> Vec<String> {
        self.r.active_ids()
    }
}
fn v(id: &str, src: &str, more: Value) -> Value {
    let mut c = json!({"id": id, "type": "video", "src": src});
    for (k, x) in more.as_object().unwrap() {
        c[k] = x.clone();
    }
    c
}
fn see(id: &str, a: f64, p: impl Into<Option<f64>>) -> (String, f64, Option<f64>) {
    (id.into(), a, p.into())
}

#[test]
fn film_mit_ton_und_ohne() {
    let mut x = T::new(json!([v("a", "file:film.mp4", json!({"start": 2.0, "fadeIn": 1.0, "fadeOut": 2.0})), v("b", "file:stumm.mp4", json!({}))]));
    x.fire("a");
    assert_eq!(x.addrs(), ["/cue/play"], "die Tonspur spielt die Klang-Ebene");
    x.to(0.5);
    assert_eq!(x.seen(), [see("a", 0.5, 2.5)]);
    x.to(7.0);
    assert_eq!(x.seen(), [see("a", 0.5, 9.0)], "blendet vor dem Ende aus");
    x.to(8.1);
    assert!(x.seen().is_empty() && x.on().is_empty());
    x.log.clear();
    x.fire("b");
    x.to(20.0);
    assert!(x.log.is_empty() && x.warn.is_empty(), "stummer Film: nichts an die Klang-Ebene, {:?}", x.log);
    assert!(x.on().is_empty());
}

#[test]
fn schleife_springt_auch_wenn_die_meldung_spaet_kommt() {
    let mut x = T::new(json!([v("a", "file:stumm.mp4", json!({"loops": 0, "slices": [[2.0, 3]]}))]));
    x.fire("a");
    x.to(5.0);
    let old = x.layers()[0].clone();
    assert_eq!(x.seen(), [see("a", 1.0, 5.0)]);
    x.to(6.5);
    assert_eq!(x.seen(), [see("a", 1.0, 2.5)]);
    assert!((Play::parse(&old["play"]).unwrap().at(6.5) - 2.5).abs() < 1e-3);
    x.cmd("/show/devamp", &["a".into()]);
    x.to(10.5);
    assert_eq!(x.seen(), [see("a", 1.0, 0.5)], "Abschnitt verlassen, die ganze Folge läuft weiter");
}

#[test]
fn stehen_bleiben_am_ende_und_folgen() {
    let mut x = T::new(json!([v("a", "file:film.mp4", json!({"hold": true, "cont": "follow"})), v("b", "file:bild.png", json!({"layer": 2}))]));
    x.fire("a");
    x.to(10.5);
    assert_eq!(x.seen(), [see("a", 1.0, 10.0), see("b", 1.0, None)], "letztes Bild steht, der nächste ist gestartet");
    x.log.clear();
    x.cmd("/show/pause", &[]);
    x.cmd("/show/pause", &[]);
    x.to(12.0);
    assert_eq!(x.on(), ["a", "b"]);
    assert!(x.log.is_empty(), "der Ton ist längst weg: {:?}", x.log);
    x.cmd("/show/seek", &["a".into(), Val::F(3.0)]);
    x.to(13.0);
    assert_eq!(x.seen().last(), Some(&see("a", 1.0, 4.0)), "zurückspringen spielt wieder");
}

#[test]
fn ziehen_wirkt_sofort_und_aendert_die_show_erst_beim_loslassen() {
    let mut x = T::new(json!([v("a", "file:bild.png", json!({"pic": {"x": 0.1}}))]));
    x.fire("a");
    x.to(1.0);
    x.cmd("/show/pic", &["a".into(), "x".into(), Val::F(0.3), "scale".into(), Val::F(2.0), "quatsch".into(), Val::F(1.0)]);
    let l = x.layers()[0].clone();
    assert_eq!((value(&l, "x", 1.0), value(&l, "scale", 1.0)), (0.3, 2.0));
    assert_eq!(x.r.doc["cues"][0]["pic"], json!({"x": 0.1}));
    x.r.op(&json!({"op": "set", "id": "a", "patch": {"pic": {"x": 0.35, "scale": 2.0}}}), 1.5).unwrap();
    let l = x.layers()[0].clone();
    assert_eq!((value(&l, "x", 2.0), value(&l, "scale", 2.0)), (0.35, 2.0));
    x.cmd("/show/pic", &["a".into()]);
}

#[test]
fn blenden_lage_und_nur_bild() {
    let mut x = T::new(json!([
        v("a", "file:film.mp4", json!({"pic": {"x": 0.25, "scale": 0.5}})),
        {"id": "f", "type": "fade", "target": "a", "time": 2.0, "stop": false, "only": "pic", "pic": {"x": -0.25, "scale": 1.0}},
        {"id": "r", "type": "fade", "target": "a", "time": 1.0, "stop": false, "only": "pic", "rel": true, "pic": {"scale": 0.5, "rot": 90}},
        {"id": "o", "type": "fade", "target": "a", "time": 1.0}]));
    x.fire("a");
    x.to(1.0);
    x.log.clear();
    x.fire("f");
    x.to(2.0);
    let l = &x.layers()[0];
    assert!(value(l, "x", 2.0).abs() < 1e-6 && (value(l, "scale", 2.0) - 0.75).abs() < 1e-6 && value(l, "opacity", 2.0) == 1.0);
    assert!(x.log.is_empty(), "nur Bild: der Ton bleibt");
    x.to(3.5);
    x.fire("r");
    x.to(5.0);
    let l = &x.layers()[0];
    assert_eq!((value(l, "x", 5.0), value(l, "scale", 5.0), value(l, "rot", 5.0)), (-0.25, 0.5, 90.0));
    x.fire("o");
    x.to(5.5);
    assert_eq!(x.seen(), [see("a", 0.5, 5.5)], "gewöhnliche Blende nimmt das Bild mit");
    assert!(x.addrs().contains(&"/obj/cue_a/gain"));
    x.to(6.3);
    assert!(x.seen().is_empty() && x.on().is_empty());
}

#[test]
fn stopp_blendet_aus_und_neustart_ueberlappt() {
    let mut x = T::new(json!([v("a", "file:stumm.mp4", json!({})), v("t", "text", json!({"text": "Pause", "dur": 3.0}))]));
    x.fire("a");
    x.to(1.0);
    x.cmd("/show/stop", &["a".into(), Val::F(2.0)]);
    x.to(2.0);
    assert_eq!(x.seen(), [see("a", 0.5, 2.0)], "läuft beim Ausblenden weiter");
    x.fire("a");
    x.to(2.5);
    assert_eq!(x.seen(), [see("a", 0.25, 2.5), see("a", 1.0, 0.5)]);
    x.to(3.2);
    assert_eq!(x.seen().len(), 1);
    x.cmd("/show/panic", &[Val::F(0.5)]);
    x.fire("t");
    x.to(4.0);
    assert_eq!(x.seen(), [see("t", 1.0, None)]);
    x.to(6.3);
    assert!(x.seen().is_empty(), "Standzeit ist um");
}

#[test]
fn pause_friert_das_bild_ein() {
    let mut x = T::new(json!([v("a", "file:stumm.mp4", json!({}))]));
    x.fire("a");
    x.to(2.0);
    x.cmd("/show/pause", &[]);
    x.to(4.0);
    assert_eq!(x.seen(), [see("a", 1.0, 2.0)]);
    x.cmd("/show/pause", &[]);
    x.to(5.0);
    assert_eq!(x.seen(), [see("a", 1.0, 3.0)]);
}

#[test]
fn vorladen_kennt_den_naechsten_go() {
    let mut x = T::new(json!([
        {"id": "g", "type": "group", "mode": "all"},
        v("a", "file:film.mp4", json!({"group": "g", "start": 3.0})), v("b", "file:bild.png", json!({"group": "g"})),
        {"id": "w", "type": "wait", "time": 1.0, "cont": "follow"}, v("c", "file:stumm.mp4", json!({"cont": "none"})),
        v("d", "text", json!({"text": "x"}))]));
    let soon = |x: &T| -> Vec<(String, f64)> {
        x.r.soon_json().as_array().unwrap().iter().map(|l| (l["id"].as_str().unwrap().into(), l["at"].as_f64().unwrap_or(-1.0))).collect()
    };
    assert_eq!(soon(&x), [("a".to_string(), 3.0), ("b".to_string(), -1.0)]);
    x.cmd("/show/go", &[]);
    assert_eq!(soon(&x), [("c".to_string(), 0.0)], "durch die Kette hindurch");
    x.cmd("/show/load", &["c".into(), Val::F(2.0)]);
    assert_eq!(soon(&x), [("c".to_string(), 2.0)]);
}

#[test]
fn aenderung_am_laufenden_bild_und_neustart() {
    let mut x = T::new(json!([v("a", "file:stumm.mp4", json!({})), v("b", "file:bild.png", json!({})),
        {"id": "f", "type": "fade", "target": "b", "time": 0.0, "stop": false, "pic": {"opacity": 0.3}}]));
    x.fire("a");
    x.fire("b");
    x.fire("f");
    x.to(1.0);
    x.cmd("/show/op", &[Val::S(json!({"op": "set", "id": "b", "patch": {"pic": {"x": 0.1}, "layer": 3}}).to_string())]);
    let l = x.layers();
    assert_eq!((l[1]["z"].as_i64(), value(&l[1], "x", 1.0), value(&l[1], "opacity", 1.0)), (Some(3), 0.1, 0.3), "{l:?}");
    // Absturz: neuer Kern mit derselben Show
    let (files, pics) = (x.r.playing(1.0), x.r.pics_saved(1.0));
    let mut y = T::new(x.r.doc["cues"].clone());
    y.now = 50.0;
    for p in &files {
        assert!(y.r.resume_file(p, 2.0, 50.0));
    }
    assert_eq!(y.r.resume_pics(&pics, 2.0, 50.0), 1);
    y.to(51.0);
    assert_eq!(y.seen(), [see("a", 1.0, 4.0), see("b", 0.3, None)]);
}

#[test]
fn pruefung_und_fehler() {
    let mut x = T::new(json!([v("a", "", json!({})), v("b", "file:weg.mp4", json!({})), v("c", "text", json!({})), v("d", "color:#102030", json!({}))]));
    let c: Vec<String> = x.r.check(&[], &[]).iter().map(|c| format!("{} {}", c["id"].as_str().unwrap(), c["text"].as_str().unwrap())).collect();
    assert_eq!(c, ["a kein Bild gewählt", "b Datei „weg.mp4“ fehlt", "c Text ist leer"]);
    x.fire("b");
    assert_eq!(x.warn.len(), 1);
    assert!(x.seen().is_empty());
    x.fire("d");
    assert_eq!(x.seen(), [see("d", 1.0, None)]);
}
