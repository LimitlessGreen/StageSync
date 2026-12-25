//! Bild: welche Ebenen gerade zu sehen sind, wo, wie deckend und an welcher Stelle ihrer Datei.
//!
//! Der Kern schickt keine Einzelbefehle an die Bildrechner, sondern beschreibt den ganzen Zustand (`video_json`): Lage,
//! laufende Blenden und Abspielstelle als Formeln über der Zeit des Servers. Wer dazukommt, neu startet oder zum Backup
//! wechselt, zeigt damit sofort das Richtige. Lage und Größe zählen in Teilen der Leinwand, nicht in Bildpunkten.

use super::cue::*;
use super::*;

/// Was sich an einem Bild einstellen und blenden lässt, mit Vorgabe. `x`/`y` in Breiten bzw. Höhen der Leinwand ab Mitte
/// (y nach unten), `rot`/`hue` in Grad.
pub const PIC: [(&str, f64); 9] = [
    ("x", 0.0), ("y", 0.0), ("scale", 1.0), ("rot", 0.0), ("opacity", 1.0), ("bright", 1.0), ("contrast", 1.0), ("sat", 1.0),
    ("hue", 0.0),
];

fn def(k: &str) -> f64 {
    PIC.iter().find(|p| p.0 == k).map(|p| p.1).unwrap_or(0.0)
}

/// Bild oder Film im Arbeitsordner
#[derive(Clone, Copy, Debug, PartialEq, Default)]
pub struct Kind {
    /// hat ein Bild
    pub pic: bool,
    /// steht still
    pub still: bool,
    /// hat eine Tonspur
    pub sound: bool,
}

/// Blende eines Werts: von, nach, Beginn, Dauer, Verlauf wie bei den Klängen
#[derive(Clone, Debug, PartialEq)]
struct Anim {
    from: f64,
    to: f64,
    t0: f64,
    sec: f64,
    curve: String,
}

impl Anim {
    fn at(&self, t: f64) -> f64 {
        let k = if self.sec <= 0.0 { 1.0 } else { ((t - self.t0) / self.sec).clamp(0.0, 1.0) };
        self.from + (self.to - self.from) * shape(&self.curve, k)
    }
}

/// Verlauf einer Blende, 0…1; dieselben Kurven rechnet `stagevideo`
pub fn shape(curve: &str, k: f64) -> f64 {
    match curve {
        "s" => 0.5 - 0.5 * libm::cos(k * std::f64::consts::PI),
        "auf" => libm::sin(k * std::f64::consts::FRAC_PI_2),
        "ab" => 1.0 - libm::cos(k * std::f64::consts::FRAC_PI_2),
        _ => k,
    }
}

/// Eine sichtbare Ebene. Sie überlebt ihren Cue, solange sie ausblendet.
pub(super) struct Layer {
    serial: u64,
    cue: Cue,
    anims: Vec<(&'static str, Anim)>,
    /// Einblenden: Beginn, Dauer
    fade_in: (f64, f64),
    /// Ausblenden nach Stopp: Beginn, Dauer; danach ist die Ebene weg
    kill: Option<(f64, f64)>,
    /// Abspielstelle, als der Cue endete
    last: Value,
}

impl Runner {
    pub fn set_kinds(&mut self, kinds: HashMap<String, Kind>) {
        self.kinds = kinds;
    }

    pub(super) fn kind(&self, c: &Cue) -> Kind {
        s(c, "src").strip_prefix("file:").and_then(|n| self.kinds.get(n)).copied().unwrap_or(Kind { sound: true, ..Kind::default() })
    }

    /// Hat der Cue einen Klang in der Klang-Ebene?
    pub(super) fn sounds(&self, c: &Cue) -> bool {
        match s(c, "type") {
            "audio" => true,
            "video" => s(c, "src").starts_with("file:") && self.kind(c).sound,
            _ => false,
        }
    }

