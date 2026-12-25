//! Audio-Dateien durch die echte Engine: scsynth rechnet eine Partitur ohne Soundkarte in eine Datei, und die wird
//! Sample für Sample geprüft. Ohne scsynth oder gebaute Klangdefinitionen wird der Test übersprungen.
use serde_json::{json, Value};
use stagecore::desk::{Desk, Media};
use stagecore::osc::{self, Arg};
use stagecore::show::Val;
use stagecore::stage::{Config, Layout};
use std::path::{Path, PathBuf};
use std::process::Command;

const SR: usize = 48000;
/// Wert je Sample: die Stelle in der Datei lässt sich am Pegel ablesen
const STEP: f32 = 0.4 / (2 * SR) as f32;

fn wav(path: &Path, chans: &[Vec<f32>]) {
    let (n, ch) = (chans[0].len(), chans.len());
    let mut b = Vec::new();
    let bytes = (n * ch * 4) as u32;
    b.extend(b"RIFF");
    b.extend((36 + bytes).to_le_bytes());
    b.extend(b"WAVEfmt ");
    b.extend(16u32.to_le_bytes());
    b.extend(3u16.to_le_bytes());
    b.extend((ch as u16).to_le_bytes());
    b.extend((SR as u32).to_le_bytes());
    b.extend(((SR * ch * 4) as u32).to_le_bytes());
    b.extend(((ch * 4) as u16).to_le_bytes());
    b.extend(32u16.to_le_bytes());
    b.extend(b"data");
    b.extend(bytes.to_le_bytes());
    for i in 0..n {
        for c in chans {
            b.extend(c[i].to_le_bytes());
        }
    }
    std::fs::write(path, b).unwrap();
}

/// Kanäle einer Float-WAV
fn read_wav(path: &Path) -> Vec<Vec<f32>> {
    let b = std::fs::read(path).unwrap();
    let ch = u16::from_le_bytes([b[22], b[23]]) as usize;
    let at = b.windows(4).position(|w| w == b"data").unwrap() + 8;
    let v: Vec<f32> = b[at..].chunks_exact(4).map(|c| f32::from_le_bytes([c[0], c[1], c[2], c[3]])).collect();
    (0..ch).map(|c| v.iter().skip(c).step_by(ch).copied().collect()).collect()
}

fn root() -> PathBuf {
    PathBuf::from(env!("CARGO_MANIFEST_DIR")).join("..")
}

/// Show abspielen: `steps` = (Zeit, Adresse, Argumente). Zurück kommen alle Lautsprecherkanäle.
fn render(name: &str, cues: Value, media: &[(&str, Vec<Vec<f32>>)], steps: &[(f64, &str, Vec<Val>)], sec: f64) -> Option<Vec<Vec<f32>>> {
    let defs = root().join("engine/defs/out");
    if !defs.join("cue_file.scsyndef").is_file() || Command::new("scsynth").arg("-v").output().is_err() {
        eprintln!("übersprungen: scsynth oder Klangdefinitionen fehlen");
        return None;
    }
    let dir = std::env::temp_dir().join(format!("stagesync-klang-{}-{name}", std::process::id()));
    std::fs::create_dir_all(&dir).unwrap();
    let layout = Layout::parse(&std::fs::read_to_string(root().join("config/layout.json")).unwrap()).unwrap();
    let mut d = Desk::new(layout, Config { spk_bus: 0, mon_bus: 22, first_private: 40 }, 1);
    let files: Vec<Media> = media.iter().map(|(n, c)| {
        let p = dir.join(n);
        wav(&p, c);
        Media { name: n.to_string(), path: p.to_string_lossy().into(), stereo: c.len() > 1, seconds: c[0].len() as f64 / SR as f64,
                kind: stagecore::show::Kind { sound: true, ..Default::default() } }
    }).collect();
    d.set_media(&files, 0.0);
    d.open_show(&json!({"cues": cues}).to_string(), "t", 0.0).unwrap();
    d.stage.start(0.0);
    let mut ev: Vec<(f64, Vec<u8>)> = vec![(0.0, osc::msg("/d_loadDir", &[Arg::S(&defs.canonicalize().unwrap().to_string_lossy())]))];
    for l in d.take_loads() {
        ev.push((0.0, osc::msg("/b_allocReadChannel", &[Arg::I(l.buf), Arg::S(&l.file), Arg::I(0), Arg::I(0), Arg::I(l.channel)])));
    }
    let mut steps = steps.iter().peekable();
    for k in 0..(sec * 200.0) as usize {
        let now = k as f64 * 0.005;
        while let Some(s) = steps.next_if(|s| s.0 <= now + 1e-9) {
            d.command(s.1, &s.2, now);
        }
        ev.extend(d.advance(now).into_iter().map(|e| (e.t, e.msg)));
    }
    assert!(d.take_loads().is_empty(), "alles war vorgeladen");
    ev.push((sec, osc::msg("/c_set", &[Arg::I(0), Arg::F(0.0)])));
    ev.sort_by(|a, b| a.0.total_cmp(&b.0));
    let mut score = Vec::new();
    for (t, m) in ev {
        let b = osc::bundle(t, &[&m]);
        score.extend((b.len() as i32).to_be_bytes());
        score.extend(b);
    }
    std::fs::write(dir.join("score.osc"), score).unwrap();
    let out = Command::new("scsynth").current_dir(&dir)
        .args(["-N", "score.osc", "_", "out.wav", "48000", "WAV", "float", "-o", "24", "-i", "2", "-m", "262144", "-w", "256", "-R", "0"])
        .output().unwrap();
    assert!(dir.join("out.wav").is_file(), "{}", String::from_utf8_lossy(&out.stdout));
    let v = read_wav(&dir.join("out.wav"));
    std::fs::remove_dir_all(&dir).ok();
    Some(v)
}

