//! Der Bildrechner ohne Fenster: übersetzt den Zustand des Servers in Quellen und Ebenen und malt die Leinwände.

use crate::files::Files;
use crate::link::Link;
use crate::render::{Gpu, Look, OutPlan, Picture, Stage, BLENDS};
use crate::source::{Info, Live, Movie, Still};
use crate::text;
use serde_json::{json, Value};
use stagecore::video::{opacity, value, Play};
use std::collections::HashMap;
use std::time::{Duration, Instant};

enum Source {
    /// Datei ist noch nicht hier
    Wait,
    Movie(Box<Movie>),
    Live(Live),
    Still(Still),
    /// Bild steht fertig auf der Karte
    Done,
}

struct Clip {
    layer: Value,
    /// was die Quelle bestimmt; ändert es sich, wird neu geladen
    sig: String,
    source: Source,
    pic: Option<Picture>,
}

pub struct Out {
    pub id: String,
    pub conf: Value,
    pub plan: OutPlan,
    pub stage: String,
}

pub struct Player {
    pub gpu: Gpu,
    link: Link,
    files: Files,
    name: String,
    /// einziger Bildrechner für Ausgänge ohne Angabe
    pub outs: Vec<Out>,
    stages: Vec<Stage>,
    clips: HashMap<u64, Clip>,
    /// vorgeladen, nach Cue
    soon: HashMap<String, Clip>,
    tests: HashMap<String, Picture>,
    test_sig: String,
    test: Option<String>,
    media: Value,
    hw: bool,
    rig_rev: u64,
    state_rev: u64,
    media_rev: u64,
    pub outs_rev: u64,
    late: u32,
    said: HashMap<String, Instant>,
    /// geglättete Uhr der Anzeige
    clock: f64,
    pub watch: bool,
    pub lead: f64,
    pub delay: f64,
}

fn crop(l: &Value) -> [f64; 4] {
    let n = |i: usize| l["crop"].get(i).and_then(Value::as_f64).unwrap_or(0.0).clamp(0.0, 0.98);
    let (x, y) = (n(0), n(1));
    [x, y, (1.0 - n(2)).max(x + 0.01), (1.0 - n(3)).max(y + 0.01)]
}

impl Player {
    pub fn new(gpu: Gpu, link: Link, files: Files, name: String) -> Player {
        Player { gpu, link, files, name, outs: vec![], stages: vec![], clips: HashMap::new(), soon: HashMap::new(), tests: HashMap::new(), test: None, test_sig: String::new(),
                 media: Value::Null, hw: false, rig_rev: 0, state_rev: 0, media_rev: 0, outs_rev: 0, late: 0, said: HashMap::new(), clock: 0.0,
                 watch: false, lead: 0.0, delay: 0.0 }
    }

    /// höchstens alle 30 s dieselbe Meldung
    fn say(&mut self, t: String) {
        if self.said.get(&t).is_none_or(|x| x.elapsed() > Duration::from_secs(30)) {
            eprintln!("[bild] {t}");
            self.said.insert(t.clone(), Instant::now());
            self.link.lock().unwrap().logs.push(t);
        }
    }

    /// Zeit des Servers für ein Bild, das in `ahead` Sekunden zu sehen ist; geglättet auf den Takt des Bildschirms
    pub fn time(&mut self, local: f64, step: f64, ahead: f64) -> f64 {
        let real = local + self.link.lock().unwrap().offset - self.lead - self.delay + ahead;
        if step <= 0.0 || (real - self.clock).abs() > 2.5 * step {
            self.clock = real;
        } else {
            let n = ((real - self.clock) / step).round().max(1.0);
            self.clock += n * step;
            self.clock += (real - self.clock) * 0.05;
        }
        self.clock
    }

    /// Meldungen des Servers übernehmen und alle Leinwände für die Zeit `t` malen
    pub fn update(&mut self, t: f64) {
        self.pull();
        self.feed(t);
        self.paint(t);
    }

