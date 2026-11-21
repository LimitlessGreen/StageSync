//! Steuergraph und Timeline, portiert aus `engine/control.scd`.
//!
//! Knoten rechnen 30-mal pro Sekunde Werte (Zahl, Position, Auslöser) aus; Verbindungen zu Zielen außerhalb des
//! Graphen („obj:<id>“, „room“, „master“) gibt `tick` als Liste zurück, die Klang-Ebene setzt sie um.
//! Die Timeline ist eine Endlosschleife der Länge `len`; angehalten steht auch der Graph (dt = 0).
//!
//! Dokument (JSON, `/graph/set` oder Szenen-Datei unter "graph"):
//!   {"len": 60, "nodes": [{"id": "n1", "type": "path", "p": {...}}],
//!    "links": [{"from": ["n1", "pos"], "to": ["obj:moewen1", "pos"]}], "ui": {...}}
//! Ton-Verbindungen ("snd", Sidechain "sc") gehören zum Ton-Graphen und werden hier übergangen.

use crate::stage::P;
use serde_json::{json, Value};
use std::collections::HashMap;
use std::f64::consts::PI;

/// Wert auf einem Anschluss
#[derive(Clone, Copy, Debug, PartialEq)]
pub enum V {
    N(f64),
    P(P),
    B(bool),
}

impl V {
    fn num(self) -> Option<f64> {
        match self {
            V::N(x) => Some(x),
            _ => None,
        }
    }
    fn pt(self) -> Option<P> {
        match self {
            V::P(p) => Some(p),
            _ => None,
        }
    }
}

/// Zustand eines Knotens zwischen den Takten
#[derive(Default, Clone)]
struct St {
    ph: f64,
    wait: f64,
    a: Option<f64>,
    b: Option<f64>,
    cur: Option<f64>,
    to: Option<f64>,
    rate: Option<f64>,
    pa: Option<P>,
    pb: Option<P>,
    pcur: Option<P>,
    pto: Option<P>,
    path: Option<PathBuf>,
}

#[derive(Clone)]
struct PathBuf {
    pts: Vec<P>,
    cum: Vec<f64>,
    total: f64,
}

struct Node {
    ty: String,
    p: serde_json::Map<String, Value>,
    /// Eingang → (Quellknoten, Ausgang)
    ins: HashMap<String, (String, String)>,
    st: St,
    out: HashMap<&'static str, V>,
}

/// Verbindung zu einem Ziel außerhalb des Graphen
struct Target {
    from: String,
    out: String,
    to: String,
    input: String,
}

/// Ton-Knoten (engine/audiograph.scd): Regler mit Vorgabe – gleiche Namen wie in ui/js/nodes.js
pub const AG_KEYS: [(&str, &[(&str, f64)]); 5] = [
    ("verb", &[("t60", 2.0), ("size", 1.0), ("damp", 6000.0), ("pre", 0.02), ("mix", 1.0)]),
    ("echo", &[("time", 0.35), ("fb", 0.4), ("damp", 5000.0), ("mix", 0.5), ("spread", 0.5)]),
    ("filter", &[("gain", 0.0), ("lpf", 20000.0), ("hpf", 20.0)]),
    ("fxchain", &[]),
    // Plugin-Knoten: ein VST3-Plugin; freigegebene Regler kommen über Eingänge „fx.p.<nr>“
    ("vst", &[("mix", 1.0), ("bypass", 0.0)]),
];

/// Gruppen-Fader im Mischer: „Filter / Pegel“ trägt `p.trim` (dB, kommt zum Pegel dazu, auch wenn der Pegel
/// verbunden ist) und `p.mute` (stumm = −90 dB, die Untergrenze von `agFilter`).
pub fn group_gain(gain: f64, p: &serde_json::Map<String, Value>) -> f64 {
    if truthy(p.get("mute"), false) {
        return -90.0;
    }
    (gain + p.get("trim").and_then(jnum).unwrap_or(0.0)).clamp(-90.0, 24.0)
}

pub fn ag_keys(ty: &str) -> Option<&'static [(&'static str, f64)]> {
    AG_KEYS.iter().find(|k| k.0 == ty).map(|k| k.1)
}

