//! Audio-Dateien der Cue-Liste (`cue_file`): Puffer, Abspielen, Wege auf die Lautsprecher, Pegelblenden mit Kurve.
//!
//! Wann welcher Abschnitt kommt, rechnet die Cue-Liste (`player.rs`); hier werden daraus Befehle an scsynth. Gesprungen
//! wird samplegenau in der Klangdefinition, die jeden Sprung mit `/cueseg` zurückmeldet.

use super::*;

/// Abtastrate der Dateien im Arbeitsordner – der Wirt wandelt alles dorthin um
pub const FILE_RATE: f64 = 48000.0;
/// Schrittweite der Pegelblenden mit Kurve (s)
const FADE_DT: f64 = 0.02;
/// ab hier gilt ein Pegel als stumm
const QUIET: f64 = -60.0;

pub(super) struct FileEntry {
    pub path: String,
    stereo: bool,
    bufs: Option<(i32, i32)>,
}

/// laufende Blende eines Pegels
pub(super) struct Ramp {
    from: f64,
    to: f64,
    t0: f64,
    sec: f64,
    curve: String,
    pub next: f64,
}

impl Ramp {
    /// (Wert zur Zeit `t`, fertig)
    fn at(&self, t: f64) -> (f64, bool) {
        let k = if self.sec <= 0.0 { 1.0 } else { ((t - self.t0) / self.sec).clamp(0.0, 1.0) };
        if k >= 1.0 {
            return (self.to, true);
        }
        let k = match self.curve.as_str() {
            "s" => 0.5 - 0.5 * libm::cos(k * std::f64::consts::PI),
            "auf" => libm::sin(k * std::f64::consts::FRAC_PI_2), // schnell los, sanft an
            "ab" => 1.0 - libm::cos(k * std::f64::consts::FRAC_PI_2), // sanft los, schnell an
            _ => k,
        };
        // unterhalb der Hörschwelle lohnt keine Blendzeit
        let from = if self.from < QUIET { QUIET } else { self.from };
        let to = self.to.max(QUIET);
        (from + (to - from) * k, false)
    }
}

impl Stage {
    /// Dateien im Arbeitsordner: (Name, Pfad der umgewandelten Datei, zweikanalig). Geänderte werden neu geladen.
    pub fn set_media(&mut self, media: &[(String, String, bool)], t: f64) {
        for (name, path, stereo) in media {
            match self.files.get_mut(name) {
                Some(e) if e.path == *path => {}
                Some(e) => {
                    let old = e.bufs.take();
                    (e.path, e.stereo) = (path.clone(), *stereo);
                    self.drop_bufs(old, t);
                    if old.is_some() {
                        self.ensure_file(name);
                    }
                }
                None => {
                    self.files.insert(name.clone(), FileEntry { path: path.clone(), stereo: *stereo, bufs: None });
                }
            }
        }
        let gone: Vec<String> = self.files.keys().filter(|k| !media.iter().any(|m| m.0 == **k)).cloned().collect();
        for k in gone {
            let old = self.files.remove(&k).and_then(|e| e.bufs);
            self.drop_bufs(old, t);
        }
    }

    fn drop_bufs(&mut self, bufs: Option<(i32, i32)>, t: f64) {
        let Some((l, r)) = bufs else { return };
        // ein eben ausgeblendeter Klang liest noch
        for b in if l == r { vec![l] } else { vec![l, r] } {
            self.later(t + 10.0, Job::FreeBuf(b));
        }
    }

    pub(super) fn ensure_file(&mut self, name: &str) -> bool {
        let Some(e) = self.files.get(name) else { return false };
        if e.bufs.is_none() {
            let (path, stereo) = (e.path.clone(), e.stereo);
            let mut take = |channel: i32| {
                let buf = self.free_bufs.pop().unwrap_or_else(|| {
                    self.next_buf += 1;
                    self.next_buf - 1
                });
                self.loads.push(Load { buf, file: path.clone(), channel });
                buf
            };
            let l = take(0);
            let r = if stereo { take(1) } else { l };
            self.files.get_mut(name).unwrap().bufs = Some((l, r));
        }
        true
    }

    /// Speicher freigeben: nur Dateien behalten, die die Show braucht oder die gerade klingen
    pub fn keep_files(&mut self, used: &[String], t: f64) {
        let drop: Vec<String> = self
            .files
            .iter()
            .filter(|(k, e)| e.bufs.is_some() && !used.contains(k))
            .filter(|(k, _)| !self.objects.iter().any(|o| o.src_def.strip_prefix("file:") == Some(k)))
            .map(|(k, _)| k.clone())
            .collect();
        for k in drop {
            let old = self.files.get_mut(&k).unwrap().bufs.take();
            self.drop_bufs(old, t);
        }
    }

    /// Puffer, die seit dem letzten Aufruf für einen Einsatz gebraucht wurden
    pub fn take_needs(&mut self) -> Vec<i32> {
        std::mem::take(&mut self.needs)
    }

    /// Puffernummern einer Datei (für die Anzeige „lädt“)
    pub fn file_bufs(&self, name: &str) -> Option<(i32, i32)> {
        self.files.get(name)?.bufs
    }

