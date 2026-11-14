//! Knotenkatalog des Graphen: welche Knoten es gibt, ihre Ein- und Ausgänge mit Vorgabe und Bereich, und die festen
//! Ziele (Klang, Mikroport, Hall, Lautsprecher diffus, Master). Eine Quelle für alle Bedienplätze – der Server liefert
//! sie unter `/catalog` aus, Browser-Pult und App bauen Knoten und Inspektor daraus.
//!
//! `ins`: Eingang mit Anschluss; unverbunden gilt der eingetragene Wert (`def` fehlt = nur verbindbar).
//!        Typ `num` Zahl · `pos` Position · `trig` Auslöser · `snd` Ton (mehrere Verbindungen werden addiert).
//! `params`: Einstellung ohne Anschluss (`num`, `bool`, `sel`, `obj`).
//! `voices`: der Knoten bearbeitet jede Stimme einzeln (Positionen bleiben); alle anderen Ton-Knoten mischen.
//!           `"opt"` = umschaltbar über die Einstellung `voices` des Knotens (Plugin-Knoten).
//! `plugin`: Plugin-Knoten – Plugin in `p.plugin`, freigegebene Regler in `p.show` als Eingänge `fx.p.<nr>`.
//! Bei den Zielen steht der Wert im Objekt selbst; `group` fasst Regler zu einklappbaren Gruppen zusammen.

use serde_json::Value;

pub const CATALOG: &str = include_str!("catalog.json");

pub fn catalog() -> Value {
    serde_json::from_str(CATALOG).expect("catalog.json")
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::graph::{Graph, AG_KEYS};
    use serde_json::json;

    #[test]
    fn ton_knoten_passen_zum_kern() {
        let c = catalog();
        for (ty, keys) in AG_KEYS {
            let ins = c["nodes"][ty]["ins"].as_array().unwrap_or_else(|| panic!("{ty} fehlt im Katalog"));
            let nums: Vec<(&str, f64)> =
                ins.iter().filter(|i| i["t"] == "num").map(|i| (i["k"].as_str().unwrap(), i["def"].as_f64().unwrap())).collect();
            assert_eq!(nums, keys.to_vec(), "{ty}");
            assert_eq!(ins[0]["k"], "snd", "{ty}");
        }
    }

    /// Jeder Steuer-Knoten des Katalogs wird vom Kern gerechnet und liefert alle angegebenen Ausgänge.
    #[test]
    fn steuer_knoten_liefern_ihre_ausgaenge() {
        let c = catalog();
        for (ty, d) in c["nodes"].as_object().unwrap() {
            if d["cat"] == "Ton" {
                continue;
            }
            let mut p = serde_json::Map::new();
            for f in d["ins"].as_array().unwrap().iter().chain(d["params"].as_array().unwrap()) {
                if !f["def"].is_null() {
                    p.insert(f["k"].as_str().unwrap().into(), f["def"].clone());
                }
            }
            if ty == "path" {
                p.insert("pts".into(), json!([[0, 0], [4, 0]]));
            }
            if ty == "follow" {
                p.insert("target".into(), json!("b"));
            }
            if ty == "curve" {
                p.insert("keys".into(), json!([[0, 0.5, "smooth"]]));
            }
            let links: Vec<Value> = d["outs"]
                .as_array()
                .unwrap()
                .iter()
                .filter(|o| o["t"] != "trig")
                .map(|o| json!({"from": ["n1", o["k"]], "to": ["obj:a", o["k"]]}))
                .collect();
            let want = links.len();
            let mut g = Graph::new(1);
            g.set(Some(json!({"len": 60, "nodes": [{"id": "n1", "type": ty, "p": p}], "links": links})), "t");
            g.playing = true;
            let pos = |_: &str| Some(crate::stage::P::new(1.0, 2.0));
            g.tick(1.0 / 30.0, &pos);
            let got = g.tick(1.0 / 30.0, &pos);
            assert_eq!(got.len(), want, "{ty}: {got:?}");
        }
    }

    /// `"voices": true` im Katalog = der Kern rechnet den Knoten je Stimme
    #[test]
    fn stimmen_knoten_wie_im_kern() {
        let c = catalog();
        let mut marked: Vec<&str> =
            c["nodes"].as_object().unwrap().iter().filter(|(_, d)| d["voices"] == true).map(|(k, _)| k.as_str()).collect();
        marked.sort();
        assert_eq!(marked, crate::stage::PER_VOICE.to_vec());
    }

    #[test]
    fn felder_sind_vollstaendig() {
        let c = catalog();
        let cats: Vec<&str> = c["cats"].as_array().unwrap().iter().map(|x| x.as_str().unwrap()).collect();
        for (ty, d) in c["nodes"].as_object().unwrap() {
            assert!(cats.contains(&d["cat"].as_str().unwrap()), "{ty}");
            for f in d["ins"].as_array().unwrap() {
                assert!(matches!(f["t"].as_str(), Some("num" | "pos" | "trig" | "snd")), "{ty} {f}");
            }
            for f in d["params"].as_array().unwrap() {
                assert!(matches!(f["kind"].as_str(), Some("num" | "bool" | "sel" | "obj")), "{ty} {f}");
            }
        }
        for k in ["obj", "mic", "stage", "room", "out", "master"] {
            assert!(c["targets"][k]["ins"].is_array(), "{k}");
        }
    }
}
