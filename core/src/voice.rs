//! Soundcheck: Aufnahmen einer Stimme auswerten (`Take`) und daraus den Kanalzug für diese Person ableiten (`plan`).
//!
//! Alle Pegel in dBFS am Wandler, Lautheit in LUFS (K-Bewertung nach ITU-R BS.1770, einkanalig). Der Kanalzug `Strip` läuft in der
//! Engine (`src_mic` in engine/defs/build.scd); `Strip::run` rechnet dasselbe hier nach. So lässt sich der Ausgangspegel
//! an den Aufnahmen einstellen, ohne dass jemand noch einmal sprechen muss.

use serde_json::{json, Value};
use std::f64::consts::PI;

pub const SR: f64 = 48000.0;
const N: usize = 2048;
const HOP: usize = 1024;
/// Terzbänder 50 Hz … 16 kHz
pub const BANDS: usize = 26;
/// Langzeitspektrum von Sprache in Terzen ab 63 Hz bis 16 kHz (Byrne u. a. 1994, Männer und Frauen gemittelt, dB SPL bei
/// 70 dB gesamt). Nur die Form zählt, nicht die Höhe.
const LTASS: [f64; 25] = [38.6, 43.5, 54.4, 57.7, 56.8, 60.2, 60.3, 59.0, 62.1, 62.1, 60.5, 56.8, 53.7, 53.0, 52.0, 48.7, 48.1,
                          46.8, 45.6, 44.5, 44.3, 43.7, 43.4, 41.3, 40.7];

pub fn band_freq(i: usize) -> f64 {
    libm::pow(10.0, (17 + i) as f64 / 10.0)
}
fn db(p: f64) -> f64 {
    10.0 * libm::log10(p.max(1e-20))
}
fn amp(d: f64) -> f64 {
    libm::pow(10.0, d / 20.0)
}
fn pow(d: f64) -> f64 {
    libm::pow(10.0, d / 10.0)
}
fn r1(x: f64) -> f64 {
    (x * 10.0).round() / 10.0
}
/// Wert, unter dem der Anteil `q` der (sortierten) Werte liegt
fn quant(sorted: &[f64], q: f64) -> f64 {
    if sorted.is_empty() {
        return f64::NEG_INFINITY;
    }
    sorted[((sorted.len() - 1) as f64 * q).round() as usize]
}
fn sorted(mut v: Vec<f64>) -> Vec<f64> {
    v.sort_by(f64::total_cmp);
    v
}

// ---------------------------------------------------------------- Filter
/// Biquad nach dem „Audio EQ Cookbook“, wie BHiPass, BPeakEQ, BLowShelf und BHiShelf in SuperCollider
#[derive(Clone, Copy, Debug)]
struct Biquad {
    b: [f64; 3],
    a: [f64; 2],
}

impl Biquad {
    fn new(b: [f64; 3], a: [f64; 3]) -> Biquad {
        Biquad { b: b.map(|x| x / a[0]), a: [a[1] / a[0], a[2] / a[0]] }
    }
    fn high_pass(f: f64, rq: f64) -> Biquad {
        let w = 2.0 * PI * f / SR;
        let (c, al) = (libm::cos(w), libm::sin(w) / 2.0 * rq);
        Biquad::new([(1.0 + c) / 2.0, -1.0 - c, (1.0 + c) / 2.0], [1.0 + al, -2.0 * c, 1.0 - al])
    }
    fn peak(f: f64, g: f64, q: f64) -> Biquad {
        let w = 2.0 * PI * f / SR;
        let (c, al, a) = (libm::cos(w), libm::sin(w) / 2.0 / q, libm::pow(10.0, g / 40.0));
        Biquad::new([1.0 + al * a, -2.0 * c, 1.0 - al * a], [1.0 + al / a, -2.0 * c, 1.0 - al / a])
    }
    /// `hi`: Höhen-, sonst Tiefen-Kuhschwanz, Steilheit 1
    fn shelf(f: f64, g: f64, hi: bool) -> Biquad {
        let w = 2.0 * PI * f / SR;
        let a = libm::pow(10.0, g / 40.0);
        let s = if hi { -1.0 } else { 1.0 };
        let (c, k) = (libm::cos(w) * s, 2.0 * libm::sqrt(a) * libm::sin(w) / 2.0 * libm::sqrt(2.0));
        let (p, m) = (a + 1.0, a - 1.0);
        Biquad::new([a * (p - m * c + k), 2.0 * a * (m - p * c) * s, a * (p - m * c - k)],
                    [p + m * c + k, -2.0 * (m + p * c) * s, p + m * c - k])
    }
    /// Leistungsverstärkung bei `f`
    fn power(&self, f: f64) -> f64 {
        let w = 2.0 * PI * f / SR;
        let (c1, s1, c2, s2) = (libm::cos(w), libm::sin(w), libm::cos(2.0 * w), libm::sin(2.0 * w));
        let sq = |a: f64, b: f64, c: f64| {
            let (re, im) = (a + b * c1 + c * c2, b * s1 + c * s2);
            re * re + im * im
        };
        sq(self.b[0], self.b[1], self.b[2]) / sq(1.0, self.a[0], self.a[1])
    }
}

#[derive(Default, Clone, Copy)]
struct Mem([f64; 2]);

impl Mem {
    fn run(&mut self, q: &Biquad, x: f64) -> f64 {
        let y = q.b[0] * x + self.0[0];
        self.0[0] = q.b[1] * x - q.a[0] * y + self.0[1];
        self.0[1] = q.b[2] * x - q.a[1] * y;
        y
    }
}

/// K-Bewertung (Leistung) bei `f`; Koeffizienten der Norm für 48 kHz
fn k_weight(f: f64) -> f64 {
    let hi = Biquad { b: [1.53512485958697, -2.69169618940638, 1.19839281085285], a: [-1.69065929318241, 0.73248077421585] };
    let lo = Biquad { b: [1.0, -2.0, 1.0], a: [-1.99004745483398, 0.99007225036621] };
    hi.power(f) * lo.power(f)
}

