//! Fernbedienung für das Behringer WING (OSC über UDP, Port 2223): Werte lesen, setzen und nachprüfen.
//!
//! Das Pult bestätigt gesetzte Werte nicht, und UDP darf Pakete verlieren. Darum wird jeder Wert nach dem Setzen gelesen,
//! bei Abweichung bis zu dreimal neu geschickt, und am Ende zählt, was wirklich im Pult steht (Vorverstärker z. B. rasten in
//! Stufen). Alles läuft nacheinander; der Wirt ruft `poll` in jedem Takt und holt fertige Aufträge mit `take` ab.

use stagecore::osc::{self, Arg};
use stagecore::show::Val;
use std::collections::{HashMap, VecDeque};
use std::net::UdpSocket;

const WAIT: f64 = 0.15;
const TRIES: u32 = 4;

#[derive(Clone, Debug, PartialEq)]
pub enum Ask {
    Get(String),
    /// alle Werte eines Knotens in der Schreibweise des Pults („on=0,mdl=STD,…“)
    Dump(String),
    Set(String, Val),
    /// mehrere Werte eines Knotens, wie `Dump` sie liefert
    Node(String, String),
}

impl Ask {
    fn addr(&self) -> &str {
        match self {
            Ask::Get(a) | Ask::Dump(a) | Ask::Set(a, _) | Ask::Node(a, _) => a,
        }
    }
}

/// Antworten je Adresse, oder warum es nicht ging
pub type Answer = Result<HashMap<String, Val>, String>;

struct Job {
    id: u64,
    todo: VecDeque<Ask>,
    got: HashMap<String, Val>,
}

pub struct Wing {
    host: String,
    sock: Option<UdpSocket>,
    jobs: VecDeque<Job>,
    done: HashMap<u64, Answer>,
    next: u64,
    /// laufende Frage: wann geschickt, wie oft
    sent: Option<(f64, u32)>,
    seen: f64,
    t_ping: f64,
    pub info: String,
}

/// `f32`-Werte und Stufen des Pults nicht für Abweichungen halten
fn same(a: &Val, b: &Val) -> bool {
    match (num(a), num(b)) {
        (Some(x), Some(y)) => (x - y).abs() <= 0.02 + y.abs() * 0.02,
        _ => matches!((a, b), (Val::S(x), Val::S(y)) if x == y),
    }
}

pub fn num(v: &Val) -> Option<f64> {
    match v {
        Val::F(x) => Some(*x),
        Val::I(i) => Some(*i as f64),
        Val::S(s) => s.trim().parse().ok(),
    }
}

impl Wing {
    pub fn new(host: &str) -> Wing {
        let mut w = Wing { host: String::new(), sock: None, jobs: VecDeque::new(), done: HashMap::new(), next: 0, sent: None,
                           seen: f64::NEG_INFINITY, t_ping: 0.0, info: String::new() };
        w.connect(host);
        w
    }

    /// `host[:port]`; leer = kein Pult
    pub fn connect(&mut self, host: &str) {
        if host == self.host {
            return;
        }
        self.host = host.to_string();
        self.seen = f64::NEG_INFINITY;
        self.t_ping = 0.0;
        self.info.clear();
        for j in self.jobs.drain(..) {
            self.done.insert(j.id, Err("Pult wurde gewechselt".into()));
        }
        self.sent = None;
        self.sock = None;
        if host.is_empty() {
            return;
        }
        let to = if host.contains(':') { host.to_string() } else { format!("{host}:2223") };
        self.sock = UdpSocket::bind("0.0.0.0:0").and_then(|s| {
            s.connect(&to)?;
            s.set_nonblocking(true)?;
            Ok(s)
        }).ok();
    }

    pub fn up(&self, now: f64) -> bool {
        now - self.seen < 7.0
    }

    pub fn ask(&mut self, todo: Vec<Ask>) -> u64 {
        self.next += 1;
        self.jobs.push_back(Job { id: self.next, todo: todo.into(), got: HashMap::new() });
        self.next
    }