    /// Film oder Klang mit Abspielstelle
    pub(super) fn plays(&self, c: &Cue) -> bool {
        s(c, "src").starts_with("file:") && match s(c, "type") {
            "audio" => true,
            "video" => !self.kind(c).still,
            _ => false,
        }
    }

    // ------------------------------------------------------------ Ebenen
    pub(super) fn show_pic(&mut self, c: &Cue, serial: u64, fade_in: Option<f64>, t: f64, off: f64) {
        let sec = fade_in.unwrap_or(f(c, "fadeIn"));
        self.layers.push(Layer { serial, cue: c.clone(), anims: Vec::new(), fade_in: (t - off, sec), kill: None, last: Value::Null });
    }

    /// Ebene eines Cues ausblenden und danach wegnehmen
    pub(super) fn drop_pic(&mut self, a: &Active, fade: f64, t: f64) {
        let play = Self::play_json(a);
        if let Some(l) = self.layers.iter_mut().find(|l| l.serial == a.serial) {
            l.last = play;
            l.kill = Some((t, fade.max(0.0)));
        }
        self.sweep(t);
    }

    pub(super) fn sweep(&mut self, t: f64) {
        self.layers.retain(|l| l.kill.is_none_or(|(at, sec)| at + sec > t));
    }

    /// Bild-Blende auf alle Ebenen der Cues `ids`; ohne Angaben blendet ein Fade mit „danach stoppen“ das Bild aus
    pub(super) fn fade_pics(&mut self, c: &Cue, ids: &[String], sec: f64, t: f64) {
        let mut goal: Vec<(&'static str, f64)> = PIC.iter().filter_map(|p| Some((p.0, c.get("pic")?.get(p.0)?.as_f64()?))).collect();
        let rel = b(c, "rel") && !goal.is_empty();
        if goal.is_empty() && b(c, "stop") {
            goal.push(("opacity", 0.0));
        }
        let serials: Vec<u64> = self.active.iter().filter(|a| ids.contains(&a.id)).map(|a| a.serial).collect();
        for l in self.layers.iter_mut().filter(|l| serials.contains(&l.serial)) {
            for (k, v) in &goal {
                let from = l.value(k, t);
                let to = match *k {
                    _ if !rel => *v,
                    "scale" | "bright" | "contrast" | "sat" => from * v,
                    _ => from + v,
                };
                l.anims.retain(|a| a.0 != *k);
                l.anims.push((k, Anim { from, to, t0: t, sec, curve: s(c, "curve").into() }));
            }
        }
    }

    /// Änderung am laufenden Cue sofort zeigen
    pub(super) fn live_pic(&mut self, id: &str, old: &Cue, new: &Cue) {
        let Some(serial) = self.active.iter().find(|a| a.id == id).map(|a| a.serial) else { return };
        let Some(l) = self.layers.iter_mut().find(|l| l.serial == serial) else { return };
        let get = |c: &Cue, k: &str| c.get("pic").and_then(|p| p.get(k)).and_then(Value::as_f64);
        l.anims.retain(|(k, _)| get(old, k) == get(new, k));
        let mut c = new.clone();
        c.insert("src".into(), old.get("src").cloned().unwrap_or(json!(""))); // anderes Bild gilt ab dem nächsten Auslösen
        l.cue = c;
    }

    /// Einen Wert des laufenden Bildes sofort setzen; gilt, bis der Cue neu startet oder in der Liste geändert wird
    pub(super) fn pic_now(&mut self, id: &str, k: &str, v: f64, now: f64) {
        let Some(k) = PIC.iter().map(|p| p.0).find(|p| *p == k).filter(|_| v.is_finite()) else { return };
        for l in self.layers.iter_mut().filter(|l| l.kill.is_none() && s(&l.cue, "id") == id) {
            l.anims.retain(|a| a.0 != k);
            l.anims.push((k, Anim { from: v, to: v, t0: now, sec: 0.0, curve: String::new() }));
        }
    }

    /// Bilder, die gerade stehen, mit ihren geblendeten Werten – für die Sicherung
    pub fn pics_saved(&self, now: f64) -> Value {
        self.layers
            .iter()
            .filter(|l| l.kill.is_none())
            .map(|l| {
                let an: Map<String, Value> = l.anims.iter().map(|(k, a)| (k.to_string(), json!(a.to))).collect();
                json!([s(&l.cue, "id"), an, self.active.iter().find(|a| a.serial == l.serial).map(|a| now - a.t0).unwrap_or(0.0)])
            })
            .collect()
    }

    /// Nach einem Neustart: stehende Bilder wieder zeigen, geblendete Werte wiederherstellen. Filme kommen vorher mit
    /// `resume_file` zurück.
    pub fn resume_pics(&mut self, saved: &Value, gap: f64, now: f64) -> usize {
        let mut n = 0;
        for p in saved.as_array().into_iter().flatten() {
            let Some(c) = p[0].as_str().and_then(|id| self.cue(id)).filter(|c| s(c, "type") == "video").cloned() else { continue };
            let id = s(&c, "id").to_string();
            if !self.is_active(&id) {
                if self.plays(&c) {
                    continue; // Film, der inzwischen zu Ende ist
                }
                let el = p[2].as_f64().unwrap_or(0.0) + gap;
                let dur = f(&c, "dur");
                if dur > 0.0 && el >= dur {
                    continue;
                }
                let mut a = self.new_active(c.clone(), false, now);
                a.started = true;
                a.t0 = now - el;
                a.dur = if dur > 0.0 { dur } else { -1.0 };
                a.due = (dur > 0.0).then_some(now + dur - el);
                let serial = a.serial;
                self.active.push(a);
                self.show_pic(&c, serial, Some(0.3), now, 0.0);
                n += 1;
            }
            let serial = self.active.iter().find(|a| a.id == id).map(|a| a.serial).unwrap_or(0);
            if let Some(l) = self.layers.iter_mut().find(|l| l.serial == serial) {
                for (k, _) in PIC {
                    if let Some(v) = p[1][k].as_f64() {
                        l.anims.push((k, Anim { from: v, to: v, t0: now, sec: 0.0, curve: String::new() }));
                    }
                }
            }
        }
        self.state_dirty = true;
        n
    }

    // ------------------------------------------------------------ Beschreibung für die Bildrechner
    /// Stelle im Film: zur Zeit `t` bei `pos`, mit `rate` weiter bis `end`, dann bei `next` (null = stehen bleiben)
    fn play_json(a: &Active) -> Value {
        let Some(p) = &a.player else { return Value::Null };
        let k = a.scale;
        let t = a.hold.map(|h| h.0).unwrap_or(p.seg_start());
        let pos = if a.frozen { p.seg_stop() } else { p.pos(t) };
        json!({"t": r4(t), "pos": r4(pos * k), "rate": if a.hold.is_some() || a.frozen { 0.0 } else { r4(p.rate * k) },
               "end": r4(p.seg_stop() * k), "next": p.next_start().map(|n| r4(n * k))})
    }

    /// Alles, was die Bildrechner zeigen sollen. `soon`: was der nächste GO bringt – sie laden es vor.
    pub fn video_json(&self) -> Value {
        let layers: Vec<Value> = self
            .layers
            .iter()
            .map(|l| {
                let a = self.active.iter().find(|a| a.serial == l.serial);
                let mut j = Self::pic_json(&l.cue);
                j["key"] = json!(l.serial);
                j["play"] = a.map(Self::play_json).unwrap_or_else(|| l.last.clone());
                j["in"] = json!([r4(l.fade_in.0), l.fade_in.1]);
                if let Some((t, sec)) = l.kill {
                    j["kill"] = json!([r4(t), sec]);
                }
                let out = x(&l.cue, "fadeOut");
                if let Some(end) = a.filter(|a| out > 0.0 && a.hold.is_none() && !b(&l.cue, "hold")).and_then(|a| match &a.player {
                    Some(p) => p.end(),
                    None => a.due,
                }) {
                    j["out"] = json!([r4(end - out), out]);
                }
                for (k, an) in &l.anims {
                    j["pic"][*k] = if an.sec > 0.0 { json!([r4(an.from), r4(an.to), r4(an.t0), an.sec, an.curve]) } else { json!(r4(an.to)) };
                }
                j
            })
            .collect();
        json!({"layers": layers})
    }

    fn pic_json(c: &Cue) -> Value {
        let mut j = json!({"id": s(c, "id"), "src": s(c, "src"), "stage": s(c, "stage"), "z": c.get("layer").cloned().unwrap_or(json!(0)),
                           "pic": {}});
        for (k, _) in PIC {
            if let Some(v) = c.get("pic").and_then(|p| p.get(k)).and_then(Value::as_f64) {
                j["pic"][k] = json!(v);
            }
        }
        for k in ["fit", "blend", "crop", "text", "style"] {
            if let Some(v) = c.get(k) {
                j[k] = v.clone();
            }
        }
        j
    }

    /// Bilder, die der nächste GO (samt Kette und Gruppen) oder vorgemerkte Cues bringen: Ebene und Stelle, an der sie beginnen
    pub fn soon_json(&self) -> Value {
        let mut ids: Vec<String> = Vec::new();
        self.reach(&self.playhead, &mut ids, true, 0);
        for id in self.loaded.keys() {
            self.reach(id, &mut ids, true, 0);
        }
        for a in &self.active {
            if let Some(l) = &a.list {
                let next = l.order.get(l.k + 1).or(l.order.first().filter(|_| b(&a.cue, "loop")));
                if let Some(n) = next {
                    self.reach(n, &mut ids, false, 0);
                }
            } else if a.chain && s(&a.cue, "cont") != "none" {
                if let Some(n) = self.chain_next(&a.cue) {
                    self.reach(&n, &mut ids, true, 0);
                }
            }
        }
        let mut out = Vec::new();
        for c in ids.iter().filter_map(|i| self.cue(i)).filter(|c| s(c, "type") == "video" && !self.is_active(s(c, "id"))) {
            let mut j = Self::pic_json(c);
            if self.plays(c) {
                let off = self.loaded.get(s(c, "id")).map(|at| (self.entry(s(c, "id"), *at) - f(c, "pre")).max(0.0)).unwrap_or(0.0);
                let Ok((Some(p), _, k)) = self.file_player(c, off, 0.0) else { continue };
                j["at"] = json!(r4(p.pos(0.0) * k));
            }
            out.push(j);
            if out.len() >= 8 {
                break;
            }
        }
        Value::Array(out)
    }

    fn reach(&self, id: &str, out: &mut Vec<String>, chain: bool, deep: u32) {
        let Some(c) = self.cue(id) else { return };
        if out.len() > 60 || deep > 40 || out.iter().any(|o| o == id) || !self.armed(c) {
            return;
        }
        out.push(id.to_string());
        if s(c, "type") == "group" {
            let kids = self.children(id);
            let all = matches!(s(c, "mode"), "all" | "random");
            for k in kids.iter().take(if all { usize::MAX } else { 1 }) {
                self.reach(s(k, "id"), out, !all, deep + 1);
            }
        } else if s(c, "type") == "start" {
            self.reach(self.target(c), out, true, deep + 1);
        }
        if chain && s(c, "cont") != "none" {
            if let Some(n) = self.chain_next(c) {
                self.reach(&n, out, true, deep + 1);
            }
        }
    }
}

impl Layer {
    fn value(&self, k: &str, t: f64) -> f64 {
        self.anims
            .iter()
            .find(|a| a.0 == k)
            .map(|a| a.1.at(t))
            .or_else(|| self.cue.get("pic").and_then(|p| p.get(k)).and_then(Value::as_f64))
            .unwrap_or(def(k))
    }
}

fn r4(v: f64) -> f64 {
    (v * 1e4).round() / 1e4
}
