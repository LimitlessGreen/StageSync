//! Abspielstelle einer Audio-Datei: Abschnitte mit Wiederholzahl, Schleifen, Tempo, Lautstärkekurve.
//!
//! Der Ton springt in der Klangdefinition `cue_file` samplegenau; hier läuft dieselbe Rechnung in Wirtszeit mit, damit
//! die Cue-Liste weiß, wann der Cue endet, und nach jedem Sprung der übernächste Abschnitt vorgemerkt werden kann.

/// Abschnitt der Datei: Anfang, Ende (s), Anzahl der Durchgänge (-1 = endlos)
pub type Seg = (f64, f64, i64);

/// kürzester Abschnitt (s, bei Tempo 1)
pub const MIN_SEG: f64 = 0.05;
/// darunter gilt ein Kurvenpunkt als still
pub const SILENT: f64 = -60.0;

#[derive(Clone, Copy, Debug, PartialEq)]
pub enum Step {
    /// nächster Abschnitt für die Klangdefinition (Anfang, Länge in s); None = am Ende aufhören
    Next(Option<(f64, f64)>),
    /// Lautstärkekurve: in `1` Sekunden auf `0` dB
    Env(f64, f64),
    /// ein Abschnitt ist durch, der nächste läuft
    Passed,
    End,
}

#[derive(Clone, Debug)]
pub struct Player {
    segs: Vec<Seg>,
    i: usize,
    /// weitere Durchgänge des Abschnitts bzw. der ganzen Folge (-1 = endlos)
    left: i64,
    outer: i64,
    pub rate: f64,
    /// Stelle `pos0` (s in der Datei) zur Zeit `t0`
    pos0: f64,
    t0: f64,
    /// Sprünge bisher
    pub n: i64,
    env: Vec<(f64, f64)>,
    /// Stelle, an der die Engine den laufenden Abschnitt begonnen hat
    from: f64,
    /// Abweichung der Engine-Uhr (s), geglättet, aus so vielen Meldungen
    drift: (f64, u32),
    send_at: Option<f64>,
    sent: Option<Option<(f64, f64)>>,
}

fn less(n: i64) -> i64 {
    if n < 0 { -1 } else { (n - 1).max(0) }
}

/// Abschnitte aus den Angaben eines Cues. `marks`: `[Anfang, Anzahl]` je Abschnitt (0 = überspringen, -1 = endlos).
pub fn segments(dur: f64, start: f64, end: f64, marks: &[(f64, i64)]) -> Vec<Seg> {
    let end = if end <= 0.0 || end > dur { dur } else { end };
    let start = start.clamp(0.0, (end - MIN_SEG).max(0.0));
    let mut cut: Vec<(f64, i64)> = vec![(start, 1)];
    let mut sorted = marks.to_vec();
    sorted.sort_by(|a, b| a.0.total_cmp(&b.0));
    for (at, n) in sorted {
        if at <= start + 1e-6 {
            cut[0].1 = n; // liegt am oder vor dem Anfang: gilt für den ersten Abschnitt
        } else if at < end - MIN_SEG && at - cut.last().unwrap().0 >= MIN_SEG {
            cut.push((at, n));
        }
    }
    let mut out = Vec::new();
    for (k, (a, n)) in cut.iter().enumerate() {
        let b = cut.get(k + 1).map(|c| c.0).unwrap_or(end);
        if *n != 0 && b > *a {
            out.push((*a, b, *n));
        }
    }
    out
}

impl Player {
    /// `loops`: Durchgänge der ganzen Folge, 0 = endlos. `off`: so viele Sekunden (Spielzeit) sind schon vorbei.
    /// None, wenn nichts zu spielen ist oder `off` hinter dem Ende liegt.
    pub fn new(segs: Vec<Seg>, loops: i64, rate: f64, env: Vec<(f64, f64)>, off: f64, t: f64) -> Option<Player> {
        let first = *segs.first()?;
        let outer = if loops <= 0 { -1 } else { loops - 1 };
        Self::resume(segs, rate, env, (0, less(first.2), outer, first.0), off, t)
    }