// ---------------------------------------------------------------- Aufnahme auswerten
/// Radix-2-FFT am Ort
fn fft(re: &mut [f64], im: &mut [f64]) {
    let n = re.len();
    let mut j = 0;
    for i in 1..n {
        let mut bit = n >> 1;
        while j & bit != 0 {
            j ^= bit;
            bit >>= 1;
        }
        j |= bit;
        if i < j {
            re.swap(i, j);
            im.swap(i, j);
        }
    }
    let mut len = 2;
    while len <= n {
        let a = -2.0 * PI / len as f64;
        let tw: Vec<(f64, f64)> = (0..len / 2).map(|k| (libm::cos(a * k as f64), libm::sin(a * k as f64))).collect();
        for s in (0..n).step_by(len) {
            for (k, (c, d)) in tw.iter().enumerate() {
                let (p, q) = (s + k, s + k + len / 2);
                let (x, y) = (re[q] * c - im[q] * d, re[q] * d + im[q] * c);
                (re[q], im[q]) = (re[p] - x, im[p] - y);
                re[p] += x;
                im[p] += y;
            }
        }
        len <<= 1;
    }
}

struct Frame {
    /// Lautheit und unbewertete Leistung
    k: f64,
    total: f64,
    peak: f64,
    bands: [f64; BANDS],
    /// Leistung und Schwerpunkt zwischen 4,5 und 10 kHz
    sib: f64,
    sib_f: f64,
}

/// Was eine Aufnahme über Stimme, Mikrofon und Umgebung verrät
#[derive(Clone, Debug, PartialEq)]
pub struct Take {
    pub sec: f64,
    /// Sekunden, in denen wirklich gesprochen wurde
    pub active: f64,
    /// Spitze ohne einzelne Rempler
    pub peak: f64,
    /// Lautheit, solange gesprochen wird; leise und laute Stellen darin (10 % / 95 %)
    pub loud: f64,
    pub lo: f64,
    pub hi: f64,
    /// unbewerteter Pegel beim Sprechen
    pub rms: f64,
    /// Grundpegel: wie laut es ist, wenn niemand spricht
    pub floor: f64,
    pub bands: Vec<f64>,
    pub f0: f64,
    /// tiefe Lage der Stimme (unterstes Zehntel)
    pub f0_lo: f64,
    /// Schärfe der S-Laute gegenüber dem Pegel der Stimme (dB) und wo sie sitzt (Hz)
    pub sib: f64,
    pub sib_f: f64,
    /// übersteuert am Wandler bzw. schon davor (Sender, Vorverstärker)
    pub clip: usize,
    pub flat: usize,
    /// Aussetzer der Funkstrecke und Rumpeln in der Stille
    pub drops: usize,
    pub bursts: usize,
    /// Netzbrummen, Anteil an der Stille in dB (0 = nur Brumm)
    pub hum: f64,
}

impl Take {
    /// Sprache auswerten (48 kHz). `noise`: Aufnahme der Stille, damit Hintergrund nicht als Sprache zählt.
    pub fn analyse(x: &[f32], noise: Option<&Take>) -> Take {
        Take::of(x, Some(noise.map_or(-70.0, |n| (n.floor + 5.0).max(-70.0))))
    }
    /// Stille auswerten
    pub fn silence(x: &[f32]) -> Take {
        Take::of(x, None)
    }