    fn pull(&mut self) {
        let (rig, media, state) = {
            let l = self.link.lock().unwrap();
            self.watch = l.watch;
            let test = l.test.clone();
            if test != self.test {
                self.test = test;
            }
            ((l.rig_rev != self.rig_rev).then(|| (l.rig_rev, l.rig.clone())), (l.media_rev != self.media_rev).then(|| (l.media_rev, l.media.clone())),
             (l.state_rev != self.state_rev).then(|| (l.state_rev, l.layers.clone(), l.soon.clone())))
        };
        if let Some((rev, m)) = media {
            self.media_rev = rev;
            self.media = m;
        }
        if let Some((rev, r)) = rig {
            self.rig_rev = rev;
            self.set_rig(&r);
        }
        if let Some((rev, layers, soon)) = state {
            self.state_rev = rev;
            self.set_state(layers, soon);
        }
        // Dateien, die inzwischen angekommen sind
        let wait: Vec<(bool, u64, String)> = self.clips.iter().filter(|c| matches!(c.1.source, Source::Wait)).map(|c| (true, *c.0, String::new()))
            .chain(self.soon.iter().filter(|c| matches!(c.1.source, Source::Wait)).map(|c| (false, 0, c.0.clone()))).collect();
        for (run, k, id) in wait {
            let Some(l) = (if run { self.clips.get(&k) } else { self.soon.get(&id) }).map(|c| c.layer.clone()) else { continue };
            let s = self.open(&l, None);
            if let Some(c) = if run { self.clips.get_mut(&k) } else { self.soon.get_mut(&id) } {
                c.source = s;
            }
        }
    }

    fn set_rig(&mut self, r: &Value) {
        self.lead = r["lead"].as_f64().unwrap_or(0.06);
        self.delay = r["delay"].as_f64().unwrap_or(0.0);
        self.hw = r["hw"] == true;
        // Testbild nur neu malen, wenn sich etwas geändert hat, das darauf zu sehen ist
        let sig = r["stages"].to_string() + &r["outputs"].as_array().into_iter().flatten().map(|o| format!("{}{}{}{}{}", o["id"], o["name"], o["src"], o["stage"], o["on"])).collect::<String>();
        if sig != self.test_sig {
            self.test_sig = sig;
            self.tests.clear();
        }
        let all: Vec<&Value> = r["outputs"].as_array().into_iter().flatten().collect();
        let mine: Vec<Value> = all.into_iter().filter(|o| o["on"] != false && (o["host"] == self.name.as_str() || o["host"] == "")).cloned().collect();
        let mut stages = Vec::new();
        for s in r["stages"].as_array().into_iter().flatten().filter(|s| mine.iter().any(|o| o["stage"] == s["id"])) {
            let (id, name) = (s["id"].as_str().unwrap_or(""), s["name"].as_str().unwrap_or(""));
            let n = |k: &str| (s[k].as_f64().unwrap_or(1080.0) as u32).clamp(16, self.gpu.max);
            match self.stages.iter().position(|o| o.id == id && (o.w, o.h) == (n("w"), n("h"))) {
                Some(i) => {
                    let mut old = self.stages.remove(i);
                    old.name = name.into();
                    stages.push(old);
                }
                None => stages.push(self.gpu.stage(id, name, n("w"), n("h"))),
            }
        }
        self.stages = stages;
        self.outs = mine.into_iter().filter_map(|o| {
            let st = self.stages.iter().find(|s| o["stage"] == s.id.as_str())?;
            Some(Out { id: o["id"].as_str().unwrap_or("").into(), plan: self.gpu.plan(&o, st), stage: st.id.clone(), conf: o })
        }).collect();
        self.outs_rev += 1;
        // Ebenen auf neu hinzugekommenen Leinwänden
        self.state_rev = 0;
    }

    /// Leinwand einer Ebene; unbekannte laufen auf der ersten
    fn stage_of(&self, l: &Value, first: &str) -> String {
        let id = l["stage"].as_str().unwrap_or("");
        let known = { self.link.lock().unwrap().rig["stages"].as_array().is_some_and(|a| a.iter().any(|s| s["id"] == id)) };
        if known { id.into() } else { first.into() }
    }