    /// Stand zum Weiterspielen nach einem Neustart: (Abschnitt, Durchgänge, Runden, Stelle)
    pub fn saved(&self, t: f64) -> (usize, i64, i64, f64) {
        (self.i, self.left, self.outer, self.pos(t))
    }

    /// Weiterspielen ab einem Stand aus `saved`, `off` Sekunden (Spielzeit) später
    pub fn resume(segs: Vec<Seg>, rate: f64, env: Vec<(f64, f64)>, at: (usize, i64, i64, f64), off: f64, t: f64) -> Option<Player> {
        let (i, left, outer, pos) = at;
        let start = segs.get(i)?.0;
        let rate = rate.clamp(0.03, 33.0);
        let mut env = env;
        env.sort_by(|a, b| a.0.total_cmp(&b.0));
        let mut p = Player { segs, i, left, outer, rate, pos0: start, t0: t, n: 0, env, from: start, drift: (0.0, 0), send_at: Some(t), sent: None };
        let mut rest = (pos - start).max(0.0) + off.max(0.0) * rate;
        // ganze Runden endloser Folgen überspringen, damit eine lange Laufzeit schnell gerechnet ist
        if p.outer < 0 && p.segs.iter().all(|s| s.2 > 0) {
            let round: f64 = p.segs.iter().map(|s| (s.1 - s.0) * s.2 as f64).sum();
            rest %= round.max(MIN_SEG);
        }
        loop {
            let s = p.segs[p.i];
            let len = s.1 - s.0;
            if p.left < 0 {
                rest %= len;
            }
            if rest < len {
                p.pos0 = s.0 + rest;
                break;
            }
            rest -= len;
            let (i, l, o) = p.peek()?;
            (p.i, p.left, p.outer) = (i, l, o);
        }
        p.from = p.pos0;
        p.plan(t, 0.0);
        Some(p)
    }

    fn peek(&self) -> Option<(usize, i64, i64)> {
        if self.left != 0 {
            Some((self.i, less(self.left), self.outer))
        } else if self.i + 1 < self.segs.len() {
            Some((self.i + 1, less(self.segs[self.i + 1].2), self.outer))
        } else if self.outer != 0 {
            Some((0, less(self.segs[0].2), less(self.outer)))
        } else {
            None
        }
    }

    pub fn pos(&self, t: f64) -> f64 {
        (self.pos0 + (t - self.t0) * self.rate).min(self.segs[self.i].1)
    }

    /// wann der laufende Abschnitt endet
    pub fn seg_end(&self) -> f64 {
        self.t0 + (self.segs[self.i].1 - self.pos0) / self.rate
    }

    /// Zeitpunkt, von dem aus die Stelle gerechnet wird (nach einem Sprung: der Sprung)
    pub fn seg_start(&self) -> f64 {
        self.t0
    }

    /// Stelle, an der der laufende Abschnitt endet
    pub fn seg_stop(&self) -> f64 {
        self.segs[self.i].1
    }

    /// Stelle, an der es danach weitergeht; None = zu Ende
    pub fn next_start(&self) -> Option<f64> {
        self.peek().map(|(i, _, _)| self.segs[i].0)
    }

    /// Restlänge des laufenden Abschnitts in Sekunden der Datei
    pub fn seg_rest(&self, t: f64) -> f64 {
        self.segs[self.i].1 - self.pos(t)
    }

    /// Restzeit bis zum Ende; None = endlos
    pub fn remaining(&self, t: f64) -> Option<f64> {
        let full = |s: &Seg| (s.2 > 0).then(|| (s.1 - s.0) * s.2 as f64);
        if self.left < 0 || self.outer < 0 {
            return None;
        }
        let s = self.segs[self.i];
        let mut sum = self.seg_rest(t) + (s.1 - s.0) * self.left as f64;
        for x in &self.segs[self.i + 1..] {
            sum += full(x)?;
        }
        if self.outer > 0 {
            let round = self.segs.iter().map(full).sum::<Option<f64>>()?;
            sum += round * self.outer as f64;
        }
        Some(sum / self.rate)
    }

    /// Zeitpunkt des Endes; None = endlos
    pub fn end(&self) -> Option<f64> {
        self.remaining(self.t0).map(|r| self.t0 + r)
    }