    fn of(x: &[f32], least: Option<f64>) -> Take {
        let win: Vec<f64> = (0..N).map(|i| 0.5 - 0.5 * libm::cos(2.0 * PI * i as f64 / N as f64)).collect();
        let norm = 2.0 / (N as f64 * win.iter().map(|w| w * w).sum::<f64>());
        let hz = SR / N as f64;
        let kw: Vec<f64> = (0..N / 2).map(|i| k_weight(i as f64 * hz)).collect();
        let edge = |i: usize| libm::pow(10.0, (17.0 + i as f64 - 0.5) / 10.0) / hz;
        let mut frames = Vec::new();
        let (mut re, mut im) = (vec![0.0; N], vec![0.0; N]);
        for s in (0..x.len().saturating_sub(N - 1)).step_by(HOP) {
            let w = &x[s..s + N];
            for i in 0..N {
                re[i] = w[i] as f64 * win[i];
                im[i] = 0.0;
            }
            fft(&mut re, &mut im);
            let p: Vec<f64> = (0..N / 2).map(|i| (re[i] * re[i] + im[i] * im[i]) * norm).collect();
            let mut bands = [0.0; BANDS];
            for (b, v) in bands.iter_mut().enumerate() {
                // Linien an der Bandgrenze anteilig: unten sind die Terzen schmaler als eine Linie
                let (lo, hi) = (edge(b), edge(b + 1));
                for (i, x) in p.iter().enumerate().take(hi as usize + 2).skip((lo - 0.5).max(0.0) as usize) {
                    let part = ((i as f64 + 0.5).min(hi) - (i as f64 - 0.5).max(lo)).clamp(0.0, 1.0);
                    *v += x * part;
                }
            }
            let hf = (4500.0 / hz) as usize..(10000.0 / hz) as usize;
            let sib: f64 = p[hf.clone()].iter().sum();
            let sib_f = hf.map(|i| p[i] * i as f64 * hz).sum::<f64>() / sib.max(1e-20);
            frames.push(Frame {
                k: db(p.iter().zip(&kw).map(|(a, b)| a * b).sum::<f64>()) - 0.691,
                total: p[1..].iter().sum(),
                peak: w.iter().fold(0.0f32, |a, v| a.max(v.abs())) as f64,
                bands, sib, sib_f,
            });
        }
        let ks = sorted(frames.iter().map(|f| f.k).collect());
        let gate = least.map_or(f64::NEG_INFINITY, |l| l.max(quant(&ks, 0.95) - 20.0));
        // in der Stille zählt der Grund, nicht der Rest vom letzten Wort oder ein Husten
        let lid = if least.is_some() { f64::INFINITY } else { quant(&ks, 0.3) + 5.0 };
        let act: Vec<usize> = (0..frames.len()).filter(|i| frames[*i].k > gate && frames[*i].k <= lid).collect();
        let mean = |f: &dyn Fn(&Frame) -> f64| act.iter().map(|i| f(&frames[*i])).sum::<f64>() / act.len().max(1) as f64;
        // über 100 ms geglättet: so hört auch ein Kompressor hin
        let smooth = sorted(act.iter().map(|i| {
            let r = i.saturating_sub(2)..(i + 3).min(frames.len());
            let n = r.len() as f64;
            db(frames[r].iter().map(|f| pow(f.k)).sum::<f64>() / n)
        }).collect());
        let top = sorted(act.iter().map(|i| 2.0 * db(frames[*i].peak)).collect());
        let rms = db(mean(&|f| f.total));
        // S-Laute: die Fenster, in denen die Höhen überwiegen
        let mut ss: Vec<(f64, f64)> = act.iter().map(|i| (frames[*i].sib, frames[*i].sib_f)).collect();
        ss.sort_by(|a, b| a.0.total_cmp(&b.0));
        let ss = &ss[(ss.len() as f64 * 0.93) as usize..];
        let sib = ss.iter().map(|s| s.0).sum::<f64>() / ss.len().max(1) as f64;
        let sib_f = ss.iter().map(|s| s.0 * s.1).sum::<f64>() / ss.iter().map(|s| s.0).sum::<f64>().max(1e-20);
        let pitch = sorted(act.iter().filter_map(|i| pitch(&x[i * HOP..i * HOP + N])).collect());
        let (clip, flat) = clipped(x);
        let mid = quant(&ks, 0.5);
        Take {
            sec: x.len() as f64 / SR,
            active: act.len() as f64 * HOP as f64 / SR,
            peak: (quant(&top, 0.98) + 3.0).min(quant(&top, 1.0)).max(-120.0),
            loud: db(mean(&|f| pow(f.k))),
            lo: quant(&smooth, 0.1).max(-120.0),
            hi: quant(&smooth, 0.95).max(-120.0),
            rms,
            floor: quant(&ks, if least.is_some() { 0.05 } else { 0.3 }).max(-120.0),
            bands: (0..BANDS).map(|b| db(mean(&|f| f.bands[b])).max(-140.0)).collect(),
            f0: if pitch.len() > 8 { quant(&pitch, 0.5) } else { 0.0 },
            f0_lo: if pitch.len() > 8 { quant(&pitch, 0.1) } else { 0.0 },
            sib: db(sib) - rms,
            sib_f: sib_f.clamp(3000.0, 10000.0),
            clip, flat,
            drops: drops(x),
            bursts: frames.windows(2).filter(|w| w[0].k <= mid + 15.0 && w[1].k > (mid + 15.0).max(-60.0)).count(),
            hum: hum(x),
        }
    }

    /// dieselbe Aufnahme mit `g` dB mehr Verstärkung am Vorverstärker
    pub fn shift(&self, g: f64) -> Take {
        let mut t = self.clone();
        for v in [&mut t.peak, &mut t.loud, &mut t.lo, &mut t.hi, &mut t.rms, &mut t.floor] {
            *v += g;
        }
        t.bands.iter_mut().for_each(|b| *b += g);
        t
    }
}

/// Grundton eines Fensters über die Autokorrelation (65 … 400 Hz); None, wenn stimmlos
fn pitch(x: &[f32]) -> Option<f64> {
    let y: Vec<f64> = x.chunks_exact(4).map(|c| c.iter().map(|v| *v as f64).sum::<f64>()).collect();
    let m = y.iter().sum::<f64>() / y.len() as f64;
    let y: Vec<f64> = y.iter().map(|v| v - m).collect();
    let n = y.len() - 185;
    let e0: f64 = y[..n].iter().map(|v| v * v).sum();
    let corr = |lag: usize| {
        let (mut c, mut e) = (0.0, 0.0);
        for i in 0..n {
            c += y[i] * y[i + lag];
            e += y[i + lag] * y[i + lag];
        }
        c / libm::sqrt(e0 * e + 1e-20)
    };
    let c: Vec<f64> = (30..185).map(corr).collect();
    let best = c.iter().fold(0.0f64, |a, b| a.max(*b));
    if best < 0.6 {
        return None;
    }
    // der kürzeste Gipfel, der fast so hoch ist: sonst rutscht es eine Oktave nach unten
    let k = (1..c.len() - 1).find(|&k| c[k] > 0.9 * best && c[k] >= c[k - 1] && c[k] >= c[k + 1])?;
    Some(SR / 4.0 / (30 + k) as f64)
}

/// (Übersteuerungen am Wandler, abgeschnittene Spitzen unterhalb der Vollaussteuerung)
fn clipped(x: &[f32]) -> (usize, usize) {
    let max = x.iter().fold(0.0f32, |a, v| a.max(v.abs()));
    let runs = |lim: f32, len: usize| {
        let (mut n, mut run, mut sign) = (0, 0, false);
        for v in x {
            if v.abs() >= lim && (run == 0 || sign == (*v > 0.0)) {
                run += 1;
                sign = *v > 0.0;
                n += (run == len) as usize;
            } else {
                run = 0;
            }
        }
        n
    };
    let clip = runs(0.985, 3);
    (clip, if clip == 0 && max > 0.03 { runs(max * 0.998, 6) } else { 0 })
}