    fn set_state(&mut self, layers: Vec<Value>, soon: Vec<Value>) {
        let first = { self.link.lock().unwrap().rig["stages"][0]["id"].as_str().unwrap_or("").to_string() };
        let mine = |me: &Self, mut l: Value| -> Option<Value> {
            let st = me.stage_of(&l, &first);
            l["stage"] = json!(st);
            me.stages.iter().any(|s| s.id == st).then_some(l)
        };
        let layers: Vec<Value> = layers.into_iter().filter_map(|l| mine(self, l)).collect();
        let soon: Vec<Value> = soon.into_iter().filter_map(|l| mine(self, l)).collect();
        let now = self.clock;
        let mut old = std::mem::take(&mut self.clips);
        let mut new = HashMap::new();
        for l in layers {
            let key = l["key"].as_u64().unwrap_or(0);
            let sig = Self::sig(&l);
            let pos = Play::parse(&l["play"]).map(|p| p.at(now));
            let fits = |c: &Clip| c.sig == sig && c.layer["id"] == l["id"] && match (&c.source, pos) {
                (Source::Movie(m), Some(p)) => m.covers(p),
                _ => true,
            };
            let clip = old.remove(&key).filter(|c| c.sig == sig && c.layer["id"] == l["id"])
                .or_else(|| {
                    let id = l["id"].as_str().unwrap_or("");
                    if self.soon.get(id).is_some_and(fits) { self.soon.remove(id) } else { None }
                })
                // anderer Server (Backup): andere Nummern, gleiche Bilder
                .or_else(|| {
                    let k = old.iter().find(|(_, c)| fits(c)).map(|c| *c.0)?;
                    old.remove(&k)
                });
            let clip = match clip {
                Some(c) => Clip { layer: l, ..c },
                None => Clip { source: self.open(&l, pos), sig, pic: None, layer: l },
            };
            new.insert(key, clip);
        }
        self.clips = new;
        let mut keep = std::mem::take(&mut self.soon);
        for l in soon {
            let id = l["id"].as_str().unwrap_or("").to_string();
            let sig = Self::sig(&l);
            let same = keep.remove(&id).filter(|c| c.sig == sig && c.layer["at"] == l["at"]);
            let c = match same {
                Some(c) => Clip { layer: l, ..c },
                None => Clip { source: self.open(&l, l["at"].as_f64()), sig, pic: None, layer: l },
            };
            self.soon.insert(id, c);
        }
    }

    fn sig(l: &Value) -> String {
        if l["src"] == "text" { format!("text {} {} {}", l["stage"], l["text"], l["style"]) } else { l["src"].as_str().unwrap_or("").to_string() }
    }

    fn open(&mut self, l: &Value, at: Option<f64>) -> Source {
        let src = l["src"].as_str().unwrap_or("").to_string();
        let max = self.gpu.max.min(8192);
        if src == "text" {
            let st = self.stages.iter().find(|s| l["stage"] == s.id.as_str()).map(|s| (s.w, s.h)).unwrap_or((1920, 1080));
            return Source::Still(Still::text(l["text"].as_str().unwrap_or("").into(), l["style"].clone(), st, max));
        }
        if src.starts_with("color:") {
            return Source::Done;
        }
        let Some(name) = src.strip_prefix("file:") else {
            return match Live::open(&src) {
                Some(s) => Source::Live(s),
                None => {
                    self.say(format!("Quelle geht nicht: {src}"));
                    Source::Done
                }
            };
        };
        let Some(path) = self.files.get(name) else { return Source::Wait };
        let m = &self.media[name];
        if m["still"] == true {
            return Source::Still(Still::image(path, max));
        }
        let at = at.or_else(|| l["at"].as_f64()).or_else(|| Play::parse(&l["play"]).map(|p| p.at(self.clock))).unwrap_or(0.0);
        Source::Movie(Box::new(Movie::open(Info::new(path, m, self.hw), at)))
    }