    /// Vormerken des nächsten Abschnitts: erst wenn der letzte Sprung in der Engine sicher vorbei ist
    /// (`past`: so lange lief der Abschnitt davor – je länger, desto weiter können die Uhren auseinander sein)
    fn plan(&mut self, t: f64, past: f64) {
        let rest = (self.segs[self.i].1 - self.pos0) / self.rate;
        self.send_at = Some(t + (0.025 + past * 1e-4).min(0.4 * rest));
    }

    fn env_next(&self, t: f64) -> Option<(f64, f64)> {
        let pos = self.pos(t) + 1e-6;
        self.env.iter().find(|e| e.0 > pos).copied()
    }

    fn env_at(&self, pos: f64) -> f64 {
        let Some(k) = self.env.iter().position(|e| e.0 > pos) else { return self.env.last().map(|e| e.1).unwrap_or(0.0) };
        if k == 0 {
            return self.env[0].1;
        }
        let (a, b) = (self.env[k - 1], self.env[k]);
        a.1 + (b.1 - a.1) * (pos - a.0) / (b.0 - a.0).max(1e-9)
    }

    /// Kurve ab der jetzigen Stelle: (Wert jetzt, Ziel, Zeit dorthin)
    pub fn env_now(&self, t: f64) -> (f64, f64, f64) {
        let pos = self.pos(t);
        let v = self.env_at(pos);
        match self.env_next(t) {
            Some((p, db)) => (v, db, (p - pos) / self.rate),
            None => (v, v, 0.0),
        }
    }

    fn env_due(&self) -> Option<f64> {
        let e = self.env.iter().find(|e| e.0 > self.pos0 + 1e-6)?;
        (e.0 < self.segs[self.i].1).then(|| self.t0 + (e.0 - self.pos0) / self.rate)
    }

    /// nächster Zeitpunkt, zu dem `step` etwas zu tun hat
    pub fn due(&self) -> f64 {
        let mut d = self.seg_end();
        for x in [self.send_at, self.env_due()].into_iter().flatten() {
            d = d.min(x);
        }
        d
    }

    pub fn step(&mut self, t: f64) -> Vec<Step> {
        let mut out = Vec::new();
        if self.send_at.is_some_and(|s| s <= t) {
            self.send_at = None;
            let next = self.peek().map(|(i, _, _)| (self.segs[i].0, self.segs[i].1 - self.segs[i].0));
            if self.sent != Some(next) {
                self.sent = Some(next);
                out.push(Step::Next(next));
            }
        }
        if self.seg_end() <= t {
            let Some((i, l, o)) = self.peek() else {
                out.push(Step::End);
                return out;
            };
            let at = self.seg_end();
            let past = at - self.t0;
            (self.i, self.left, self.outer) = (i, l, o);
            self.pos0 = self.segs[i].0;
            self.from = self.pos0;
            self.t0 = at;
            self.n += 1;
            self.plan(at, past);
            out.push(Step::Passed);
            if !self.env.is_empty() {
                let (v, to, sec) = self.env_now(at);
                out.push(Step::Env(v, 0.005));
                if sec > 0.0 {
                    out.push(Step::Env(to, sec));
                }
            }
        } else if self.env_due().is_some_and(|d| d <= t) {
            self.anchor(t);
            // genau auf den Punkt setzen, sonst fände die Suche ihn wegen Rundung noch einmal
            if let Some(e) = self.env.iter().find(|e| (e.0 - self.pos0).abs() < 1e-4) {
                self.pos0 = e.0;
            }
            if let Some((p, db)) = self.env_next(t) {
                out.push(Step::Env(db, (p - self.pos0) / self.rate));
            }
        }
        out
    }

    fn anchor(&mut self, t: f64) {
        self.pos0 = self.pos(t);
        self.t0 = t;
    }

    pub fn set_rate(&mut self, rate: f64, t: f64) {
        self.anchor(t);
        self.rate = rate.clamp(0.03, 33.0);
    }

    /// Pause: um so viel später geht es weiter
    pub fn shift(&mut self, dt: f64) {
        self.t0 += dt;
        self.send_at = self.send_at.map(|s| s + dt);
    }