/// zwei Sekunden, deren Pegel die Stelle verrät
fn ramp() -> Vec<f32> {
    (0..2 * SR).map(|i| i as f32 * STEP).collect()
}

/// Stellen in der Datei, an denen der Ton zu den Samples `at` war
fn place(v: &[f32], at: usize) -> i64 {
    (v[at] / STEP).round() as i64
}

#[test]
fn schleife_springt_samplegenau_und_endet_am_ende() {
    // 0–0,5 einmal, 0,5–1,0 dreimal, 1,0–1,5 einmal; Ende bei 1,5
    let cues = json!([{"id": "a", "type": "audio", "src": "file:r.wav", "fadeIn": 0.003, "end": 1.5, "slices": [[0.5, 3], [1.0, 1]],
                       "route": "direct", "levels": {"L": [0.0]}}]);
    let Some(v) = render("schleife", cues, &[("r.wav", vec![ramp()])], &[(0.1, "/show/go", vec![])], 3.5) else { return };
    let i = Layout::parse(&std::fs::read_to_string(root().join("config/layout.json")).unwrap()).unwrap()
        .speakers.iter().position(|s| s.name == "L").unwrap();
    let v = &v[i];
    // Beginn auf ein paar Samples genau (Blockgrenze); danach zählt jedes Sample
    let t0 = SR / 10;
    let off = place(v, t0 + SR / 4) - (SR / 4) as i64;
    assert!(off.abs() <= 64, "Beginn um {off} Samples daneben");
    let mut want = Vec::new();
    for (a, b) in [(0.0, 0.5), (0.5, 1.0), (0.5, 1.0), (0.5, 1.0), (1.0, 1.5)] {
        want.extend(((a * SR as f64) as i64)..((b * SR as f64) as i64));
    }
    let bad = (1000..want.len() - 300)
        .filter(|k| (place(v, (t0 as i64 + *k as i64 - off) as usize) - want[*k]).abs() > 1)
        .count();
    if bad > 0 {
        let show = |k: usize| (k, place(v, (t0 as i64 + k as i64 - off) as usize), want[k]);
        let first: Vec<_> = (1000..want.len() - 300).filter(|k| { let s = show(*k); (s.1 - s.2).abs() > 1 }).step_by(700).take(16).map(show).collect();
        panic!("falsch ab {first:?}");
    }
    assert_eq!(bad, 0, "jedes Sample an seiner Stelle, auch an den Sprüngen");
    let end = (t0 as i64 + want.len() as i64 - off) as usize;
    assert!(v[end + 300..].iter().all(|x| x.abs() < 1e-6), "danach still");
}

#[test]
fn kanaele_kurve_und_absenkung() {
    let flat = |a: f32| vec![a; 2 * SR];
    let cues = json!([
        {"id": "a", "type": "audio", "src": "file:s.wav", "loops": 0, "fadeIn": 0.003, "route": "direct",
         "levels": {"L": [0.0, -60.0], "R": [-60.0, -6.0206]}, "env": [[0.0, 0.0], [1.0, -20.0], [1.2, -20.0]]},
        {"id": "v", "type": "audio", "src": "file:k.wav", "duck": -12.0, "duckTime": 0.1, "route": "direct", "levels": {"SL1": [0.0]}},
        {"id": "f", "type": "fade", "target": "a", "gain": -6.0206, "time": 0.5, "stop": false, "curve": "lin"}]);
    let layout = Layout::parse(&std::fs::read_to_string(root().join("config/layout.json")).unwrap()).unwrap();
    let ch = |n: &str| layout.speakers.iter().position(|s| s.name == n);
    let media = [("s.wav", vec![flat(0.2), flat(0.4)]), ("k.wav", vec![vec![0.0; SR / 2]])];
    let fire = |t: f64, id: &str| (t, "/show/fire", vec![Val::S(id.into())]);
    let Some(v) = render("kurve", cues, &media, &[fire(0.0, "a"), fire(2.2, "v"), fire(4.0, "f")], 5.0) else { return };
    let (l, r) = (&v[ch("L").unwrap()], &v[ch("R").unwrap()]);
    let at = |t: f64| (t * SR as f64) as usize;
    let db = |x: f32| 20.0 * (x as f64 / 0.2).log10();
    let near = |a: f64, b: f64| assert!((a - b).abs() < 0.35, "{a} statt {b}");
    near(db(l[at(0.5)]), -10.0);
    near(db(r[at(0.5)]), -10.0); // 0,4 mit −6 dB
    near(db(l[at(1.5)]), -20.0);
    near(db(l[at(2.05)]), -1.0); // zweite Runde beginnt wieder bei 0 dB
    near(db(l[at(2.5)]), -10.0 - 12.0);
    near(db(l[at(3.5)]), -20.0);
    near(db(l[at(4.5)]), -10.0 - 6.0);
    assert!(l[at(0.1)..at(4.5)].windows(2).all(|w| (w[1] - w[0]).abs() < 0.01), "keine Sprünge im Pegel außer am Schleifenanfang");
}