pub struct Graph {
    pub len: f64,
    pub t: f64,
    pub playing: bool,
    doc: Value,
    pub tag: String,
    /// Dokument oder Timeline-Länge geändert (für die Bedienplätze)
    pub dirty: bool,
    nodes: HashMap<String, Node>,
    order: Vec<String>,
    targets: Vec<Target>,
    rng: u64,
}

fn empty_doc(len: f64) -> Value {
    json!({"len": len, "nodes": [], "links": []})
}

/// Zahl aus JSON; Zeichenketten wie im alten Pult (parseJSON lieferte Zahlen als Text) werden umgewandelt.
fn jnum(v: &Value) -> Option<f64> {
    match v {
        Value::Number(n) => n.as_f64(),
        Value::String(s) => s.parse().ok(),
        _ => None,
    }
}

fn jval(v: &Value) -> Option<V> {
    match v {
        Value::Bool(b) => Some(V::B(*b)),
        _ => jnum(v).map(V::N),
    }
}

fn truthy(v: Option<&Value>, def: bool) -> bool {
    match v {
        None | Some(Value::Null) => def,
        Some(Value::Bool(b)) => *b,
        Some(Value::String(s)) => s == "true",
        Some(x) => jnum(x).map(|n| n != 0.0).unwrap_or(def),
    }
}

/// Modulo wie in SuperCollider (Ergebnis hat das Vorzeichen des Teilers)
fn fmod(a: f64, b: f64) -> f64 {
    a - b * libm::floor(a / b)
}

fn path_build(pts: &[P], closed: bool, smooth: bool) -> PathBuf {
    let n = pts.len();
    if n < 2 {
        return PathBuf { pts: pts.to_vec(), cum: vec![0.0], total: 0.0 };
    }
    let at = |i: i64| -> P {
        if closed {
            pts[i.rem_euclid(n as i64) as usize]
        } else {
            pts[i.clamp(0, n as i64 - 1) as usize]
        }
    };
    let segs = if closed { n } else { n - 1 };
    let mut out = Vec::new();
    for i in 0..segs as i64 {
        if smooth {
            let (p0, p1, p2, p3) = (at(i - 1), at(i), at(i + 1), at(i + 2));
            for k in 0..12 {
                // Catmull-Rom
                let t = k as f64 / 12.0;
                let (t2, t3) = (t * t, t * t * t);
                let q = p1.mul(2.0)
                    .add(p2.sub(p0).mul(t))
                    .add(p0.mul(2.0).sub(p1.mul(5.0)).add(p2.mul(4.0)).sub(p3).mul(t2))
                    .add(p3.sub(p0).add(p1.sub(p2).mul(3.0)).mul(t3));
                out.push(q.mul(0.5));
            }
        } else {
            out.push(pts[i as usize]);
        }
    }
    out.push(if closed { pts[0] } else { pts[n - 1] });
    let mut cum = vec![0.0];
    for i in 0..out.len() - 1 {
        let c = cum[i] + out[i + 1].sub(out[i]).rho();
        cum.push(c);
    }
    let total = *cum.last().unwrap();
    PathBuf { pts: out, cum, total }
}

fn path_at(pb: &PathBuf, u: f64) -> P {
    if pb.pts.len() < 2 || pb.total <= 0.0 {
        return pb.pts.first().copied().unwrap_or(P::new(0.0, 0.0));
    }
    let d = u.clamp(0.0, 1.0) * pb.total;
    let last = pb.cum.len() - 1;
    let i = pb.cum.iter().position(|c| *c > d).unwrap_or(last).clamp(1, last);
    let (a, b) = (pb.pts[i - 1], pb.pts[i]);
    a.add(b.sub(a).mul((d - pb.cum[i - 1]) / (pb.cum[i] - pb.cum[i - 1]).max(1e-9)))
}

/// Griff eines Kurvenpunkts (`[dt, dv]` relativ zum Punkt) an Stelle `at` (3 = aus, 4 = ein), sonst `def`
fn handle(e: &[Value], at: usize, def: (f64, f64)) -> (f64, f64) {
    match e.get(at).and_then(Value::as_array) {
        Some(h) if h.len() >= 2 => (h[0].as_f64().unwrap_or(def.0), h[1].as_f64().unwrap_or(def.1)),
        _ => def,
    }
}