    /// Schleife verlassen: am Ende des laufenden Durchgangs weiter. `whole`: nur die Schleife um die ganze Datei beenden.
    /// false, wenn gar keine Schleife läuft.
    pub fn devamp(&mut self, whole: bool, t: f64) -> bool {
        let was = (self.left, self.outer);
        if whole || self.segs.len() == 1 {
            self.outer = 0;
        }
        if !whole || self.segs.len() == 1 {
            self.left = 0;
        }
        if was == (self.left, self.outer) {
            return false;
        }
        self.send_at = Some(t);
        true
    }

    /// Alles nach dem laufenden Abschnitt streichen (Devamp mit „Ziel anhalten“)
    pub fn stop_after_seg(&mut self, t: f64) {
        self.segs.truncate(self.i + 1);
        (self.left, self.outer) = (0, 0);
        self.send_at = Some(t);
    }

    /// Meldung der Engine: zur Zeit `t` war sie `sec` Sekunden (der Datei) im Abschnitt nach Sprung `n`. Zieht die Uhr nach,
    /// sobald die Abweichung größer ist als die übliche Laufzeit der Meldungen. true = nachgezogen
    pub fn heard(&mut self, n: i64, sec: f64, t: f64) -> bool {
        let e = (self.from + sec - self.pos(t)) / self.rate;
        if n != self.n || self.seg_end() <= t || e.abs() > 1.0 {
            return false;
        }
        let k = self.drift.1 + 1;
        self.drift = (self.drift.0 + (e - self.drift.0) / k.min(8) as f64, k);
        if k < 5 || self.drift.0.abs() < 0.008 {
            return false;
        }
        let by = -self.drift.0;
        self.t0 += by;
        self.send_at = self.send_at.map(|s| s + by);
        self.drift = (0.0, 0);
        true
    }

