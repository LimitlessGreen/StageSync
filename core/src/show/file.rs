//! Audio-Dateien in der Cue-Liste: Abschnitte, Schleifen, Tempo, Springen, Wiederaufnahme nach einem Neustart.

use super::cue::*;
use super::*;

/// Name der vorgerechneten Fassung einer Datei: Tempo geändert, Tonhöhe gleich
pub fn variant(name: &str, rate: f64) -> String {
    format!("{name}@{}", (rate * 1000.0).round() as i64)
}

/// Stand einer laufenden Audio-Datei für die Sicherung
pub type Saved = (String, usize, i64, i64, f64);

impl Runner {
    /// Dateien der Show: Name → Länge in s
    pub fn set_media(&mut self, media: HashMap<String, f64>) {
        self.media = media;
        self.state_dirty = true;
    }

    /// Dateien, die für „Tonhöhe halten“ noch vorgerechnet werden müssen: (Name, Tempo)
    pub fn wanted(&self) -> Vec<(String, f64)> {
        let mut v: Vec<(String, f64)> = self
            .all()
            .filter(|c| b(c, "keep") && x(c, "rate") != 1.0)
            .filter_map(|c| Some((s(c, "src").strip_prefix("file:")?.to_string(), x(c, "rate").clamp(0.25, 4.0))))
            .filter(|(n, r)| self.media.contains_key(n) && !self.media.contains_key(&variant(n, *r)))
            .collect();
        v.dedup();
        v
    }

    /// vorhandene vorgerechnete Fassungen einer Datei
    pub fn variants(&self, name: &str) -> Vec<String> {
        self.media.keys().filter(|k| k.strip_prefix(name).is_some_and(|r| r.starts_with('@'))).cloned().collect()
    }

    /// Abschnitte, Kurve, Tempo, Quelle und Maßstab eines Datei-Cues
    fn file_parts(&self, c: &Cue) -> Result<(Vec<crate::player::Seg>, Vec<(f64, f64)>, f64, String, f64), String> {
        let name = s(c, "src").strip_prefix("file:").unwrap_or("");
        let dur = *self.media.get(name).ok_or_else(|| format!("Datei „{name}“ fehlt"))?;
        let rate = x(c, "rate").clamp(0.03, 33.0);
        let marks: Vec<(f64, i64)> = pairs(c.get("slices")).into_iter().map(|(a, n)| (a, n as i64)).collect();
        let mut segs = segments(dur, f(c, "start"), f(c, "end"), &marks);
        let mut env = pairs(c.get("env"));
        let fast = variant(name, rate.clamp(0.25, 4.0));
        if b(c, "keep") && rate != 1.0 && self.media.contains_key(&fast) {
            // vorgerechnete Fassung: Stellen umrechnen, dafür Tempo 1
            for g in segs.iter_mut() {
                (g.0, g.1) = (g.0 / rate, g.1 / rate);
            }
            for e in env.iter_mut() {
                e.0 /= rate;
            }
            return Ok((segs, env, 1.0, format!("file:{fast}"), rate));
        }
        Ok((segs, env, rate, format!("file:{name}"), 1.0))
    }

    /// Abspielstelle eines Datei-Cues, `off` Sekunden nach seinem Beginn; ohne Stelle ist er dann schon zu Ende
    pub(super) fn file_player(&self, c: &Cue, off: f64, t: f64) -> Result<(Option<Player>, String, f64), String> {
        let (segs, env, rate, src, scale) = self.file_parts(c)?;
        if segs.is_empty() {
            return Err("alle Abschnitte sind übersprungen".into());
        }
        let loops = x(c, "loops") as i64;
        Ok((Player::new(segs, loops, rate, env, off, t), src, scale))
    }

    pub(super) fn emit_play(&mut self, c: &Cue, p: &Player, src: &str, fade_in: Option<f64>, t: f64) {
        if !self.sounds(c) {
            return;
        }
        let obj = Self::obj_of(s(c, "id"));
        let (db, to, sec) = p.env_now(t);
        let mut j = json!({"src": src, "x": f(c, "x"), "y": f(c, "y"), "width": f(c, "width"), "gain": f(c, "gain"),
                           "fadeIn": fade_in.unwrap_or(f(c, "fadeIn")), "at": p.pos(t), "len": p.seg_rest(t), "rate": p.rate,
                           "env": db.max(SILENT)});
        if s(c, "route") == "direct" {
            j["levels"] = c.get("levels").cloned().unwrap_or(json!({}));
        }
        self.eng("/cue/play", vec![Val::S(obj.clone()), Val::S(j.to_string())]);
        if sec > 0.0 {
            self.eng("/cue/env", vec![Val::S(obj), Val::F(to.max(SILENT)), Val::F(sec)]);
        }
    }