/// Bézier-Abschnitt von (ta, va) nach (tb, vb) mit Griffen p1/p2 (absolut), Wert an der Zeit tt.
/// Griffzeiten werden in den Abschnitt geklemmt; u per Halbierung (40 Schritte, wie in App und Browser).
fn bez_eval(ta: f64, va: f64, p1: (f64, f64), p2: (f64, f64), tb: f64, vb: f64, tt: f64) -> f64 {
    let (x1, x2) = (p1.0.clamp(ta, tb), p2.0.clamp(ta, tb));
    let cub = |a: f64, b: f64, c: f64, d: f64, u: f64| {
        let m = 1.0 - u;
        m * m * m * a + 3.0 * m * m * u * b + 3.0 * m * u * u * c + u * u * u * d
    };
    let (mut lo, mut hi) = (0.0, 1.0);
    for _ in 0..40 {
        let mid = 0.5 * (lo + hi);
        if cub(ta, x1, x2, tb, mid) < tt { lo = mid } else { hi = mid }
    }
    cub(va, p1.1, p2.1, vb, 0.5 * (lo + hi))
}

fn curve_eval(keys: &[Value], tt: f64, len: f64, wrap: bool) -> f64 {
    let k = |i: usize| -> (f64, f64, String) {
        let e = keys[i].as_array().cloned().unwrap_or_default();
        (
            e.first().and_then(jnum).unwrap_or(0.0),
            e.get(1).and_then(jnum).unwrap_or(0.0),
            e.get(2).and_then(Value::as_str).unwrap_or("lin").to_string(),
        )
    };
    let raw = |i: usize| keys[i].as_array().cloned().unwrap_or_default();
    let n = keys.len();
    if n == 0 {
        return 0.0;
    }
    if n == 1 {
        return k(0).1;
    }
    let idx = (0..n).find(|i| k(*i).0 > tt);
    let (ia, ib) = match idx {
        None | Some(0) => (n - 1, 0),
        Some(i) => (i - 1, i),
    };
    let (a, b, ta, tb, edge) = match idx {
        None => {
            let (a, b) = (k(n - 1), k(0));
            let (ta, tb) = (a.0, b.0 + len);
            (a, b, ta, tb, true)
        }
        Some(0) => {
            let (a, b) = (k(n - 1), k(0));
            let (ta, tb) = (a.0 - len, b.0);
            (a, b, ta, tb, true)
        }
        Some(i) => {
            let (a, b) = (k(i - 1), k(i));
            let (ta, tb) = (a.0, b.0);
            (a, b, ta, tb, false)
        }
    };
    if edge && !wrap {
        return if idx.is_none() { a.1 } else { b.1 };
    }
    let f = ((tt - ta) / (tb - ta).max(1e-6)).clamp(0.0, 1.0);
    match a.2.as_str() {
        "hold" => a.1,
        "smooth" => a.1 + (b.1 - a.1) * (0.5 - 0.5 * libm::cos(PI * f)),
        "bez" => {
            let third = (tb - ta) / 3.0;
            let o = handle(&raw(ia), 3, (third, 0.0));
            let i = handle(&raw(ib), 4, (-third, 0.0));
            bez_eval(ta, a.1, (ta + o.0, a.1 + o.1), (tb + i.0, b.1 + i.1), tb, b.1, tt)
        }
        _ => a.1 + (b.1 - a.1) * f,
    }
}

impl Graph {
    pub fn new(seed: u64) -> Graph {
        Graph {
            len: 60.0,
            t: 0.0,
            playing: true,
            doc: empty_doc(60.0),
            tag: String::new(),
            dirty: false,
            nodes: HashMap::new(),
            order: Vec::new(),
            targets: Vec::new(),
            rng: seed.wrapping_mul(0xD1B54A32D192ED03) | 1,
        }
    }

    fn rand(&mut self) -> f64 {
        let mut x = self.rng;
        x ^= x << 13;
        x ^= x >> 7;
        x ^= x << 17;
        self.rng = x;
        (x >> 11) as f64 / (1u64 << 53) as f64
    }