    /// /cue/play <id> <JSON>: Datei ab einer Stelle spielen (siehe `Runner::emit_play`)
    pub(super) fn cue_play(&mut self, id: &str, json: &str, t: f64) {
        let j: Value = match serde_json::from_str(json) {
            Ok(j) => j,
            Err(e) => return self.warn(format!("Audio-Cue nicht lesbar: {e}")),
        };
        let n = |k: &str, d: f64| j[k].as_f64().unwrap_or(d);
        let src = j["src"].as_str().unwrap_or("").to_string();
        // klingt der Cue schon (Sprung), bleiben Pegel und Absenkung
        let (gain, duck) = self.idx(id).map(|i| (self.objects[i].gain_db, self.objects[i].duck)).unwrap_or((n("gain", 0.0), 0.0));
        let levels = j["levels"].is_object().then(|| j["levels"].clone());
        let Some(i) = self.add_obj_with(id, &src, P::new(n("x", 0.0), n("y", -4.0)), gain, 0.5, n("width", 0.0), None,
                                        n("fadeIn", 0.05).max(0.003), Kind::Atmos, duck, levels, t) else { return };
        let Some((l, r)) = src.strip_prefix("file:").and_then(|f| self.file_bufs(f)) else { return };
        let (bus, grp) = (self.objects[i].bus as f64, self.objects[i].src);
        let start = (n("at", 0.0) * FILE_RATE).round();
        let node = self.node();
        self.objects[i].file_node = node;
        self.s_new(t, "cue_file", node, 0, grp,
                   &[("out", bus), ("bufL", l as f64), ("bufR", r as f64), ("len0", (n("len", 1.0) * FILE_RATE).round().max(64.0)),
                     ("nstart", start), ("nlen", -1.0), ("rate", n("rate", 1.0)), ("env", n("env", 0.0)), ("env0", n("env", 0.0))]);
    }

    /// /cue/seg <id> <Anfang s> <Länge s, -1 = Schluss>: was nach dem laufenden Abschnitt kommt
    pub(super) fn cue_seg(&mut self, id: &str, at: f64, len: f64, t: f64) {
        let Some(node) = self.idx(id).map(|i| self.objects[i].file_node).filter(|n| *n >= 0) else { return };
        let len = if len < 0.0 { -1.0 } else { (len * FILE_RATE).round().max(64.0) };
        // beim Schluss bleibt die Stelle, wo sie ist – sie wird nicht mehr gebraucht
        let ctl = [("nlen", len), ("nstart", (at * FILE_RATE).round())];
        self.set(t, node, if len < 0.0 { &ctl[..1] } else { &ctl });
    }

    pub(super) fn cue_set(&mut self, id: &str, ctl: &[(&str, f64)], t: f64) {
        if let Some(node) = self.idx(id).map(|i| self.objects[i].file_node).filter(|n| *n >= 0) {
            self.set(t, node, ctl);
        }
    }

    /// Objekt, dessen Datei der Knoten `node` spielt
    pub fn file_obj(&self, node: i32) -> Option<String> {
        self.objects.iter().find(|o| o.file_node == node && node >= 0).map(|o| o.id.clone())
    }

    /// Pegel je Kanal und Lautsprecher (links, dann rechts). Ohne Angaben: Kanal 1 links, Kanal 2 rechts auf die Mains.
    pub fn direct_gains(&self, levels: &Value, stereo: bool) -> Vec<f64> {
        let n = self.layout.n();
        let mut g = vec![0.0; 2 * n];
        let map = levels.as_object().filter(|m| !m.is_empty());
        for (i, s) in self.layout.speakers.iter().enumerate() {
            match map {
                Some(m) => {
                    for ch in 0..if stereo { 2 } else { 1 } {
                        if let Some(db) = m.get(&s.name).and_then(|v| v.get(ch)).and_then(Value::as_f64).filter(|d| *d > QUIET) {
                            g[ch * n + i] = dbamp(db.min(12.0));
                        }
                    }
                }
                None if s.role == "main" => {
                    let mid = libm::sqrt(0.5);
                    let (l, r) = if s.pos.x < -0.1 { (1.0, 0.0) } else if s.pos.x > 0.1 { (0.0, 1.0) } else { (mid, mid) };
                    if stereo {
                        (g[i], g[n + i]) = (l, r);
                    } else {
                        g[i] = 1.0;
                    }
                }
                None => {}
            }
        }
        g
    }

    /// /obj/<id>/gain dB s [Kurve] · gainby · duck: Blende mit Kurve in kleinen Schritten, unabhängig voneinander
    pub(super) fn ramp(&mut self, i: usize, what: &str, val: f64, sec: f64, curve: &str, t: f64) {
        let o = &mut self.objects[i];
        let slot = if what == "duck" { &mut o.duck_ramp } else { &mut o.gain_ramp };
        let from = if what == "duck" { o.duck } else { o.gain_db };
        let to = if what == "gainby" { slot.as_ref().map(|r| r.to).unwrap_or(from) + val } else { val };
        *slot = Some(Ramp { from, to, t0: t, sec, curve: curve.to_string(), next: t });
        self.ramp_step(i, t);
    }

    pub(super) fn ramp_step(&mut self, i: usize, t: f64) {
        let o = &mut self.objects[i];
        for (slot, val) in [(&mut o.gain_ramp, &mut o.gain_db), (&mut o.duck_ramp, &mut o.duck)] {
            let Some(r) = slot else { continue };
            let (v, done) = r.at(t);
            *val = v;
            r.next = t + FADE_DT;
            if done {
                *slot = None;
            }
        }
        if !o.mute && !o.paused {
            let (node, g) = (o.spat, o.amp());
            self.set(t, node, &[("gfade", FADE_DT * 1.5), ("gain", g)]);
        }
    }
}
