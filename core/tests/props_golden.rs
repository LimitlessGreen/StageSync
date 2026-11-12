//! Lok und Big Ben gegen das alte Pult (engine/loco.scd, engine/bigben.scd).
//! Vergleichsbasis neu erzeugen: `python3 tools/props_golden.py`
use serde_json::Value;
use stagecore::props::{Act, BigBen, Loco, Mode};

fn close(a: f64, b: f64) -> bool {
    (a - b).abs() <= 1e-6 * (1.0 + b.abs())
}

fn golden() -> Value {
    serde_json::from_str(include_str!("props_golden.json")).unwrap()
}

#[test]
fn lok_wie_altes_pult() {
    let g = golden();
    let (mut x, mut y) = (-6.0, -8.0);
    let mut lc = Loco::new(y);
    let mut want = g["loco"].as_array().unwrap().iter();
    let mut n = 0;
    for s in g["loco_steps"].as_array().unwrap() {
        match s[0].as_str().unwrap() {
            "set" => {
                lc.set(s[1].as_str().unwrap(), s[2].as_f64().unwrap(), y);
            }
            "pos" => {
                x = s[1].as_f64().unwrap();
                y = s[2].as_f64().unwrap();
                lc.track_y = Some(y);
            }
            "tick" => {
                for _ in 0..s[1].as_u64().unwrap() {
                    if let Some(nx) = lc.step(1.0 / 30.0, x) {
                        x = nx;
                        y = lc.track_y.unwrap_or(y);
                    }
                    let w = want.next().unwrap();
                    let (ws, wx, wy) = (w[0].as_f64().unwrap(), w[1].as_f64().unwrap(), w[2].as_f64().unwrap());
                    assert!(close(lc.speed, ws) && close(x, wx) && close(y, wy),
                            "Takt {n}: {} {x} {y} statt {ws} {wx} {wy}", lc.speed);
                    n += 1;
                }
            }
            _ => unreachable!(),
        }
    }
    assert_eq!(n, 1240);
}

#[test]
fn big_ben_wie_altes_pult() {
    let g = golden();
    for (c, w) in g["bell_cases"].as_array().unwrap().iter().zip(g["bells"].as_array().unwrap()) {
        let mut b = BigBen::new(0, Mode::Synth);
        b.tempo = c[2].as_f64().unwrap();
        b.play(c[0].as_str().unwrap(), c[1].as_i64().unwrap(), 0, 100.0, None);
        let mut strikes = Vec::new();
        let mut end = None;
        while let Some(t) = b.next {
            match b.fire(t) {
                Act::Strike(bell, vel) => strikes.push((t - 100.0, bell, vel, b.muffle)),
                Act::Done => end = Some(t - 100.0),
                _ => {}
            }
        }
        let ws = w["strikes"].as_array().unwrap();
        assert_eq!(strikes.len(), ws.len(), "{c}: Anzahl der Schläge");
        for (s, w) in strikes.iter().zip(ws) {
            assert!(close(s.0, w[0].as_f64().unwrap()) && s.1 as u64 == w[1].as_u64().unwrap()
                    && close(s.2, w[2].as_f64().unwrap()) && close(s.3, w[3].as_f64().unwrap()),
                    "{c}: {s:?} statt {w}");
        }
        assert!(close(end.unwrap(), w["end"].as_f64().unwrap()), "{c}: Ende {end:?} statt {}", w["end"]);
        assert!(close(b.muffle, w["muffle"].as_f64().unwrap()), "{c}: Dämpfung danach");
        assert!(!b.running);
    }
}

/// Uhr: läutet zu jeder Viertelstunde der Showzeit, sofort wenn der Start auf einer liegt
#[test]
fn big_ben_uhr() {
    let mut b = BigBen::new(0, Mode::Synth);
    b.play("uhr", 20, 44, 0.0, None); // 20:44 → erstes Läuten nach 60 s (Dreiviertel), dann 21:00 mit 9 Schlägen
    let mut strikes = Vec::new();
    while let Some(t) = b.next {
        if t > 1100.0 {
            break;
        }
        if let Act::Strike(bell, _) = b.fire(t) {
            strikes.push((t, bell));
        }
    }
    assert!(close(strikes[0].0, 60.0));
    assert_eq!(strikes.iter().filter(|s| s.0 < 900.0).count(), 12, "Dreiviertel = 3 Folgen");
    let full: Vec<_> = strikes.iter().filter(|s| s.0 >= 960.0).collect();
    assert!(close(full[0].0, 960.0), "21:00 nach 16 min");
    assert_eq!(full.iter().filter(|s| s.1 == 4).count(), 9, "neun Stundenschläge");
    assert_eq!(b.clock_text(960.0), "21:00:00");
    // jetzt: Uhrzeit des Wirts 14:31 → halb, ohne Stundenschläge
    let mut j = BigBen::new(0, Mode::Synth);
    j.play("jetzt", 0, 0, 0.0, Some(14.0 * 3600.0 + 31.0 * 60.0));
    let mut n = 0;
    while let Some(t) = j.next {
        if let Act::Strike(..) = j.fire(t) {
            n += 1;
        }
    }
    assert_eq!(n, 8);
}