    fn rrand(&mut self, lo: f64, hi: f64) -> f64 {
        lo + (hi - lo) * self.rand()
    }

    pub fn doc(&self) -> &Value {
        &self.doc
    }

    pub fn is_empty(&self) -> bool {
        self.nodes.is_empty()
    }

    pub fn set_len(&mut self, sec: f64) {
        self.len = sec.clamp(2.0, 3600.0);
        self.t = fmod(self.t, self.len);
        self.doc["len"] = json!(self.len);
        self.dirty = true;
    }

    pub fn seek(&mut self, t: f64) {
        self.t = t.clamp(0.0, self.len);
    }

    /// Neues Dokument; Knoten mit gleicher Kennung und gleichem Typ behalten ihren Zustand.
    pub fn set(&mut self, doc: Option<Value>, tag: &str) {
        let mut doc = match doc {
            Some(d) if d.is_object() => d,
            _ => empty_doc(self.len),
        };
        let mut old = std::mem::take(&mut self.nodes);
        let mut nodes = HashMap::new();
        for d in doc["nodes"].as_array().cloned().unwrap_or_default() {
            let id = match &d["id"] {
                Value::String(s) => s.clone(),
                Value::Null => continue,
                x => x.to_string(),
            };
            let ty = d["type"].as_str().unwrap_or("").to_string();
            let p = d["p"].as_object().cloned().unwrap_or_default();
            let (mut st, out) = match old.remove(&id) {
                Some(n) if n.ty == ty => (n.st, n.out),
                _ => (St::default(), HashMap::new()),
            };
            st.path = None; // Stützpunkte können sich geändert haben
            nodes.insert(id, Node { ty, p, ins: HashMap::new(), st, out });
        }
        let mut targets = Vec::new();
        for l in doc["links"].as_array().cloned().unwrap_or_default() {
            let s = |v: &Value| v.as_str().map(String::from).unwrap_or_else(|| v.to_string());
            let (fnode, fout, tnode, tin) = (s(&l["from"][0]), s(&l["from"][1]), s(&l["to"][0]), s(&l["to"][1]));
            if !nodes.contains_key(&fnode) || tin == "snd" || tin == "sc" {
                continue;
            }
            match nodes.get_mut(&tnode) {
                Some(t) => {
                    t.ins.insert(tin, (fnode, fout));
                }
                None => targets.push(Target { from: fnode, out: fout, to: tnode, input: tin }),
            }
        }
        // Reihenfolge: Quellen vor ihren Abnehmern, sonst nach Kennung (Kreise brechen am ersten Besuch ab)
        let mut ids: Vec<String> = nodes.keys().cloned().collect();
        ids.sort();
        let mut seen = std::collections::HashSet::new();
        let mut order = Vec::new();
        fn visit(id: &str, nodes: &HashMap<String, Node>, seen: &mut std::collections::HashSet<String>,
                 order: &mut Vec<String>) {
            if !seen.insert(id.to_string()) {
                return;
            }
            let mut srcs: Vec<&String> = nodes[id].ins.values().map(|s| &s.0).collect();
            srcs.sort();
            for s in srcs {
                visit(s, nodes, seen, order);
            }
            order.push(id.to_string());
        }
        for id in &ids {
            visit(id, &nodes, &mut seen, &mut order);
        }
        if let Some(l) = jnum(&doc["len"]) {
            self.len = l.clamp(2.0, 3600.0);
            self.t = fmod(self.t, self.len);
        }
        doc["len"] = json!(self.len);
        self.nodes = nodes;
        self.order = order;
        self.targets = targets;
        self.doc = doc;
        self.tag = tag.to_string();
        self.dirty = true;
    }

