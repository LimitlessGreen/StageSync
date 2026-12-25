//! Der Kanalzug der Mikroports durch die echte Engine: scsynth muss dasselbe liefern wie die Rechnung im Kern
//! (`voice::Strip::run`), mit der der Soundcheck die Pegel einstellt. Ohne scsynth wird der Test übersprungen.
use serde_json::json;
use stagecore::osc::{self, Arg};
use stagecore::voice::Strip;
use std::path::PathBuf;
use std::process::Command;

const SR: usize = 48000;

fn wav(x: &[f32]) -> Vec<u8> {
    let bytes = (x.len() * 4) as u32;
    let mut b = b"RIFF".to_vec();
    b.extend((36 + bytes).to_le_bytes());
    b.extend(b"WAVEfmt ");
    b.extend(16u32.to_le_bytes());
    b.extend(3u16.to_le_bytes());
    b.extend(1u16.to_le_bytes());
    b.extend((SR as u32).to_le_bytes());
    b.extend(((SR * 4) as u32).to_le_bytes());
    b.extend(4u16.to_le_bytes());
    b.extend(32u16.to_le_bytes());
    b.extend(b"data");
    b.extend(bytes.to_le_bytes());
    b.extend(x.iter().flat_map(|v| v.to_le_bytes()));
    b
}

/// Signal als Mikrofoneingang durch `src_mic`
fn engine(name: &str, x: &[f32], s: Option<&Strip>) -> Option<Vec<f32>> {
    let defs = PathBuf::from(env!("CARGO_MANIFEST_DIR")).join("../engine/defs/out");
    if !defs.join("micMeter.scsyndef").is_file() || Command::new("scsynth").arg("-v").output().is_err() {
        eprintln!("übersprungen: scsynth oder Klangdefinitionen fehlen");
        return None;
    }
    let dir = std::env::temp_dir().join(format!("stagesync-mikro-{}-{name}", std::process::id()));
    std::fs::create_dir_all(&dir).unwrap();
    std::fs::write(dir.join("in.wav"), wav(x)).unwrap();
    let mut new = vec![Arg::S("src_mic"), Arg::I(1000), Arg::I(0), Arg::I(0), Arg::S("out"), Arg::F(0.0), Arg::S("ch"), Arg::F(0.0)];
    let mut ev = vec![(0.0, osc::msg("/d_loadDir", &[Arg::S(&defs.canonicalize().unwrap().to_string_lossy())]))];
    let ctl = s.map(|s| s.controls()).unwrap_or_default();
    for (k, v) in &ctl {
        new.extend([Arg::S(k), Arg::F(*v as f32)]);
    }
    ev.push((0.0, osc::msg("/s_new", &new)));
    if let Some(s) = s {
        let mut a = vec![Arg::I(1000), Arg::S("pk"), Arg::I(12)];
        a.extend(s.peaks().into_iter().map(|v| Arg::F(v as f32)));
        ev.push((0.0, osc::msg("/n_setn", &a)));
    }
    ev.push((x.len() as f64 / SR as f64, osc::msg("/c_set", &[Arg::I(0), Arg::F(0.0)])));
    let mut score = Vec::new();
    for (t, m) in ev {
        let b = osc::bundle(t, &[&m]);
        score.extend((b.len() as i32).to_be_bytes());
        score.extend(b);
    }
    std::fs::write(dir.join("score.osc"), score).unwrap();
    let out = Command::new("scsynth").current_dir(&dir)
        .args(["-N", "score.osc", "in.wav", "out.wav", "48000", "WAV", "float", "-o", "1", "-i", "1", "-w", "256", "-R", "0"])
        .output().unwrap();
    let b = std::fs::read(dir.join("out.wav")).unwrap_or_else(|_| panic!("{}", String::from_utf8_lossy(&out.stdout)));
    std::fs::remove_dir_all(&dir).ok();
    let at = b.windows(4).position(|w| w == b"data").unwrap() + 8;
    Some(b[at..].chunks_exact(4).map(|c| f32::from_le_bytes([c[0], c[1], c[2], c[3]])).collect())
}

/// Silben mit wechselndem Pegel, Obertöne und Zischen
fn speechy() -> Vec<f32> {
    let mut r = 1u32;
    (0..6 * SR).map(|i| {
        let t = i as f64 / SR as f64;
        r = r.wrapping_mul(1664525).wrapping_add(1013904223);
        let hiss = (r >> 8) as f64 / (1 << 23) as f64 - 1.0;
        let env = (t * 3.0 * std::f64::consts::PI).sin().max(0.0) * if t < 3.0 { 0.05 } else { 0.4 };
        let voice: f64 = (1..30).map(|k| (t * 140.0 * k as f64 * std::f64::consts::TAU).sin() / k as f64).sum();
        ((voice + if (t * 1.5).fract() < 0.15 { hiss * 2.0 } else { 0.0 }) * env * 0.3) as f32
    }).collect()
}

fn delay(a: &[f32], b: &[f32]) -> usize {
    let e = |d: usize| -> f64 { (SR..SR * 2).map(|i| (a[i + d] - b[i]).powi(2) as f64).sum() };
    (0..128).min_by(|x, y| e(*x).total_cmp(&e(*y))).unwrap()
}

#[test]
fn ohne_kanalzug_unveraendert() {
    let x = speechy();
    let Some(y) = engine("aus", &x, None) else { return };
    let d = delay(&y, &x);
    assert!((SR..5 * SR).all(|i| y[i + d] == x[i]), "Sample für Sample gleich");
}

#[test]
fn engine_rechnet_wie_der_kern() {
    let x = speechy();
    let s = Strip::from_json(&json!({"on": true, "trim": 6.0, "lc": 100, "ls": [220, -4], "hs": [7000, 3], "makeup": 5.0,
        "pk": [[300, -5, 1.4], [900, 3, 0.8], [3000, 4, 1.0], [5000, -2, 2.0]], "dsOn": true, "ds": [5500, -40, 6],
        "gateOn": true, "gate": [-38, 8], "compOn": true, "comp": [-26, 3]}));
    let want = s.run(&x);
    let Some(y) = engine("voll", &x, Some(&s)) else { return };
    let d = delay(&y, &want);
    let db = |v: &[f32]| 10.0 * (v.iter().map(|x| (*x as f64).powi(2)).sum::<f64>() / v.len() as f64).max(1e-12).log10();
    // Pegelverlauf in Schritten von 50 ms, wo etwas zu hören ist
    let (mut worst, mut n) = (0.0f64, 0);
    for k in (SR..5 * SR).step_by(SR / 20) {
        let (a, b) = (db(&y[k + d..k + d + SR / 20]), db(&want[k..k + SR / 20]));
        if b > -50.0 {
            worst = worst.max((a - b).abs());
            n += 1;
        }
    }
    assert!(n > 30 && worst < 0.6, "größte Abweichung {worst:.2} dB über {n} Stellen");
}