/// Stellen mit völliger digitaler Stille (ab 5 ms) zwischen Ton: Funkstrecke setzt aus
fn drops(x: &[f32]) -> usize {
    let (Some(a), Some(b)) = (x.iter().position(|v| *v != 0.0), x.iter().rposition(|v| *v != 0.0)) else { return 0 };
    let (mut n, mut run) = (0, 0);
    for v in &x[a..b] {
        run = if *v == 0.0 { run + 1 } else { 0 };
        n += (run == 240) as usize;
    }
    n
}

/// Anteil von 50 Hz und Vielfachen an der ganzen Leistung (dB)
fn hum(x: &[f32]) -> f64 {
    if x.len() < 48000 {
        return -99.0;
    }
    let n = (x.len() / 48000 * 48000).min(480000);
    let x = &x[..n];
    let line = |f: f64| {
        let k = 2.0 * libm::cos(2.0 * PI * f / SR);
        let (mut a, mut b) = (0.0, 0.0);
        for v in x {
            (a, b) = (*v as f64 + k * a - b, a);
        }
        (a * a + b * b - k * a * b) * 2.0 / (n as f64 * n as f64)
    };
    let tones: f64 = [50.0, 100.0, 150.0, 200.0, 250.0, 300.0].iter().map(|f| (line(*f) - line(f + 7.0)).max(0.0)).sum();
    let all = x.iter().map(|v| (*v as f64) * (*v as f64)).sum::<f64>() / n as f64;
    db(tones / all.max(1e-20)).max(-99.0)
}

// ---------------------------------------------------------------- Kanalzug
/// Kanalzug eines Mikroports. Frequenzen in Hz, alles andere in dB. Vorgabe = greift nicht ein.
#[derive(Clone, Debug, PartialEq)]
pub struct Strip {
    pub on: bool,
    pub trim: f64,
    /// Tiefensperre, 24 dB je Oktave
    pub lc: f64,
    /// Klang: Kuhschwanz unten (f, Pegel), vier Glocken (f, Pegel, Güte), Kuhschwanz oben
    pub eq_on: bool,
    pub ls: (f64, f64),
    pub pk: [(f64, f64, f64); 4],
    pub hs: (f64, f64),
    /// De-Esser: ab `f` höchstens `max` dB leiser, sobald die Höhen über `thr` liegen
    pub ds_on: bool,
    pub ds: (f64, f64, f64),
    /// Expander 1:2: unter `thr` bis zu `range` dB leiser
    pub gate_on: bool,
    pub gate: (f64, f64),
    /// Kompressor: Schwelle, Verhältnis
    pub comp_on: bool,
    pub comp: (f64, f64),
    pub makeup: f64,
}

impl Default for Strip {
    fn default() -> Strip {
        Strip { on: false, trim: 0.0, lc: 20.0, eq_on: true, ls: (200.0, 0.0), pk: [(300.0, 0.0, 1.0), (1000.0, 0.0, 1.0),
                (3000.0, 0.0, 1.0), (5000.0, 0.0, 1.0)], hs: (8000.0, 0.0), ds_on: false, ds: (6500.0, 0.0, 0.0),
                gate_on: false, gate: (-90.0, 0.0), comp_on: false, comp: (0.0, 1.0), makeup: 0.0 }
    }
}

/// Zeitkonstanten (s) der Pegelmessung: rauf, runter – wie LagUD in der Klangdefinition
const T_GATE: (f64, f64) = (0.01, 0.4);
const T_DS: (f64, f64) = (0.003, 0.05);
const T_COMP: (f64, f64) = (0.02, 0.25);

struct Level(f64, f64, f64);
impl Level {
    fn new(t: (f64, f64)) -> Level {
        let c = |s: f64| libm::exp(libm::log(0.001) / (s * SR));
        Level(0.0, c(t.0), c(t.1))
    }
    fn run(&mut self, x: f64) -> f64 {
        let p = x * x;
        let k = if p > self.0 { self.1 } else { self.2 };
        self.0 = p + k * (self.0 - p);
        10.0 * libm::log10(self.0.max(1e-12))
    }
}

impl Strip {
    pub fn from_json(v: &Value) -> Strip {
        let d = Strip::default();
        let n = |v: &Value, def: f64, lo: f64, hi: f64| v.as_f64().filter(|x| x.is_finite()).unwrap_or(def).clamp(lo, hi);
        let on = |k: &str| v[k] == true;
        Strip {
            on: on("on"), trim: n(&v["trim"], 0.0, -40.0, 30.0), lc: n(&v["lc"], d.lc, 20.0, 400.0), eq_on: v["eqOn"] != false,
            ls: (n(&v["ls"][0], d.ls.0, 40.0, 1000.0), n(&v["ls"][1], 0.0, -12.0, 12.0)),
            pk: std::array::from_fn(|i| {
                let p = &v["pk"][i];
                (n(&p[0], d.pk[i].0, 40.0, 16000.0), n(&p[1], 0.0, -12.0, 12.0), n(&p[2], 1.0, 0.3, 10.0))
            }),
            hs: (n(&v["hs"][0], d.hs.0, 1000.0, 16000.0), n(&v["hs"][1], 0.0, -12.0, 12.0)),
            ds_on: on("dsOn"), ds: (n(&v["ds"][0], d.ds.0, 2000.0, 12000.0), n(&v["ds"][1], 0.0, -80.0, 0.0), n(&v["ds"][2], 0.0, 0.0, 12.0)),
            gate_on: on("gateOn"), gate: (n(&v["gate"][0], d.gate.0, -90.0, 0.0), n(&v["gate"][1], 0.0, 0.0, 40.0)),
            comp_on: on("compOn"), comp: (n(&v["comp"][0], 0.0, -60.0, 0.0), n(&v["comp"][1], 1.0, 1.0, 20.0)),
            makeup: n(&v["makeup"], 0.0, -30.0, 24.0),
        }
    }