    /// Ein Takt: Timeline vorrücken, alle Knoten rechnen, Werte für Ziele außerhalb zurückgeben.
    /// `obj_pos` liefert die aktuelle Position eines Objekts (für „follow“).
    pub fn tick(&mut self, mut dt: f64, obj_pos: &dyn Fn(&str) -> Option<P>) -> Vec<(String, String, V)> {
        if self.playing {
            self.t = fmod(self.t + dt, self.len);
        } else {
            dt = 0.0;
        }
        let (t, len) = (self.t, self.len);
        let mut ag = Vec::new();
        for i in 0..self.order.len() {
            let id = self.order[i].clone();
            let mut n = self.nodes.remove(&id).unwrap();
            if let Some(keys) = ag_keys(&n.ty) {
                // Ton-Knoten: Regler als Ziel „ag:<id>“; Plugin-Regler der Effektkette über Eingänge „fx.<fid>.<nr>“
                for (k, def) in keys {
                    let mut x = self.inum(&n, k, *def);
                    if n.ty == "filter" && *k == "gain" {
                        x = group_gain(x, &n.p);
                    }
                    ag.push((format!("ag:{id}"), k.to_string(), V::N(x)));
                }
                let mut fx: Vec<&String> = n.ins.keys().filter(|k| k.starts_with("fx.")).collect();
                fx.sort();
                for k in fx {
                    if let Some(v) = self.inp(&n, k).and_then(V::num) {
                        ag.push((format!("ag:{id}"), k.clone(), V::N(v.clamp(0.0, 1.0))));
                    }
                }
            }
            let out = self.eval(&mut n, t, dt, len, obj_pos);
            if let Some(o) = out {
                n.out = o;
            }
            self.nodes.insert(id, n);
        }
        let mut res: Vec<(String, String, V)> = self.targets
            .iter()
            .filter_map(|l| {
                self.nodes[&l.from].out.get(l.out.as_str()).map(|v| (l.to.clone(), l.input.clone(), *v))
            })
            .collect();
        res.extend(ag);
        res
    }

    /// Eingang: Wert vom verbundenen Knoten, sonst der Parameter des Knotens
    fn inp(&self, n: &Node, k: &str) -> Option<V> {
        match n.ins.get(k) {
            Some((src, o)) => self.nodes.get(src).and_then(|s| s.out.get(o.as_str()).copied()),
            None => n.p.get(k).and_then(jval),
        }
    }
    fn inum(&self, n: &Node, k: &str, def: f64) -> f64 {
        self.inp(n, k).and_then(V::num).unwrap_or(def)
    }
    fn ipt(&self, n: &Node, k: &str) -> Option<P> {
        self.inp(n, k).and_then(V::pt)
    }
    fn itrig(&self, n: &Node) -> bool {
        self.inp(n, "trig") == Some(V::B(true))
    }
    fn pnum(n: &Node, k: &str, def: f64) -> f64 {
        n.p.get(k).and_then(jnum).unwrap_or(def)
    }
    fn pstr<'a>(n: &'a Node, k: &str, def: &'a str) -> &'a str {
        n.p.get(k).and_then(Value::as_str).unwrap_or(def)
    }
    fn center(&self, n: &Node) -> P {
        self.ipt(n, "center").unwrap_or(P::new(Self::pnum(n, "cx", 0.0), Self::pnum(n, "cy", 0.0)))
    }

    /// true, wenn die (unregelmäßige) Wartezeit abgelaufen ist
    fn timer(&mut self, st: &mut St, dt: f64, interval: f64, jitter: f64) -> bool {
        st.wait -= dt;
        if st.wait <= 0.0 {
            let r = self.rrand(-1.0, 1.0);
            st.wait = (interval * (1.0 + jitter.clamp(0.0, 1.0) * r)).max(0.05);
            true
        } else {
            false
        }
    }

    /// zufälliger Punkt in der Fläche (Rechteck oder Ellipse) um c
    fn area(&mut self, n: &Node, c: P) -> P {
        let (w, h) = (Self::pnum(n, "w", 20.0) / 2.0, Self::pnum(n, "h", 20.0) / 2.0);
        if Self::pstr(n, "shape", "rect") == "circle" {
            let a = self.rrand(0.0, 2.0 * PI);
            let r = libm::sqrt(self.rand());
            c.add(P::new(r * w * libm::cos(a), r * h * libm::sin(a)))
        } else {
            let x = self.rrand(-w, w);
            let y = self.rrand(-h, h);
            c.add(P::new(x, y))
        }
    }

