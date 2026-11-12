//! Nativer Wirt der Probe: Pult aus dem Kern gegen scsynth.
//!   probe-native hash  <layout.json> <index.json> <szene.json> <sek>
//!   probe-native score <layout.json> <index.json> <samples-ordner> <defs-ordner> <szene.json> <sek> <aus.osc> [<t> <adresse> <args…> ;]...
//! Offline rendern:  scsynth -N aus.osc _ aus.wav 48000 WAV int16 -o 24 -i 12   (Lautsprecher 1..n, Vorschau auf 23/24)
use stagecore::desk::Desk;
use stagecore::osc::{self, Arg};
use stagecore::show::{parse_args, Out, Val};
use stagecore::stage::{Config, Layout};
use std::{env, fs, path::Path};

fn main() {
    let a: Vec<String> = env::args().collect();
    let read = |p: &str| fs::read_to_string(p).unwrap_or_else(|_| panic!("{p} fehlt"));
    match a[1].as_str() {
        "hash" => {
            println!("{}", stagecore::fingerprint(&read(&a[2]), &read(&a[3]), &read(&a[4]), a[5].parse().unwrap()).unwrap())
        }
        "score" => {
            let (samples, defs, secs) = (&a[4], &a[5], a[7].parse::<f64>().unwrap());
            let cfg = Config { spk_bus: 0, mon_bus: 22, first_private: 36 };
            let mut desk = Desk::new(Layout::parse(&read(&a[2])).unwrap(), cfg, 1872);
            desk.set_library(&read(&a[3])).unwrap();
            // Lok-Schläge und Glocken (Pfade relativ zum Klang-Ordner, wie in der Bibliothek)
            if let Ok(x) = fs::read_to_string(Path::new(samples).join("../extra.json")) {
                desk.stage.set_extra_samples(&x).unwrap();
            }
            // Regleränderungen: <t> <adresse> <args…> ;
            let mut changes: Vec<(f64, String, String)> = Vec::new();
            for part in a[9..].split(|x| x == ";") {
                if part.len() >= 2 {
                    changes.push((part[0].parse().unwrap(), part[1].clone(), part[2..].join(" ")));
                }
            }
            let mut file = Vec::new();
            let mut n = 0;
            let mut put = |t: f64, m: &[u8]| {
                let b = osc::bundle(t, &[m]);
                file.extend_from_slice(&(b.len() as i32).to_be_bytes());
                file.extend_from_slice(&b);
            };
            let info: serde_json::Value = serde_json::from_str(&read(&format!("{defs}/defs.json"))).unwrap();
            desk.stage.set_defs_info(&read(&format!("{defs}/defs.json"))).unwrap();
            // VST3: Plugin-Liste aus einem früheren /vst_search (SC80_PLUGINS=<datei>)
            if let Ok(p) = env::var("SC80_PLUGINS") {
                desk.stage.set_plugins(&read(&p));
                desk.stage.set_fx_paths(None, Some(&p));
            }
            // Mitschnitt: Ordner, in den scsynth schreibt (SC80_REC=<ordner>); Abläufe: SC80_SEQ=<ordner mit *.json>
            if let Ok(p) = env::var("SC80_REC") {
                desk.stage.set_rec_dir(Some(&p));
            }
            if let Ok(p) = env::var("SC80_SEQ") {
                for f in fs::read_dir(&p).unwrap().flatten().map(|f| f.path()).filter(|f| f.extension().is_some_and(|e| e == "json")) {
                    desk.set_seq(f.file_stem().unwrap().to_str().unwrap(), &read(f.to_str().unwrap())).unwrap();
                }
            }
            let all: Vec<&serde_json::Value> = info["defs"].as_array().unwrap().iter()
                .chain(info["native"].as_array().map(|a| a.iter()).into_iter().flatten()).collect();
            for d in all {
                let bytes = fs::read(Path::new(defs).join(format!("{}.scsyndef", d.as_str().unwrap()))).unwrap();
                put(0.0, &osc::msg("/d_recv", &[Arg::B(&bytes)]));
            }
            let lead = 0.1;
            desk.stage.start(0.0);
            desk.stage.apply_scene(&read(&a[6]), 1.0, 0.0).unwrap();
            let mut done = vec![false; changes.len()];
            let mut step = 0;
            loop {
                let t = step as f64 * 0.02;
                if t > secs {
                    break;
                }
                for (i, c) in changes.iter().enumerate() {
                    if !done[i] && c.0 <= t {
                        done[i] = true;
                        desk.command(&c.1, &parse_args(&c.2), t);
                    }
                }
                let ev = desk.advance(t);
                for l in desk.take_loads() {
                    let p = fs::canonicalize(Path::new(samples).join(&l.file)).expect("Klangdatei fehlt");
                    put(t, &osc::msg("/b_allocReadChannel",
                                     &[Arg::I(l.buf), Arg::S(p.to_str().unwrap()), Arg::I(0), Arg::I(0), Arg::I(l.channel)]));
                }
                for o in desk.take_ext() {
                    if let Out::Log { level, text } = o {
                        eprintln!("[{level}] {text}");
                    }
                }
                // offline antwortet scsynth nicht: jedes /open als gelungen melden (ob es klingt, zeigt das Rendern)
                let opened: Vec<i64> = ev.iter().filter_map(|e| open_node(&e.msg)).collect();
                for e in ev {
                    n += 1;
                    put(e.t + lead, &e.msg);
                }
                for node in opened {
                    desk.engine_reply("/vst_open", &[Val::I(node), Val::I(0), Val::F(1.0), Val::F(0.0), Val::F(0.0)], t);
                    for e in desk.advance(t) {
                        n += 1;
                        put(e.t + lead, &e.msg);
                    }
                }
                step += 1;
            }
            put(secs + lead, &osc::msg("/c_set", &[Arg::I(0), Arg::I(0)]));
            fs::write(&a[8], file).unwrap();
            println!("{n} Befehle → {}", a[8]);
            println!("{}", desk.stage.state_json().chars().take(200).collect::<String>());
        }
        _ => eprintln!("unbekannter Befehl"),
    }
}

/// Knoten eines `/u_cmd <knoten> <ugen> /open …`
fn open_node(m: &[u8]) -> Option<i64> {
    if !m.starts_with(b"/u_cmd\0") {
        return None;
    }
    let tags_end = 8 + m[8..].iter().position(|b| *b == 0)?;
    let data = (tags_end / 4 + 1) * 4;
    let node = i32::from_be_bytes(m[data..data + 4].try_into().ok()?);
    let c = &m[data + 8..];
    let end = c.iter().position(|b| *b == 0)?;
    (&c[..end] == b"/open").then_some(node as i64)
}