    /// fertiger Auftrag
    pub fn take(&mut self, id: u64) -> Option<Answer> {
        self.done.remove(&id)
    }

    fn send(&self, m: &[u8]) {
        if let Some(s) = &self.sock {
            s.send(m).ok();
        }
    }

    fn send_ask(&self, a: &Ask) {
        let arg = |v: &Val| match v {
            Val::I(i) => osc::msg(a.addr(), &[Arg::I(*i as i32)]),
            Val::F(x) => osc::msg(a.addr(), &[Arg::F(*x as f32)]),
            Val::S(s) => osc::msg(a.addr(), &[Arg::S(s)]),
        };
        match a {
            Ask::Get(p) => self.send(&osc::msg(p, &[])),
            Ask::Dump(p) => self.send(&osc::msg(p, &[Arg::S("*")])),
            Ask::Node(p, t) => self.send(&osc::msg(p, &[Arg::S(t)])),
            Ask::Set(p, v) => {
                self.send(&arg(v));
                self.send(&osc::msg(p, &[]));
            }
        }
    }

    pub fn poll(&mut self, now: f64) {
        let mut buf = [0u8; 65536];
        while let Some(Ok(n)) = self.sock.as_ref().map(|s| s.recv(&mut buf)) {
            let Some((addr, args)) = osc::decode(&buf[..n]) else { continue };
            self.seen = now;
            // Zahlen kommen dreifach (Text, 0…1, Wert): der letzte ist der Wert
            let Some(v) = args.last().cloned() else { continue };
            if addr == "/?" {
                if let Val::S(s) = &v {
                    self.info = s.clone();
                }
                continue;
            }
            self.reply(addr.trim_end_matches('*'), v, now);
        }
        // nächste Frage, oder die laufende noch einmal
        while let Some(j) = self.jobs.front_mut() {
            let Some(a) = j.todo.front().cloned() else {
                let j = self.jobs.pop_front().unwrap();
                self.done.insert(j.id, Ok(j.got));
                continue;
            };
            match self.sent {
                Some((t, _)) if now - t < WAIT => return,
                Some((_, n)) if n >= TRIES => {
                    let j = self.jobs.pop_front().unwrap();
                    self.sent = None;
                    let why = if self.up(now) { format!("Pult kennt {} nicht", a.addr()) } else { "Pult antwortet nicht".into() };
                    self.done.insert(j.id, Err(why));
                }
                was => {
                    self.send_ask(&a);
                    self.sent = Some((now, was.map_or(1, |s| s.1 + 1)));
                    return;
                }
            }
        }
        if now >= self.t_ping {
            self.t_ping = now + 2.0;
            self.send(&osc::msg("/?", &[]));
        }
    }

    fn reply(&mut self, addr: &str, v: Val, now: f64) {
        let Some(j) = self.jobs.front_mut() else { return };
        let (Some(a), Some((_, n))) = (j.todo.front(), self.sent) else { return };
        if a.addr() != addr {
            return;
        }
        if let Ask::Set(_, want) = a {
            // noch nicht übernommen: gleich noch einmal, beim letzten Mal gilt der Wert des Pults
            if !same(&v, want) && n < 3 {
                self.sent = Some((now - WAIT + 0.03, n));
                return;
            }
        }
        j.got.insert(addr.to_string(), v);
        j.todo.pop_front();
        self.sent = None;
    }
}

#[cfg(test)]
pub mod fake {
    //! Nachbau des Pults für Tests: merkt sich Werte, rundet Vorverstärker auf 2,5 dB, verliert auf Wunsch Pakete
    use super::*;
    use std::sync::{Arc, Mutex};

    pub type Mem = Arc<Mutex<HashMap<String, Val>>>;