    fn eval(&mut self, n: &mut Node, t: f64, dt: f64, len: f64, obj_pos: &dyn Fn(&str) -> Option<P>)
            -> Option<HashMap<&'static str, V>> {
        let mut o = HashMap::new();
        let mut st = std::mem::take(&mut n.st);
        match n.ty.as_str() {
            "time" => {
                o.insert("t", V::N(t));
                o.insert("phase", V::N(t / len));
            }
            "num" => {
                o.insert("val", V::N(self.inum(n, "value", 0.0)));
            }
            "curve" => {
                let tt = if n.ins.contains_key("phase") { self.inum(n, "phase", 0.0).clamp(0.0, 1.0) * len } else { t };
                let keys = n.p.get("keys").and_then(Value::as_array).cloned().unwrap_or_default();
                o.insert("val", V::N(curve_eval(&keys, tt, len, truthy(n.p.get("wrap"), true))));
            }
            "lfo" => {
                let (lo, hi) = (self.inum(n, "min", 0.0), self.inum(n, "max", 1.0));
                st.ph = fmod(st.ph + dt / self.inum(n, "period", 10.0).max(0.05), 1.0);
                let ph = fmod(st.ph + Self::pnum(n, "phase", 0.0), 1.0);
                let u = match Self::pstr(n, "shape", "sine") {
                    "tri" => 1.0 - (ph * 2.0 - 1.0).abs(),
                    "saw" => ph,
                    "square" => if ph < 0.5 { 1.0 } else { 0.0 },
                    _ => 0.5 - 0.5 * libm::cos(2.0 * PI * ph),
                };
                o.insert("val", V::N(lo + (hi - lo) * u));
            }
            "noise" => {
                let (lo, hi) = (self.inum(n, "min", 0.0), self.inum(n, "max", 1.0));
                if st.a.is_none() {
                    st.a = Some(self.rand());
                }
                if st.b.is_none() {
                    st.b = Some(self.rand());
                }
                st.ph += dt / self.inum(n, "period", 5.0).max(0.05);
                if st.ph >= 1.0 {
                    st.ph = fmod(st.ph, 1.0);
                    st.a = st.b;
                    st.b = Some(self.rand());
                }
                let f = 0.5 - 0.5 * libm::cos(PI * st.ph);
                let (a, b) = (st.a.unwrap(), st.b.unwrap());
                o.insert("val", V::N(lo + (hi - lo) * (a + (b - a) * f)));
            }
            "rand" => {
                let (lo, hi, glide) = (self.inum(n, "min", 0.0), self.inum(n, "max", 1.0), self.inum(n, "glide", 0.0));
                let fire = if n.ins.contains_key("trig") {
                    self.itrig(n)
                } else {
                    let (iv, j) = (self.inum(n, "interval", 5.0), Self::pnum(n, "jitter", 0.3));
                    self.timer(&mut st, dt, iv, j)
                };
                if st.cur.is_none() {
                    st.cur = Some(self.rrand(lo, hi));
                }
                let mut to = st.to.unwrap_or(st.cur.unwrap());
                let mut cur = st.cur.unwrap();
                if fire {
                    to = self.rrand(lo, hi);
                    st.rate = Some((to - cur).abs() / glide.max(1e-3));
                }
                if glide <= 0.0 {
                    cur = to;
                } else {
                    let m = st.rate.unwrap_or(1e9) * dt;
                    cur += (to - cur).clamp(-m, m);
                }
                st.cur = Some(cur);
                st.to = Some(to);
                o.insert("val", V::N(cur));
                o.insert("trig", V::B(fire));
            }
            "clock" => {
                let (iv, j) = (self.inum(n, "interval", 5.0), Self::pnum(n, "jitter", 0.0));
                o.insert("trig", V::B(self.timer(&mut st, dt, iv, j)));
            }
            "math" => {
                let (a, b) = (self.inum(n, "a", 0.0), self.inum(n, "b", 0.0));
                let v = match Self::pstr(n, "op", "add") {
                    "sub" => a - b,
                    "mul" => a * b,
                    "div" => if b == 0.0 { 0.0 } else { a / b },
                    "min" => a.min(b),
                    "max" => a.max(b),
                    "pow" => libm::pow(a.abs(), b),
                    "mod" => if b == 0.0 { 0.0 } else { fmod(a, b) },
                    "gt" => if a > b { 1.0 } else { 0.0 },
                    _ => a + b,
                };
                o.insert("val", V::N(v));
            }
            "map" => {
                let (v, i0, i1) = (self.inum(n, "val", 0.0), self.inum(n, "inMin", 0.0), self.inum(n, "inMax", 1.0));
                let span = if (i1 - i0).abs() < 1e-9 { 1e-9 } else { i1 - i0 };
                let mut f = (v - i0) / span;
                if truthy(n.p.get("clamp"), true) {
                    f = f.clamp(0.0, 1.0);
                }
                let (o0, o1) = (self.inum(n, "outMin", 0.0), self.inum(n, "outMax", 1.0));
                o.insert("val", V::N(o0 + (o1 - o0) * f));
            }
            "xy" => {
                o.insert("pos", V::P(P::new(self.inum(n, "x", 0.0), self.inum(n, "y", 0.0))));
            }
            "split" => {
                let v = self.ipt(n, "pos").unwrap_or(P::new(0.0, 0.0));
                o.insert("x", V::N(v.x));
                o.insert("y", V::N(v.y));
            }
            "path" => {
                let mode = Self::pstr(n, "mode", "loop").to_string();
                if st.path.is_none() {
                    let pts: Vec<P> = n.p.get("pts").and_then(Value::as_array).map(|a| {
                        a.iter().map(|q| P::new(q[0].as_f64().or_else(|| jnum(&q[0])).unwrap_or(0.0),
                                                q[1].as_f64().or_else(|| jnum(&q[1])).unwrap_or(0.0))).collect()
                    }).unwrap_or_default();
                    st.path = Some(path_build(&pts, truthy(n.p.get("closed"), false), truthy(n.p.get("smooth"), true)));
                }
                let mut u = if n.ins.contains_key("phase") {
                    self.inum(n, "phase", 0.0)
                } else {
                    st.ph += dt / Self::pnum(n, "dur", 20.0).max(0.2);
                    st.ph = if mode == "once" { st.ph.min(1.0) } else { fmod(st.ph, if mode == "pingpong" { 2.0 } else { 1.0 }) };
                    st.ph
                };
                if mode == "pingpong" {
                    u = fmod(u, 2.0);
                    if u > 1.0 {
                        u = 2.0 - u;
                    }
                } else if mode != "once" && u > 1.0 {
                    u = fmod(u, 1.0);
                }
                o.insert("pos", V::P(path_at(st.path.as_ref().unwrap(), u)));
                o.insert("phase", V::N(u));
            }
            "orbit" => {
                let c = self.center(n);
                let dir = Self::pnum(n, "dir", 1.0);
                let sign = if dir > 0.0 { 1.0 } else if dir < 0.0 { -1.0 } else { 0.0 };
                st.ph = fmod(st.ph + dt / self.inum(n, "period", 20.0).max(0.2) * sign, 1.0);
                let a = 2.0 * PI * (st.ph + Self::pnum(n, "phase", 0.0));
                let (rx, ry) = (self.inum(n, "rx", 10.0), self.inum(n, "ry", 10.0));
                o.insert("pos", V::P(c.add(P::new(rx * libm::sin(a), -ry * libm::cos(a)))));
            }
            "randpos" => {
                let c = self.center(n);
                let glide = self.inum(n, "glide", 0.0);
                let fire = if n.ins.contains_key("trig") {
                    self.itrig(n)
                } else {
                    let (iv, j) = (self.inum(n, "interval", 8.0), Self::pnum(n, "jitter", 0.3));
                    self.timer(&mut st, dt, iv, j)
                };
                if st.pcur.is_none() {
                    st.pcur = Some(self.area(n, c));
                }
                let mut cur = st.pcur.unwrap();
                let mut to = st.pto.unwrap_or(cur);
                if fire {
                    to = self.area(n, c);
                    st.rate = Some(to.sub(cur).rho() / glide.max(1e-3));
                }
                if glide <= 0.0 {
                    cur = to;
                } else {
                    let d = to.sub(cur);
                    let step = st.rate.unwrap_or(1e9) * dt;
                    cur = if d.rho() <= step { to } else { cur.add(d.mul(step / d.rho())) };
                }
                st.pcur = Some(cur);
                st.pto = Some(to);
                o.insert("pos", V::P(cur));
                o.insert("trig", V::B(fire));
            }
            "wander" => {
                let c = self.center(n);
                let radius = self.inum(n, "radius", 10.0);
                let new = |g: &mut Graph| {
                    let a = g.rrand(0.0, 2.0 * PI);
                    let r = libm::sqrt(g.rand()) * radius;
                    P::new(r * libm::cos(a), r * libm::sin(a))
                };
                if st.pa.is_none() {
                    st.pa = Some(new(self));
                }
                if st.pb.is_none() {
                    st.pb = Some(new(self));
                }
                st.ph += dt / self.inum(n, "period", 8.0).max(0.2);
                if st.ph >= 1.0 {
                    st.ph = fmod(st.ph, 1.0);
                    st.pa = st.pb;
                    st.pb = Some(new(self));
                }
                let f = 0.5 - 0.5 * libm::cos(PI * st.ph);
                let (a, b) = (st.pa.unwrap(), st.pb.unwrap());
                o.insert("pos", V::P(c.add(a).add(b.sub(a).mul(f))));
            }
            "offset" => {
                let v = self.ipt(n, "pos").unwrap_or(P::new(0.0, 0.0));
                let r = self.inum(n, "rot", 0.0).to_radians();
                let s = self.inum(n, "scale", 1.0);
                let (cr, sr) = (libm::cos(r), libm::sin(r));
                let v = P::new(v.x * cr - v.y * sr, v.x * sr + v.y * cr);
                o.insert("pos", V::P(v.mul(s).add(P::new(self.inum(n, "dx", 0.0), self.inum(n, "dy", 0.0)))));
            }
            "follow" => {
                let lag = self.inum(n, "lag", 0.5);
                if let Some(p) = obj_pos(Self::pstr(n, "target", "")) {
                    st.pcur = Some(match st.pcur {
                        Some(c) if lag > 0.0 => c.add(p.sub(c).mul((dt / lag).min(1.0))),
                        _ => p,
                    });
                }
                if let Some(c) = st.pcur {
                    o.insert("pos", V::P(c));
                }
            }
            _ => {
                n.st = st;
                return None; // unbekannter Typ (z. B. Ton-Knoten): Ausgänge bleiben
            }
        }
        n.st = st;
        Some(o)
    }

    pub fn tl_json(&self) -> Value {
        json!({"t": (self.t * 100.0).round() / 100.0, "len": self.len, "playing": self.playing})
    }
}