    /// nächster Schritt einer laufenden Datei
    pub(super) fn play_step(&mut self, i: usize, t: f64) {
        let loud = self.sounds(&self.active[i].cue);
        let stay = b(&self.active[i].cue, "hold") && !self.in_playlist(&self.active[i].cue);
        let a = &mut self.active[i];
        let (id, serial) = (a.id.clone(), a.serial);
        let p = a.player.as_mut().expect("Abspielstelle");
        let steps = p.step(t);
        a.due = Some(p.due());
        let obj = Self::obj_of(&id);
        let mut bends = 0;
        for st in steps {
            match st {
                Step::Next(_) | Step::Env(..) if !loud => {}
                Step::Next(n) => {
                    let (at, len) = n.unwrap_or((0.0, -1.0));
                    self.eng("/cue/seg", vec![Val::S(obj.clone()), Val::F(at), Val::F(len)]);
                }
                Step::Env(db, sec) => {
                    // nach einem Sprung erst auf den neuen Wert, dann weiter: im selben Block zählte nur das Letzte
                    let late = 0.01 * bends as f64;
                    self.clock = t + late;
                    self.eng("/cue/env", vec![Val::S(obj.clone()), Val::F(db.max(SILENT)), Val::F((sec - late).max(0.0))]);
                    self.clock = t;
                    bends += 1;
                }
                Step::Passed => self.hand_over(&id, t),
                Step::End => {
                    self.hand_over(&id, t);
                    if stay {
                        self.freeze(serial, t);
                    } else {
                        self.finish(serial, t, true, 0.0);
                    }
                }
            }
        }
    }

    fn in_playlist(&self, c: &Cue) -> bool {
        self.cue(s(c, "group")).is_some_and(|g| s(g, "mode") == "playlist")
    }

    /// Film ist zu Ende und bleibt auf dem letzten Bild stehen; „folgt“ geht trotzdem weiter
    fn freeze(&mut self, serial: u64, t: f64) {
        let Some(a) = self.active.iter_mut().find(|a| a.serial == serial) else { return };
        a.due = None;
        a.dur = -1.0;
        let (first, chain, c) = (!a.frozen, a.chain, a.cue.clone());
        a.frozen = true;
        self.state_dirty = true;
        if first && self.sounds(&c) {
            self.eng(format!("/obj/{}/remove", Self::obj_of(s(&c, "id"))), vec![Val::F(0.05)]);
        }
        if first && chain && s(&c, "cont") == "follow" {
            self.chain_later(&c, t, 0.0);
        }
    }

    /// Devamp „nächsten Cue starten“: der Durchgang ist zu Ende
    fn hand_over(&mut self, id: &str, t: f64) {
        let (now, rest): (Vec<Handoff>, Vec<Handoff>) = std::mem::take(&mut self.hand).into_iter().partition(|h| h.target == id);
        self.hand = rest;
        for h in now {
            self.chain(&h.cue, t, 0.0);
        }
    }

    /// Eben gestartete Dateien klingen erst `by` Sekunden später (der Klang musste noch geladen werden)
    pub fn late(&mut self, by: f64, now: f64) {
        for a in self.active.iter_mut().filter(|a| a.player.as_ref().is_some_and(|p| p.n == 0 && now - p.seg_start() < 0.02)) {
            a.t0 += by;
            let p = a.player.as_mut().unwrap();
            p.shift(by);
            a.due = a.hold.is_none().then(|| p.due());
        }
    }

    /// Rückmeldung der Engine: Sprung Nummer `n` des Objekts war zur Zeit `at`
    pub fn on_seg(&mut self, obj: &str, n: i64, at: f64) {
        let Some(a) = self.active.iter_mut().find(|a| a.hold.is_none() && Self::obj_of(&a.id) == obj) else { return };
        if let Some(p) = &mut a.player {
            // kleine Unterschiede sind nur Laufzeit der Meldung
            if n != p.n || (p.seg_start() - at).abs() > 0.004 {
                p.synced(n, at);
                a.due = Some(p.due());
            }
        }
    }