    pub fn start(vals: &[(&str, Val)], lose: u32) -> (String, Mem) {
        let s = UdpSocket::bind("127.0.0.1:0").unwrap();
        let at = s.local_addr().unwrap().to_string();
        let mem: Mem = Arc::new(Mutex::new(vals.iter().map(|(k, v)| (k.to_string(), v.clone())).collect()));
        let m = mem.clone();
        std::thread::spawn(move || {
            let mut buf = [0u8; 4096];
            let mut k = 0;
            while let Ok((n, from)) = s.recv_from(&mut buf) {
                k += 1;
                if lose > 0 && k % lose == 0 {
                    continue;
                }
                let Some((addr, args)) = osc::decode(&buf[..n]) else { continue };
                let mut m = m.lock().unwrap();
                let out = match args.first() {
                    _ if addr == "/?" => osc::msg("/?", &[Arg::S("WING,1.0,Test")]),
                    None => match m.get(&addr) {
                        Some(Val::S(t)) => osc::msg(&addr, &[Arg::S(t)]),
                        Some(v) => osc::msg(&addr, &[Arg::S("x"), Arg::F(0.5), Arg::F(num(v).unwrap() as f32)]),
                        None => continue,
                    },
                    Some(Val::S(t)) if t == "*" => osc::msg(&addr, &[Arg::S(&format!("on=0,node={addr}"))]),
                    Some(Val::S(t)) if t.contains('=') => {
                        m.insert(addr.clone(), Val::S(t.clone()));
                        osc::msg(&format!("{addr}*"), &[Arg::S("OK")])
                    }
                    Some(v) => {
                        let v = if addr.ends_with("/g") { Val::F((num(v).unwrap() / 2.5).round() * 2.5) } else { v.clone() };
                        m.insert(addr, v);
                        continue;
                    }
                };
                s.send_to(&out, from).ok();
            }
        });
        (at, mem)
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::time::{Duration, Instant};

    fn run(w: &mut Wing, todo: Vec<Ask>) -> Answer {
        let id = w.ask(todo);
        let t0 = Instant::now();
        loop {
            w.poll(t0.elapsed().as_secs_f64());
            if let Some(a) = w.take(id) {
                return a;
            }
            assert!(t0.elapsed() < Duration::from_secs(8), "kommt nicht zum Ende");
            std::thread::sleep(Duration::from_millis(1));
        }
    }

    #[test]
    fn setzen_lesen_und_verlorene_pakete() {
        let (at, mem) = fake::start(&[("/io/in/LCL/3/g", Val::F(20.0)), ("/ch/3/eq/mdl", Val::S("SOUL".into()))], 3);
        let mut w = Wing::new(&at);
        let a = run(&mut w, vec![Ask::Get("/io/in/LCL/3/g".into()), Ask::Set("/io/in/LCL/3/g".into(), Val::F(31.0)),
                                 Ask::Set("/ch/3/eq/mdl".into(), Val::S("STD".into())), Ask::Dump("/ch/3/dyn".into()),
                                 Ask::Node("/ch/3/gate".into(), "on=1,thr=-40".into())]).unwrap();
        assert_eq!(a["/io/in/LCL/3/g"], Val::F(30.0), "es zählt, was im Pult steht");
        assert_eq!(a["/ch/3/eq/mdl"], Val::S("STD".into()));
        assert_eq!(a["/ch/3/dyn"], Val::S("on=0,node=/ch/3/dyn".into()));
        assert_eq!(mem.lock().unwrap()["/ch/3/gate"], Val::S("on=1,thr=-40".into()));
        assert!(run(&mut w, vec![Ask::Get("/ch/99/mute".into())]).unwrap_err().contains("kennt"));
    }

    #[test]
    fn kein_pult() {
        let mut w = Wing::new("127.0.0.1:9");
        assert_eq!(run(&mut w, vec![Ask::Get("/ch/1/mute".into())]), Err("Pult antwortet nicht".into()));
        assert!(!w.up(1.0));
    }
}