#[cfg(test)]
mod bez_tests {
    use super::curve_eval;
    use serde_json::json;

    /// Bézier-Übergang: ohne Griffe flach wie „weich“ an den Enden, symmetrisch in der Mitte;
    /// Griffe ziehen die Kurve über das Ziel hinaus. Dieselben Zahlen prüfen App und Browser-Pult.
    #[test]
    fn bezier_wie_app() {
        let flat = json!([[0, 0, "bez"], [10, 1, "lin"]]);
        let f = flat.as_array().unwrap();
        assert!((curve_eval(f, 5.0, 20.0, false) - 0.5).abs() < 1e-9);
        assert!(curve_eval(f, 1.0, 20.0, false) < 0.05);
        let over = json!([[0, 0, "bez", [3, 2]], [10, 1, "lin", [1, 0], [-3, 0.5]]]);
        let o = over.as_array().unwrap();
        for (t, want) in [(2.5, 1.094973), (5.0, 1.4375), (8.0, 1.291405)] {
            let v = curve_eval(o, t, 20.0, false);
            assert!((v - want).abs() < 1e-4, "t={t}: {v}");
        }
        // über die Schleifengrenze: Griffe gelten relativ zum Punkt
        let wrap = json!([[2, 0, "lin"], [8, 1, "bez", [1, 0]]]);
        let w = wrap.as_array().unwrap();
        assert!((curve_eval(w, 1.0, 10.0, true) - 0.144194).abs() < 1e-5);
    }
}