    /// Stelle, an der die Engine gerade ist (jede Sekunde)
    pub fn on_pos(&mut self, obj: &str, n: i64, sec: f64, at: f64) {
        let Some(a) = self.active.iter_mut().find(|a| a.hold.is_none() && !a.frozen && Self::obj_of(&a.id) == obj) else { return };
        if let Some(p) = a.player.as_mut().filter(|_| a.started) {
            if p.heard(n, sec, at) {
                a.due = Some(p.due());
            }
        }
    }

    /// Änderungen an laufenden Cues sofort hörbar machen
    pub(super) fn live(&mut self, now: f64) {
        let edits: Vec<(String, Cue, Cue)> = self
            .active
            .iter()
            .filter_map(|a| Some((a.id.clone(), a.cue.clone(), self.cue(&a.id).filter(|c| **c != a.cue)?.clone())))
            .collect();
        for (id, old, new) in edits {
            let diff = |keys: &[&str]| keys.iter().any(|k| old.get(*k) != new.get(*k));
            let a = self.active.iter_mut().find(|a| a.id == id).unwrap();
            a.cue = new.clone();
            if !a.started || !matches!(s(&new, "type"), "audio" | "video") {
                continue;
            }
            self.live_pic(&id, &old, &new);
            if diff(&["src"]) {
                continue; // anderer Klang: gilt ab dem nächsten Auslösen
            }
            if diff(&["start", "end", "slices", "loops", "rate", "keep", "env"]) {
                self.recut(&id, &new, now);
            }
            if !self.sounds(&new) {
                continue;
            }
            let obj = Self::obj_of(&id);
            if diff(&["gain"]) {
                self.eng(format!("/obj/{obj}/gain"), vec![Val::F(f(&new, "gain")), Val::F(0.1)]);
            }
            if diff(&["x", "y"]) {
                self.eng(format!("/obj/{obj}/pos"), vec![Val::F(f(&new, "x")), Val::F(f(&new, "y"))]);
            }
            if diff(&["width"]) {
                self.eng(format!("/obj/{obj}/width"), vec![Val::F(f(&new, "width"))]);
            }
            if diff(&["route", "levels"]) {
                let direct = s(&new, "route") == "direct";
                let l = if direct { new.get("levels").cloned().unwrap_or(json!({})) } else { Value::Null };
                self.eng(format!("/obj/{obj}/levels"), vec![Val::S(l.to_string())]);
            }
        }
    }

    /// Schnitt, Schleifen, Tempo oder Kurve geändert: an derselben Stelle mit den neuen Angaben weiterspielen
    fn recut(&mut self, id: &str, c: &Cue, now: f64) {
        let Some(a) = self.active.iter().find(|a| a.id == id) else { return };
        let Some(p) = &a.player else { return };
        let at = a.hold.map(|h| h.0).unwrap_or(now);
        let Ok((segs, env, rate, src, scale)) = self.file_parts(c) else { return };
        let pos = p.pos(at) * a.scale / scale;
        // die Stelle ist weggeschnitten: was läuft, spielt so zu Ende
        let Some(i) = segs.iter().position(|g| g.0 <= pos && pos < g.1) else { return };
        let left = if segs[i].2 < 0 { -1 } else { segs[i].2 - 1 };
        let outer = match x(c, "loops") as i64 {
            n if n <= 0 => -1,
            n => n - 1,
        };
        let Some(p) = Player::resume(segs, rate, env, (i, left, outer, pos), 0.0, at) else { return };
        self.emit_play(c, &p, &src, Some(0.01), now);
        let a = self.active.iter_mut().find(|a| a.id == id).unwrap();
        a.dur = p.remaining(at).map(|r| at - a.t0 + r).unwrap_or(-1.0);
        a.due = a.hold.is_none().then(|| p.due());
        a.player = Some(p);
        a.scale = scale;
        a.frozen = false;
        if a.hold.is_some() && self.sounds(c) {
            self.eng(format!("/obj/{}/pause", Self::obj_of(id)), vec![Val::I(1)]);
        }
        self.state_dirty = true;
    }

