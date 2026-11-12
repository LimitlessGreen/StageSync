//! Geometrie gegen das alte Pult: Werte aus engine/engine.scd (tools/geometry_golden.py) müssen übereinstimmen.
use serde_json::Value;
use stagecore::stage::{Layout, P};

fn close(a: &[f64], b: &Value, what: &str, p: &Value) {
    let b: Vec<f64> = b.as_array().unwrap().iter().map(|x| x.as_f64().unwrap()).collect();
    assert_eq!(a.len(), b.len(), "{what} bei {p}: Länge");
    for (i, (x, y)) in a.iter().zip(&b).enumerate() {
        // sclang rechnet teils mit 32-Bit-Zwischenwerten
        assert!((x - y).abs() <= 1e-6 * (1.0 + y.abs()), "{what}[{i}] bei {p}: neu {x}, alt {y}");
    }
}

#[test]
fn geometrie_wie_im_alten_pult() {
    let g: Value =
        serde_json::from_str(include_str!("geometry_golden.json")).unwrap();
    let l = Layout::parse(&g["layout"].to_string()).unwrap();
    close(&l.align_delays(), &g["align"], "Zeitausrichtung", &Value::Null);
    let widths: Vec<f64> = g["widths"].as_array().unwrap().iter().map(|w| w.as_f64().unwrap()).collect();
    for pt in g["points"].as_array().unwrap() {
        let p = P::new(pt["p"][0].as_f64().unwrap(), pt["p"][1].as_f64().unwrap());
        close(&l.dbap(p, &["main", "delay", "surr"]), &pt["dbap"], "DBAP", &pt["p"]);
        let pp = l.pan_pos(p);
        close(&[pp.x, pp.y], &pt["pan"], "Fernkreis", &pt["p"]);
        close(&l.src_delays(p), &pt["sdel"], "Laufzeiten", &pt["p"]);
        let (amp, lpf, delay) = l.dist_model(p);
        close(&[amp, lpf, delay], &pt["dist"], "Distanzmodell", &pt["p"]);
        let (mg, md) = l.mic_matrix(p);
        close(&mg, &pt["micg"], "Mikro-Pegel", &pt["p"]);
        close(&md, &pt["micd"], "Mikro-Laufzeiten", &pt["p"]);
        for (k, w) in widths.iter().enumerate() {
            let flat: Vec<f64> = l.width_pts(p, *w).iter().flat_map(|q| [q.x, q.y]).collect();
            close(&flat, &pt["width"][k], "Breite", &pt["p"]);
        }
    }
}
