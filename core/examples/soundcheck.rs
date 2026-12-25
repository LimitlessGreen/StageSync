//! Soundcheck an fertigen Aufnahmen durchrechnen (Mono-WAV, 48 kHz, 32 Bit Float) – zum Abstimmen von `voice.rs`:
//!   cargo run --release -p stagecore --example soundcheck -- stille.wav normal.wav laut.wav leise.wav [ausgabe.wav]
use stagecore::voice::{band_freq, plan, Take, Takes, Target};

fn main() {
    let a: Vec<String> = std::env::args().skip(1).collect();
    let read = |p: &str| {
        let b = std::fs::read(p).expect(p);
        let at = b.windows(4).position(|w| w == b"data").expect("WAV") + 8;
        b[at..].chunks_exact(4).map(|c| f32::from_le_bytes([c[0], c[1], c[2], c[3]])).collect::<Vec<f32>>()
    };
    let (n, v, l, s) = (read(&a[0]), read(&a[1]), read(&a[2]), read(&a[3]));
    let noise = Take::silence(&n);
    let t = Takes { normal: Take::analyse(&v, Some(&noise)), loud: Take::analyse(&l, Some(&noise)),
                    soft: Take::analyse(&s, Some(&noise)), noise, sing: None };
    let target = Target::default();
    let g = t.gain(&target);
    let p = plan(&t, g, &target, Some((&v, 0.0, &l, 0.0)));
    for (name, t) in [("Stille", &t.noise), ("normal", &t.normal), ("laut", &t.loud), ("leise", &t.soft)] {
        println!("{name}: {t:.1?}");
    }
    println!("\nVerstärkung {g:+.1} dB\n{}\n", p.json());
    for b in (5..24).step_by(2) {
        println!("{:6.0} Hz  {:+5.1} dB", band_freq(b), p.response(band_freq(b)));
    }
    for (name, x) in [("normal", &v), ("laut", &l), ("leise", &s)] {
        let o = Take::analyse(&p.run(x), None);
        println!("{name} danach: {:.1} LUFS, Spitze {:.1} dBFS, S-Laute {:.1} dB", o.loud, o.peak, o.sib);
    }
    if let Some(f) = a.get(4) {
        let mut b = std::fs::read(&a[1]).unwrap();
        let at = b.windows(4).position(|w| w == b"data").unwrap() + 8;
        for (c, y) in b[at..].chunks_exact_mut(4).zip(p.run(&v)) {
            c.copy_from_slice(&y.to_le_bytes());
        }
        std::fs::write(f, b).unwrap();
    }
}