    pub fn json(&self) -> Value {
        json!({"on": self.on, "trim": r1(self.trim), "lc": self.lc.round(), "eqOn": self.eq_on, "ls": [self.ls.0.round(), r1(self.ls.1)],
               "pk": self.pk.map(|p| json!([p.0.round(), r1(p.1), (p.2 * 100.0).round() / 100.0])),
               "hs": [self.hs.0.round(), r1(self.hs.1)], "dsOn": self.ds_on, "ds": [self.ds.0.round(), r1(self.ds.1), r1(self.ds.2)],
               "gateOn": self.gate_on, "gate": [r1(self.gate.0), r1(self.gate.1)], "compOn": self.comp_on,
               "comp": [r1(self.comp.0), r1(self.comp.1)], "makeup": r1(self.makeup)})
    }

    /// Werte für `src_mic`; Abgeschaltetes steht auf „greift nicht ein“
    pub fn controls(&self) -> Vec<(&'static str, f64)> {
        let eq = |g: f64| if self.eq_on { g } else { 0.0 };
        vec![("on", self.on as i32 as f64), ("trim", self.trim), ("lc", self.lc), ("lsF", self.ls.0), ("lsG", eq(self.ls.1)),
             ("hsF", self.hs.0), ("hsG", eq(self.hs.1)), ("dsF", self.ds.0), ("dsT", self.ds.1),
             ("dsR", if self.ds_on { self.ds.2 } else { 0.0 }), ("gT", self.gate.0), ("gR", if self.gate_on { self.gate.1 } else { 0.0 }),
             ("cT", self.comp.0), ("cR", if self.comp_on { self.comp.1 } else { 1.0 }), ("mk", self.makeup)]
    }
    /// die vier Glocken hintereinander (f, Pegel, Güte)
    pub fn peaks(&self) -> Vec<f64> {
        self.pk.iter().flat_map(|p| [p.0, if self.eq_on { p.1 } else { 0.0 }, p.2]).collect()
    }

    fn filters(&self) -> Vec<Biquad> {
        // zwei Hochpässe zusammen: Butterworth vierter Ordnung
        let mut v = vec![Biquad::high_pass(self.lc, 1.848), Biquad::high_pass(self.lc, 0.765)];
        if self.eq_on {
            v.push(Biquad::shelf(self.ls.0, self.ls.1, false));
            v.extend(self.pk.iter().map(|p| Biquad::peak(p.0, p.1, p.2)));
            v.push(Biquad::shelf(self.hs.0, self.hs.1, true));
        }
        v
    }

    /// Klangeinstellung in dB bei `f`, mit Tiefensperre
    pub fn response(&self, f: f64) -> f64 {
        self.filters().iter().map(|q| db(q.power(f))).sum()
    }

    /// Signal durch den Kanalzug schicken wie `src_mic`
    pub fn run(&self, x: &[f32]) -> Vec<f32> {
        if !self.on {
            return x.to_vec();
        }
        let q = self.filters();
        let mut m = vec![Mem::default(); q.len()];
        let (mut lg, mut ld, mut lc) = (Level::new(T_GATE), Level::new(T_DS), Level::new(T_COMP));
        let side = Biquad::high_pass(self.ds.0 * 0.8, 1.41421356);
        let (mut ms, mut md) = (Mem::default(), Mem::default());
        let mut dq = Biquad::shelf(self.ds.0, 0.0, true);
        let (trim, mk) = (amp(self.trim), amp(self.makeup));
        x.iter().enumerate().map(|(i, v)| {
            let mut y = *v as f64 * trim;
            for k in 0..2 {
                y = m[k].run(&q[k], y);
            }
            if self.gate_on {
                y *= amp((lg.run(y) - self.gate.0).clamp(-self.gate.1, 0.0));
            }
            for k in 2..q.len() {
                y = m[k].run(&q[k], y);
            }
            if self.ds_on {
                let over = (ld.run(ms.run(&side, y)) - self.ds.1).clamp(0.0, self.ds.2);
                if i % 64 == 0 {
                    dq = Biquad::shelf(self.ds.0, -over, true); // die Engine stellt je Block neu
                }
                y = md.run(&dq, y);
            }
            if self.comp_on {
                y *= amp((lc.run(y) - self.comp.0).max(0.0) * (1.0 / self.comp.1 - 1.0));
            }
            (y * mk) as f32
        }).collect()
    }
}

// ---------------------------------------------------------------- Einstellung finden
/// Zielwerte, für alle Darsteller gleich
#[derive(Clone, Copy, Debug)]
pub struct Target {
    /// Spitze der lautesten Stelle am Wandler (dBFS)
    pub peak: f64,
    /// Lautheit normaler Sprache hinter dem Kanalzug (LUFS)
    pub level: f64,
}

impl Default for Target {
    fn default() -> Target {
        Target { peak: -9.0, level: -26.0 }
    }
}

/// Aufnahmen eines Soundchecks, alle auf dieselbe Verstärkung umgerechnet
#[derive(Clone, Debug)]
pub struct Takes {
    pub noise: Take,
    pub normal: Take,
    pub loud: Take,
    pub soft: Take,
    pub sing: Option<Take>,
}

impl Takes {
    /// Spitze, mit der auf der Bühne zu rechnen ist: beim Soundcheck sprechen viele zurückhaltender als in der Vorstellung
    pub fn stage_peak(&self) -> f64 {
        let l = self.loud.peak.max(self.soft.peak).max(self.sing.as_ref().map_or(f64::NEG_INFINITY, |s| s.peak));
        l.max(self.normal.peak + 8.0)
    }
    /// so viel fehlt am Vorverstärker (dB)
    pub fn gain(&self, t: &Target) -> f64 {
        (t.peak - self.stage_peak()).clamp(-40.0, 40.0)
    }
}

fn near(v: f64, step: f64) -> f64 {
    (v / step).round() * step
}