    /// Rückmeldung der Engine: Sprung Nummer `n` war zur Zeit `t`
    pub fn synced(&mut self, n: i64, t: f64) {
        if n == self.n && (t - self.t0).abs() < 0.25 && (self.pos0 - self.segs[self.i].0).abs() < 1e-9 {
            self.t0 = t;
        } else if n == self.n + 1 && self.seg_end() - t < 0.25 {
            self.pos0 = self.segs[self.i].1;
            self.t0 = t;
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    /// alle Schritte bis `until`: (Zeit, Schritt)
    fn run(p: &mut Player, until: f64) -> Vec<(f64, Step)> {
        let mut out = Vec::new();
        while p.due() <= until {
            let t = p.due();
            for s in p.step(t) {
                out.push((t, s));
                if s == Step::End {
                    return out;
                }
            }
        }
        out
    }
    fn jumps(v: &[(f64, Step)]) -> Vec<f64> {
        v.iter().filter(|s| matches!(s.1, Step::Passed | Step::End)).map(|s| (s.0 * 1e6).round() / 1e6).collect()
    }

    #[test]
    fn abschnitte_aus_marken() {
        assert_eq!(segments(10.0, 0.0, 0.0, &[]), vec![(0.0, 10.0, 1)]);
        assert_eq!(segments(10.0, 2.0, 99.0, &[(4.0, -1), (6.0, 0), (8.0, 2)]), vec![(2.0, 4.0, 1), (4.0, 6.0, -1), (8.0, 10.0, 2)]);
        assert_eq!(segments(10.0, 0.0, 0.0, &[(0.0, 3), (5.0, 1), (5.01, 7)]), vec![(0.0, 5.0, 3), (5.0, 10.0, 1)]);
        assert!(segments(10.0, 0.0, 0.0, &[(0.0, 0)]).is_empty());
    }

    #[test]
    fn schleifen_tempo_und_restzeit() {
        let mut p = Player::new(segments(10.0, 0.0, 0.0, &[(4.0, 3), (6.0, 1)]), 2, 2.0, vec![], 0.0, 100.0).unwrap();
        // Runde: 4 + 3·2 + 4 = 14 s Datei, zweimal, doppeltes Tempo
        assert_eq!(p.remaining(100.0), Some(14.0));
        assert_eq!(jumps(&run(&mut p, 200.0)), [102.0, 103.0, 104.0, 105.0, 107.0, 109.0, 110.0, 111.0, 112.0, 114.0]);
    }

    #[test]
    fn devamp_beendet_die_schleife_am_ende_des_durchgangs() {
        let mut p = Player::new(segments(10.0, 0.0, 0.0, &[(4.0, -1), (6.0, 1)]), 1, 1.0, vec![], 0.0, 0.0).unwrap();
        assert_eq!(p.remaining(0.0), None);
        assert_eq!(jumps(&run(&mut p, 11.0)), [4.0, 6.0, 8.0, 10.0]);
        assert!(p.devamp(false, 11.0));
        assert!(!p.devamp(false, 11.1), "läuft keine Schleife mehr");
        assert_eq!(p.remaining(11.0), Some(5.0));
        let v = run(&mut p, 99.0);
        assert_eq!(v[0].1, Step::Next(Some((6.0, 4.0))), "sofort neu vorgemerkt");
        assert_eq!(jumps(&v), [12.0, 16.0]);
    }

    #[test]
    fn einstieg_mittendrin_auch_nach_langer_zeit() {
        let segs = segments(10.0, 0.0, 0.0, &[(4.0, 2), (6.0, 1)]);
        let p = Player::new(segs.clone(), 1, 1.0, vec![], 7.0, 0.0).unwrap();
        assert!((p.pos(0.0) - 5.0).abs() < 1e-9 && p.remaining(0.0) == Some(5.0), "zweiter Durchgang von 4–6");
        assert!(Player::new(segs.clone(), 1, 1.0, vec![], 12.0, 0.0).is_none(), "schon zu Ende");
        let p = Player::new(segs, 0, 1.0, vec![], 12.0 * 1e6 + 1.0, 0.0).unwrap();
        assert!((p.pos(0.0) - 1.0).abs() < 1e-3);
    }

    #[test]
    fn kurve_folgt_der_stelle_in_der_datei() {
        let mut p = Player::new(segments(10.0, 0.0, 0.0, &[]), 0, 2.0, vec![(8.0, -20.0), (2.0, 0.0), (4.0, -10.0)], 1.5, 0.0).unwrap();
        assert_eq!(p.env_now(0.0), (-5.0, -10.0, 0.5));
        let v: Vec<_> = run(&mut p, 5.0).into_iter().filter(|s| matches!(s.1, Step::Env(..))).collect();
        assert_eq!(v[0], (0.5, Step::Env(-20.0, 2.0)));
        // nach dem Sprung wieder von vorn: Wert vor dem ersten Punkt
        assert_eq!(v[1], (3.5, Step::Env(0.0, 0.005)));
        assert_eq!(v[2], (3.5, Step::Env(0.0, 1.0)));
        assert_eq!(v[3], (4.5, Step::Env(-10.0, 1.0)));
    }

    #[test]
    fn lange_datei_bleibt_bei_der_uhr_der_tonkarte() {
        // Tonkarte läuft 200 ppm zu schnell, Meldungen kommen 0–4 ms verspätet
        let mut p = Player::new(segments(7200.0, 0.0, 0.0, &[]), 1, 1.0, vec![], 0.0, 0.0).unwrap();
        let mut n = 0;
        for k in 1..7000 {
            let t = k as f64;
            n += p.heard(0, t * 1.0002, t + (k * 7 % 5) as f64 * 0.001) as i32;
            assert!((p.pos(t) - t * 1.0002).abs() < 0.014, "bei {t}: {}", p.pos(t) - t * 1.0002);
        }
        assert!((100..260).contains(&n), "{n} Korrekturen");
        assert!(!p.heard(3, 0.0, 7000.0), "fremder Abschnitt zählt nicht");
    }

    #[test]
    fn rueckmeldung_zieht_die_uhr_nach() {
        let mut p = Player::new(segments(10.0, 0.0, 0.0, &[]), 0, 1.0, vec![], 0.0, 0.0).unwrap();
        run(&mut p, 10.5);
        p.synced(1, 10.004);
        assert!((p.seg_end() - 20.004).abs() < 1e-9);
        p.synced(2, 20.001); // Engine war schneller als die Rechnung
        assert!((p.due() - 20.001).abs() < 1e-9);
        assert_eq!(jumps(&run(&mut p, 20.002)), [20.001]);
    }
}