    /// neue Bilder aus den Quellen auf die Karte
    fn feed(&mut self, t: f64) {
        let mut errs = Vec::new();
        for (run, c) in self.clips.values_mut().map(|c| (true, c)).chain(self.soon.values_mut().map(|c| (false, c))) {
            match &mut c.source {
                Source::Movie(m) => {
                    if !run {
                        m.ready();
                        continue;
                    }
                    let Some(p) = Play::parse(&c.layer["play"]) else { continue };
                    let late = m.late;
                    if let Some(f) = m.tick(&p, t) {
                        c.pic = Some(self.gpu.frame(c.pic.take(), &f));
                        m.recycle(f);
                    }
                    self.late += m.late - late;
                }
                Source::Live(s) => {
                    if let Some(f) = s.tick() {
                        c.pic = Some(self.gpu.frame(c.pic.take(), &f));
                    }
                }
                Source::Still(s) => match s.take() {
                    Some(Ok(i)) => {
                        c.pic = Some(self.gpu.still(&i));
                        c.source = Source::Done;
                    }
                    Some(Err(e)) => {
                        errs.push(format!("{}: {e}", c.layer["src"].as_str().unwrap_or("")));
                        c.source = Source::Done;
                    }
                    None => {}
                },
                Source::Done if c.pic.is_none() && c.sig.starts_with("color:") => c.pic = Some(self.gpu.fill()),
                _ => {}
            }
        }
        for e in errs {
            self.say(e);
        }
        if let Some(st) = self.test.clone() {
            for s in self.stages.iter().filter(|s| st.is_empty() || s.id == st) {
                if !self.tests.contains_key(&s.id) {
                    let outs: Vec<(String, [f64; 4])> = self.outs.iter().filter(|o| o.stage == s.id).map(|o| {
                        let n = |i: usize| o.conf["src"][i].as_f64().unwrap_or(0.0);
                        (o.conf["name"].as_str().filter(|n| !n.is_empty()).unwrap_or(&o.id).to_string(), [n(0), n(1), n(2), n(3)])
                    }).collect();
                    let p = self.gpu.still(&text::pattern(s.w, s.h, &s.name, &outs));
                    self.tests.insert(s.id.clone(), p);
                }
            }
        }
    }

    fn look(&self, l: &Value, t: f64) -> Look {
        let v = |k: &str| value(l, k, t);
        let src = l["src"].as_str().unwrap_or("");
        let text = src == "text";
        let c = src.strip_prefix("color:").map(|c| text::color(c, [0, 0, 0, 255])).unwrap_or([0; 4]);
        let matrix = src.strip_prefix("file:").and_then(|n| self.media[n]["matrix"].as_f64()).unwrap_or(709.0);
        Look { x: v("x"), y: v("y"), scale: v("scale").max(0.0), rot: v("rot"), hue: v("hue"), opacity: opacity(l, t), bright: v("bright").max(0.0),
               contrast: v("contrast").max(0.0), sat: v("sat").max(0.0),
               fit: if text { "orig".into() } else if src.starts_with("color:") { "stretch".into() } else { l["fit"].as_str().unwrap_or("").into() },
               crop: crop(l), blend: BLENDS.iter().position(|b| l["blend"] == *b).unwrap_or(0), matrix, fill: c.map(|x| x as f32 / 255.0) }
    }

    fn paint(&mut self, t: f64) {
        let mut order: Vec<(i64, u64, &Clip)> = self.clips.iter().map(|(k, c)| (c.layer["z"].as_i64().unwrap_or(0), *k, c)).collect();
        order.sort_by_key(|o| (o.0, o.1));
        let mut enc = self.gpu.device.create_command_encoder(&Default::default());
        for s in &self.stages {
            let test = self.test.as_ref().filter(|x| x.is_empty() || **x == s.id).and_then(|_| self.tests.get(&s.id));
            let list: Vec<(&Picture, Look)> = match test {
                Some(p) => vec![(p, self.look(&json!({}), t))],
                None => order.iter().filter(|o| o.2.layer["stage"] == s.id.as_str()).filter_map(|o| {
                    let look = self.look(&o.2.layer, t);
                    (look.opacity > 0.0).then_some((o.2.pic.as_ref()?, look))
                }).collect(),
            };
            self.gpu.paint(&mut enc, s, &list);
        }
        self.gpu.queue.submit([enc.finish()]);
    }

    /// Meldung an den Server; `errs`: Ausgang → Fehler
    pub fn status(&self, fps: f64, errs: &HashMap<String, String>) -> Value {
        let outs: serde_json::Map<String, Value> = self.outs.iter().map(|o| (o.id.clone(), json!(errs.get(&o.id).map(String::as_str).unwrap_or("ok")))).collect();
        let (left, err) = self.files.state();
        json!({"outputs": outs, "fps": (fps * 10.0).round() / 10.0, "late": self.late, "layers": self.clips.len(), "loading": left, "err": err})
    }
}