/// Kanalzug für diese Person. `trim` ist, was nach dem Vorverstärker digital fehlt; die Aufnahmen enthalten ihn noch nicht.
/// `audio`: (normale, laute) Aufnahme, Verstärkung von damals bis jetzt – daran wird der Ausgangspegel eingestellt.
pub fn plan(t: &Takes, trim: f64, target: &Target, audio: Option<(&[f32], f64, &[f32], f64)>) -> Strip {
    let up = |x: &Take| x.shift(trim);
    let (noise, normal, loud, soft) = (up(&t.noise), up(&t.normal), up(&t.loud), up(&t.soft));
    let mut s = Strip { on: true, trim, ..Default::default() };

    // Tiefensperre knapp unter der tiefsten Stimmlage; bei Wind oder Trittschall näher heran
    let f = if normal.f0_lo > 0.0 { normal.f0_lo } else { 110.0 };
    let low = |x: &Take| db((0..4).map(|b| pow(x.bands[b])).sum());
    let rumble = low(&noise) > normal.rms - 25.0;
    s.lc = near(f * if rumble { 0.88 } else { 0.72 }, 5.0).clamp(60.0, 180.0);

    eq(&mut s, &normal, &noise);

    // De-Esser: Schwelle dort, wo S-Laute bei ausgewogener Sprache liegen
    let hi = s.response(normal.sib_f);
    let over = normal.sib + hi - SIB_OK;
    if over > 0.0 {
        s.ds_on = true;
        s.ds = (near(normal.sib_f * 0.85, 100.0).clamp(3500.0, 9000.0), normal.rms + SIB_OK - 2.0, (over + 2.0).clamp(3.0, 8.0));
    }

    // Kompressor: laute Stellen sollen höchstens 6 dB über normaler Sprache liegen
    let range = (loud.hi - normal.loud).max(3.0);
    let thr = normal.loud + 3.0;
    let ratio = ((range - 3.0) / 3.0).clamp(1.5, 4.0);
    s.comp_on = true;
    s.comp = (near(thr, 0.5).clamp(-50.0, -6.0), near(ratio, 0.5));

    // Expander nur, wenn Stille und leise Sprache weit genug auseinander liegen: lieber etwas Rauschen als verschluckte Worte
    let gap = soft.lo - noise.floor;
    if gap > 18.0 && noise.floor > -75.0 {
        s.gate_on = true;
        s.gate = (near((noise.floor + 8.0).min(soft.lo - 10.0), 0.5), 10.0);
    }

    // Ausgang: normale Sprache auf den gemeinsamen Zielwert, laute Stellen unter Vollaussteuerung
    let (out, top) = match audio {
        Some((n, gn, l, gl)) => {
            let through = |x: &[f32], g: f64| {
                let x: Vec<f32> = x.iter().map(|v| v * amp(g) as f32).collect();
                Take::analyse(&s.run(&x), None)
            };
            (through(n, gn).loud, through(l, gl).peak)
        }
        None => (normal.loud, loud.peak - (loud.hi - s.comp.0).max(0.0) * (1.0 - 1.0 / s.comp.1)),
    };
    s.makeup = near((target.level - out).min(-3.0 - top).clamp(-15.0, 24.0), 0.5);
    s
}

/// S-Laute (4,5–10 kHz) dürfen so weit unter dem Pegel der Stimme liegen
const SIB_OK: f64 = -9.0;

