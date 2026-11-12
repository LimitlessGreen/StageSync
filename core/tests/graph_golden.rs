//! Steuergraph gegen das alte Pult: dieselben Schritte wie in tools/graph_golden.py, dieselben Zielwerte je Takt.
//! Vergleichsbasis neu erzeugen: `python3 tools/graph_golden.py`
use serde_json::{json, Value};
use stagecore::graph::{Graph, V};
use stagecore::stage::P;

fn close(a: f64, b: f64) -> bool {
    (a - b).abs() <= 1e-6 * (1.0 + b.abs())
}

#[test]
fn graph_wie_altes_pult() {
    let g: Value = serde_json::from_str(include_str!("graph_golden.json")).unwrap();
    let mut gr = Graph::new(1);
    let none = |_: &str| -> Option<P> { None };
    let mut ticks = g["ticks"].as_array().unwrap().iter();
    let mut n = 0;
    for s in g["steps"].as_array().unwrap() {
        let x = s[1].as_f64().unwrap_or(0.0);
        match s[0].as_str().unwrap() {
            "set" => gr.set(Some(s[1].clone()), ""),
            "seek" => gr.seek(x),
            "play" => gr.playing = x > 0.0,
            "len" => gr.set_len(x),
            "tick" => {
                for _ in 0..x as usize {
                    let want = ticks.next().unwrap().as_array().unwrap();
                    let got = gr.tick(1.0 / 30.0, &none);
                    assert_eq!(got.len(), want.len(), "Takt {n}: Anzahl der Zielwerte");
                    for ((to, input, v), w) in got.iter().zip(want) {
                        let ctx = format!("Takt {n}, {to} {input}: {v:?} statt {}", w[2]);
                        assert_eq!(to, w[0].as_str().unwrap(), "{ctx}");
                        assert_eq!(input, w[1].as_str().unwrap(), "{ctx}");
                        match v {
                            V::N(x) => assert!(close(*x, w[2].as_f64().unwrap()), "{ctx}"),
                            V::P(p) => assert!(close(p.x, w[2][0].as_f64().unwrap())
                                && close(p.y, w[2][1].as_f64().unwrap()), "{ctx}"),
                            V::B(b) => assert_eq!(*b, w[2].as_bool().unwrap(), "{ctx}"),
                        }
                    }
                    n += 1;
                }
            }
            other => panic!("unbekannter Schritt {other}"),
        }
    }
    assert_eq!(n, 400);
}

fn run(doc: Value, ticks: usize) -> Vec<(String, String, V)> {
    let mut gr = Graph::new(1);
    gr.set(Some(doc), "");
    let mut last = Vec::new();
    for _ in 0..ticks {
        last = gr.tick(1.0 / 30.0, &|_| None);
    }
    last
}

/// Schalter, die im alten Pult wegen parseJSON nicht wirkten
#[test]
fn schalter_wirken() {
    // offener Pfad endet am letzten Punkt, geschlossener kehrt zum ersten zurück
    let path = |closed: bool| json!({"nodes": [{"id": "p", "type": "path",
        "p": {"pts": [[0, 0], [10, 0], [10, 10]], "dur": 1, "mode": "once", "closed": closed, "smooth": false}}],
        "links": [{"from": ["p", "pos"], "to": ["obj:x", "pos"]}]});
    assert_eq!(run(path(false), 40)[0].2, V::P(P::new(10.0, 10.0)));
    assert_eq!(run(path(true), 40)[0].2, V::P(P::new(0.0, 0.0)));
    // ohne weiche Kurven liegt die Hälfte des Weges genau auf der Ecke
    let half = json!({"nodes": [{"id": "p", "type": "path",
        "p": {"pts": [[0, 0], [10, 0], [10, 10]], "dur": 2, "smooth": false}}],
        "links": [{"from": ["p", "pos"], "to": ["obj:x", "pos"]}]});
    let V::P(q) = run(half, 30)[0].2 else { panic!() };
    assert!((q.x - 10.0).abs() < 1e-9 && q.y.abs() < 1e-9, "{q:?}");
    // map ohne Begrenzung rechnet über den Bereich hinaus
    let map = |clamp: bool| json!({"nodes": [{"id": "m", "type": "map",
        "p": {"val": 2, "inMin": 0, "inMax": 1, "outMin": 0, "outMax": 10, "clamp": clamp}}],
        "links": [{"from": ["m", "val"], "to": ["master", "gain"]}]});
    assert_eq!(run(map(true), 1)[0].2, V::N(10.0));
    assert_eq!(run(map(false), 1)[0].2, V::N(20.0));
    // Kurve ohne Umlauf hält vor dem ersten und nach dem letzten Punkt
    let curve = json!({"len": 10, "nodes": [{"id": "c", "type": "curve",
        "p": {"keys": [[2, 1], [5, 3]], "wrap": false}}], "links": [{"from": ["c", "val"], "to": ["master", "gain"]}]});
    assert_eq!(run(curve.clone(), 30)[0].2, V::N(1.0)); // t = 1
    assert_eq!(run(curve, 210)[0].2, V::N(3.0)); // t = 7
}

/// Zufallsknoten bleiben in ihren Grenzen, Auslöser kommen im eingestellten Abstand.
#[test]
fn zufall_in_grenzen() {
    let doc = json!({"nodes": [
        {"id": "r", "type": "rand", "p": {"min": 2, "max": 4, "interval": 1, "glide": 0.5}},
        {"id": "z", "type": "noise", "p": {"min": -1, "max": 1, "period": 2}},
        {"id": "c", "type": "clock", "p": {"interval": 1}},
        {"id": "q", "type": "randpos", "p": {"cx": 5, "cy": 5, "w": 4, "h": 2, "interval": 0.5}},
        {"id": "w", "type": "wander", "p": {"cx": 0, "cy": 0, "radius": 3, "period": 1}}],
        "links": [{"from": ["r", "val"], "to": ["obj:x", "gain"]}, {"from": ["z", "val"], "to": ["obj:x", "rev"]},
                  {"from": ["c", "trig"], "to": ["obj:x", "trigger"]}, {"from": ["q", "pos"], "to": ["obj:x", "pos"]},
                  {"from": ["w", "pos"], "to": ["obj:y", "pos"]}]});
    let mut gr = Graph::new(5);
    gr.set(Some(doc), "");
    let mut fired = 0;
    for _ in 0..300 {
        for (to, input, v) in gr.tick(1.0 / 30.0, &|_| None) {
            match (to.as_str(), input.as_str(), v) {
                (_, "gain", V::N(x)) => assert!((2.0..=4.0).contains(&x)),
                (_, "rev", V::N(x)) => assert!((-1.0..=1.0).contains(&x)),
                (_, "trigger", V::B(b)) => fired += b as i32,
                ("obj:x", "pos", V::P(p)) => assert!((3.0..=7.0).contains(&p.x) && (4.0..=6.0).contains(&p.y)),
                ("obj:y", "pos", V::P(p)) => assert!(p.x.hypot(p.y) <= 3.0 + 1e-9),
                other => panic!("unerwartet {other:?}"),
            }
        }
    }
    assert_eq!(fired, 10); // 10 s, alle 1 s, erster Auslöser sofort
}