    /// In einem laufenden Cue an eine andere Stelle springen (s ab Beginn, negativ vom Ende)
    pub(super) fn seek(&mut self, id: &str, at: f64, now: f64) {
        let Some(a) = self.active.iter().find(|a| a.id == id) else { return };
        let (chain, c, held) = (a.chain, a.cue.clone(), a.hold.is_some());
        let off = self.entry(id, at);
        if a.player.is_none() || held || a.frozen {
            // auch aus der Pause: von dort weiter
            self.stop(id, 0.03, now);
            return self.fire_with(id, chain, now, off, None);
        }
        let off = (off - f(&c, "pre")).max(0.0);
        let Ok((p, src, _)) = self.file_player(&c, off, now) else { return };
        let Some(p) = p else {
            let serial = a.serial;
            return self.finish(serial, now, true, 0.0);
        };
        self.emit_play(&c, &p, &src, Some(0.02), now);
        if let Some(a) = self.active.iter_mut().find(|a| a.id == id) {
            a.t0 = now - off;
            a.dur = p.remaining(now).map(|r| off + r).unwrap_or(-1.0);
            a.due = Some(p.due());
            a.player = Some(p);
        }
        self.state_dirty = true;
    }

    /// laufende Dateien für die Sicherung
    pub fn playing(&self, now: f64) -> Vec<Saved> {
        self.active
            .iter()
            .filter_map(|a| {
                let (i, left, outer, pos) = a.player.as_ref()?.saved(a.hold.map(|h| h.0).unwrap_or(now));
                Some((a.id.clone(), i, left, outer, pos))
            })
            .collect()
    }

    /// Nach einem Neustart: Datei dort weiterspielen, wo sie jetzt wäre (`gap` = Sekunden seit der Sicherung)
    pub fn resume_file(&mut self, saved: &Saved, gap: f64, now: f64) -> bool {
        let Some(c) = self.cue(&saved.0).cloned() else { return false };
        if self.is_active(&saved.0) || !s(&c, "src").starts_with("file:") {
            return false;
        }
        self.clock = now;
        let Ok((segs, env, rate, src, scale)) = self.file_parts(&c) else { return false };
        let Some(p) = Player::resume(segs, rate, env, (saved.1, saved.2, saved.3, saved.4), gap, now) else { return false };
        self.emit_play(&c, &p, &src, Some(0.3), now);
        let mut a = self.new_active(c.clone(), false, now);
        a.started = true;
        a.dur = p.remaining(now).unwrap_or(-1.0);
        a.due = Some(p.due());
        if self.sounds(&c) {
            a.after = After::Remove(Self::obj_of(&saved.0));
        }
        a.player = Some(p);
        a.scale = scale;
        let serial = a.serial;
        self.active.push(a);
        if s(&c, "type") == "video" {
            self.show_pic(&c, serial, Some(0.3), now, 0.0);
        }
        self.state_dirty = true;
        true
    }

    /// Die Klang-Engine ist neu gestartet: laufende Dateien an der jetzigen Stelle neu anstoßen
    pub fn replay(&mut self, now: f64) {
        self.clock = now;
        let run: Vec<(Cue, f64)> = self
            .active
            .iter()
            .filter(|a| a.player.is_some() && !a.frozen && self.sounds(&a.cue))
            .map(|a| (a.cue.clone(), a.hold.map(|h| h.0).unwrap_or(now)))
            .collect();
        for (c, at) in run {
            let Ok((segs, env, _, src, _)) = self.file_parts(&c) else { continue };
            let id = s(&c, "id").to_string();
            let Some(a) = self.active.iter_mut().find(|a| a.id == id) else { continue };
            let old = a.player.as_ref().unwrap();
            let Some(p) = Player::resume(segs, old.rate, env, old.saved(at), 0.0, at) else { continue };
            let held = a.hold.is_some();
            a.due = (!held).then(|| p.due());
            a.player = Some(p.clone());
            self.emit_play(&c, &p, &src, Some(0.05), at);
            if held {
                self.eng(format!("/obj/{}/pause", Self::obj_of(&id)), vec![Val::I(1)]);
            }
        }
        self.ducked.clear();
    }
}