/// Klang: was die Stimme an diesem Mikrofon vom mittleren Sprachspektrum unterscheidet, zu gut der Hälfte ausgleichen.
/// Der Rest bleibt – er ist die Person.
fn eq(s: &mut Strip, normal: &Take, noise: &Take) {
    let first = 5; // 160 Hz
    let last = 22; // 8 kHz
    // zu scharfe S-Laute zügelt der De-Esser; der Klang soll deswegen nicht insgesamt dumpfer werden
    let sharp = (normal.sib - SIB_OK).max(0.0);
    let raw: Vec<f64> = (0..BANDS).map(|b| match b {
        0 => 0.0,
        20.. => LTASS[b - 1] - normal.bands[b] + sharp,
        _ => LTASS[b - 1] - normal.bands[b],
    }).collect();
    let mid = raw[7..=19].iter().sum::<f64>() / 13.0; // 250 Hz … 4 kHz
    let mut want: Vec<f64> = (0..BANDS).map(|b| {
        let near = &raw[b.saturating_sub(1)..(b + 2).min(BANDS)];
        let w = 0.6 * (near.iter().sum::<f64>() / near.len() as f64 - mid);
        // wo die Stimme kaum über dem Rauschen liegt, sagt das Spektrum nichts über sie: nicht anheben
        if normal.bands[b] - noise.bands[b] < 8.0 { w.min(0.0) } else { w }
    }).collect();
    let mean = |w: &[f64], r: std::ops::RangeInclusive<usize>| {
        let n = r.clone().count() as f64;
        w[r].iter().sum::<f64>() / n
    };
    let take = |want: &mut Vec<f64>, q: Biquad| {
        for (b, w) in want.iter_mut().enumerate() {
            *w -= db(q.power(band_freq(b)));
        }
    };
    // unten nur absenken: Wärme anzuheben kostet Verständlichkeit und Reserve vor der Rückkopplung
    s.ls = (220.0, r1(mean(&want, first..=7).clamp(-8.0, 0.0)));
    take(&mut want, Biquad::shelf(s.ls.0, s.ls.1, false));
    s.hs = (7000.0, r1(mean(&want, 22..=24).clamp(-5.0, 4.0)));
    take(&mut want, Biquad::shelf(s.hs.0, s.hs.1, true));
    let mut n = 0;
    while n < 4 {
        // neben einer Glocke keine zweite: sie würden sich nur aufschaukeln
        let free = (first..=last).filter(|b| s.pk[..n].iter().all(|p| libm::fabs(libm::log2(p.0 / band_freq(*b))) > 0.5));
        let Some(b) = free.max_by(|a, b| want[*a].abs().total_cmp(&want[*b].abs())) else { break };
        let g = want[b].clamp(-6.0, 4.0);
        if g.abs() < 1.2 {
            break;
        }
        // Breite: so weit die Abweichung wenigstens halb so groß ist
        let same = |k: usize| want[k] * g > 0.0 && want[k].abs() > want[b].abs() / 2.0;
        let lo = (0..=b).rev().take_while(|k| same(*k)).last().unwrap_or(b);
        let hi = (b..BANDS).take_while(|k| same(*k)).last().unwrap_or(b);
        let oct = (hi - lo + 1) as f64 / 3.0;
        s.pk[n] = (band_freq(b), r1(g), (1.41 / oct).clamp(0.7, 3.0));
        take(&mut want, Biquad::peak(s.pk[n].0, s.pk[n].1, s.pk[n].2));
        n += 1;
    }
    s.pk.sort_by(|a, b| a.0.total_cmp(&b.0));
    // alles zusammen höchstens 6 dB anheben: mehr kostet vor allem Reserve vor der Rückkopplung
    let flat = Strip { lc: 20.0, ..s.clone() };
    let top = (first..BANDS).map(|b| flat.response(band_freq(b))).fold(0.0, f64::max);
    if top > 6.0 {
        let k = 6.0 / top;
        s.hs.1 = r1(s.hs.1 * if s.hs.1 > 0.0 { k } else { 1.0 });
        s.pk.iter_mut().filter(|p| p.1 > 0.0).for_each(|p| p.1 = r1(p.1 * k));
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn sine(f: f64, a: f64, sec: f64) -> Vec<f32> {
        (0..(sec * SR) as usize).map(|i| (a * libm::sin(2.0 * PI * f * i as f64 / SR)) as f32).collect()
    }
    /// Rauschen ohne Zufallsquelle von außen
    fn noise(a: f64, sec: f64) -> Vec<f32> {
        let mut s = 1872u32;
        (0..(sec * SR) as usize).map(|_| {
            s ^= s << 13;
            s ^= s >> 17;
            s ^= s << 5;
            ((s as f64 / u32::MAX as f64 * 2.0 - 1.0) * a) as f32
        }).collect()
    }
    /// „Sprache“: Obertöne auf `f0`, Höhenabfall, im Silbentakt an- und abschwellend, dazwischen S-Laute
    fn voice(f0: f64, a: f64, sib: f64, sec: f64) -> Vec<f32> {
        let hiss = noise(1.0, sec);
        let mut m = Mem::default();
        let (hp, mut m2, lp) = (Biquad::high_pass(5500.0, 1.4), Mem::default(), Biquad::shelf(8000.0, -18.0, true));
        (0..(sec * SR) as usize).map(|i| {
            let t = i as f64 / SR;
            let env = libm::fabs(libm::sin(PI * 2.0 * t));
            let tone: f64 = (1..40).map(|k| libm::sin(2.0 * PI * f0 * k as f64 * t + (k * k) as f64) / libm::pow(k as f64, 1.4)).sum();
            let s = if (t * 10.0) as u64 % 10 == 3 { m2.run(&lp, m.run(&hp, hiss[i] as f64)) * sib } else { 0.0 };
            ((tone * 0.25 * env + s) * a) as f32
        }).collect()
    }

    #[test]
    fn pegel_nach_norm() {
        // Sinus 997 Hz, 0 dBFS Spitze = −3,01 LUFS einkanalig
        let t = Take::analyse(&sine(997.0, 1.0, 2.0), None);
        assert!((t.loud + 3.01).abs() < 0.1, "{}", t.loud);
        assert!((t.rms + 3.01).abs() < 0.1 && t.peak.abs() < 0.1, "{t:?}");
        let t = Take::analyse(&sine(1000.0, 0.1, 2.0), None);
        assert!((t.bands[13] + 23.0).abs() < 0.3, "{:?}", t.bands);
        assert!(t.bands[10] < -60.0);
        assert!((t.shift(6.0).loud - t.loud - 6.0).abs() < 1e-9);
    }

    #[test]
    fn stille_trotz_husten() {
        let mut x = noise(0.001, 4.0);
        let calm = Take::silence(&x);
        noise(0.2, 0.9).iter().enumerate().for_each(|(i, v)| x[i] += v);
        let t = Take::silence(&x);
        assert!((t.loud - calm.loud).abs() < 1.0 && (t.floor - calm.floor).abs() < 1.0, "{} {}", t.loud, calm.loud);
    }

    #[test]
    fn grundton_und_brumm() {
        for f in [90.0, 150.0, 240.0] {
            let t = Take::analyse(&voice(f, 0.3, 0.0, 4.0), None);
            assert!((t.f0 / f - 1.0).abs() < 0.04, "{f}: {}", t.f0);
        }
        let mut x = noise(0.001, 3.0);
        assert!(Take::silence(&x).hum < -15.0);
        x.iter_mut().zip(sine(50.0, 0.01, 3.0)).for_each(|(a, b)| *a += b);
        assert!(Take::silence(&x).hum > -1.0);
    }

    #[test]
    fn stoerungen() {
        let good = voice(120.0, 0.3, 0.3, 4.0);
        let t = Take::analyse(&good, None);
        assert_eq!((t.clip, t.flat, t.drops, t.bursts > 0), (0, 0, 0, false), "{t:?}");
        let cut = |lim: f32, g: f32| Take::analyse(&good.iter().map(|v| (v * g).clamp(-lim, lim)).collect::<Vec<_>>(), None);
        assert!(cut(1.0, 20.0).clip > 10);
        let before = cut(0.2, 3.0); // Sender übersteuert, Wandler nicht
        assert!(before.clip == 0 && before.flat > 10, "{before:?}");
        let mut x = good.clone();
        x[50_000..50_600].fill(0.0);
        x[90_000..91_000].fill(0.0);
        assert_eq!(Take::analyse(&x, None).drops, 2);
        let mut x = noise(0.0005, 4.0);
        for s in [40_000, 120_000] {
            x[s..s + 2000].iter_mut().for_each(|v| *v *= 200.0);
        }
        assert_eq!(Take::silence(&x).bursts, 2);
        assert_eq!(Take::analyse(&[0.0; 48000], None).active, 0.0);
        assert_eq!(Take::analyse(&[], None).active, 0.0);
    }

    #[test]
    fn neutraler_kanalzug_laesst_alles_wie_es_ist() {
        let x = voice(120.0, 0.2, 0.3, 0.5);
        assert_eq!(Strip::default().run(&x), x);
        let s = Strip { on: true, ..Default::default() };
        for f in [100.0, 1000.0, 8000.0] {
            assert!(s.response(f).abs() < 0.05, "{f}");
        }
        let s = Strip { lc: 100.0, ls: (200.0, -4.0), hs: (8000.0, 3.0), ..s };
        assert!((s.response(100.0) + 3.0 + 3.4).abs() < 1.0, "{}", s.response(100.0));
        assert!((s.response(15000.0) - 3.0).abs() < 0.3 && s.response(25.0) < -40.0);
        assert_eq!(Strip::from_json(&s.json()), s);
        assert_eq!(Strip::from_json(&json!({"pk": "x", "trim": 1e9})).trim, 30.0);
    }

    fn takes(f0: f64, a: f64, sib: f64) -> (Takes, Vec<f32>, Vec<f32>) {
        let (n, l) = (voice(f0, a, sib, 6.0), voice(f0, a * 4.0, sib, 4.0));
        let q = noise(0.0004, 4.0);
        let mix = |v: &[f32]| v.iter().zip(q.iter().cycle()).map(|(a, b)| a + b).collect::<Vec<f32>>();
        let noise = Take::silence(&q);
        let (n, l) = (mix(&n), mix(&l));
        let t = Takes { normal: Take::analyse(&n, Some(&noise)), loud: Take::analyse(&l, Some(&noise)),
                        soft: Take::analyse(&mix(&voice(f0, a * 0.3, sib, 4.0)), Some(&noise)), noise, sing: None };
        (t, n, l)
    }

    #[test]
    fn jede_stimme_landet_auf_demselben_pegel() {
        let target = Target::default();
        for (f0, a) in [(100.0, 0.02), (210.0, 0.05), (130.0, 0.2)] {
            let (t, n, l) = takes(f0, a, 0.2);
            let g = t.gain(&target);
            assert!((t.stage_peak() + g - target.peak).abs() < 0.01);
            let s = plan(&t, g, &target, Some((&n, 0.0, &l, 0.0)));
            let (on, ol) = (Take::analyse(&s.run(&n), None), Take::analyse(&s.run(&l), None));
            assert!((on.loud - target.level).abs() < 1.0, "f0 {f0}: normal {}", on.loud);
            assert!(ol.peak < -2.0 && ol.loud > on.loud + 2.0, "laut bleibt lauter: {} / {}", ol.loud, on.loud);
            assert!(ol.loud - on.loud < 9.0, "aber nicht 12 dB: {}", ol.loud - on.loud);
            assert!(s.lc < f0 && s.lc >= f0 * 0.5, "Tiefensperre {} bei {f0}", s.lc);
        }
    }

    #[test]
    fn klang_gleicht_das_mikrofon_aus() {
        let (mut t, ..) = takes(130.0, 0.1, 0.2);
        // Stimme genau im Mittel: nichts zu tun
        t.normal.bands = (0..BANDS).map(|b| if b == 0 { -60.0 } else { LTASS[b - 1] - 90.0 }).collect();
        t.noise.bands = vec![-100.0; BANDS];
        let mut s = Strip { on: true, ..Default::default() };
        eq(&mut s, &t.normal, &t.noise);
        assert!((160..8000).step_by(100).all(|f| s.response(f as f64).abs() < 0.8), "{s:?}");
        // Ansteckmikrofon: Brust dröhnt bei 630 Hz, Höhen fehlen
        for (b, d) in [(10, 5.0), (11, 9.0), (12, 6.0), (20, -6.0), (21, -8.0), (22, -9.0), (23, -9.0), (24, -9.0)] {
            t.normal.bands[b] += d;
        }
        let mut s = Strip { on: true, ..Default::default() };
        eq(&mut s, &t.normal, &t.noise);
        assert!(s.response(630.0) < -2.0 && s.response(8000.0) > 2.0, "{s:?}");
        assert!(s.pk.iter().all(|p| p.1 <= 4.0 && p.1 >= -6.0));
        // dieselben Höhen, aber im Rauschen: nicht anheben
        t.noise.bands = t.normal.bands.iter().enumerate().map(|(b, v)| if b > 18 { v - 3.0 } else { -100.0 }).collect();
        let mut s = Strip { on: true, ..Default::default() };
        eq(&mut s, &t.normal, &t.noise);
        assert!(s.response(8000.0) < 1.0, "{s:?}");
    }

    #[test]
    fn scharfe_s_laute_werden_leiser() {
        let target = Target::default();
        let (t, n, l) = takes(120.0, 0.1, 0.05);
        assert!(!plan(&t, t.gain(&target), &target, Some((&n, 0.0, &l, 0.0))).ds_on, "{}", t.normal.sib);
        let (t, n, l) = takes(120.0, 0.1, 1.5);
        let s = plan(&t, t.gain(&target), &target, Some((&n, 0.0, &l, 0.0)));
        assert!(s.ds_on, "{} {s:?}", t.normal.sib);
        let off = Strip { ds_on: false, ..s.clone() };
        let (a, b) = (Take::analyse(&s.run(&n), None).sib, Take::analyse(&off.run(&n), None).sib);
        assert!(a < b - 1.5, "{a} statt {b}");
    }
}
