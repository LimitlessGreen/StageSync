//! Show-Ein-/Ausgänge, portiert aus `tools/showio.py`:
//!   Eingänge  OSC-Fernsteuerung (Port `oscIn` aus den Show-Einstellungen, QLab-Adressen → `Runner::on_osc`)
//!             MIDI: alle Eingänge für die Fader aus `config/midi.json`; der gewählte Eingang (`midiIn`, Teil des Namens)
//!             zusätzlich für die GO-Belegung (`midiMap`), Cue-Auslöser ("note 1 60", "cc 1 20", "pc 1 5"),
//!             MIDI Show Control (GO, STOP, ALL_OFF; `mscIn`) und MIDI-Timecode (`mtcIn`)
//!   Ausgänge  rohe MIDI-Bytes aus der Cue-Liste an den gewählten Ausgang (`midiOut`); OSC macht der Wirt selbst
//! MIDI-Anschlüsse werden alle 2 s neu gesucht, damit ein während der Show eingestecktes Gerät von selbst ankommt.

use midir::{Ignore, MidiInput, MidiInputConnection, MidiOutput, MidiOutputConnection};
use serde_json::{json, Value};
use std::collections::HashMap;
use std::net::UdpSocket;
use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::mpsc::{channel, Receiver, Sender};
use std::sync::Arc;
use std::thread;
use std::time::Duration;

const CLIENT: &str = "stageserver";
const MTC_FPS: [i64; 4] = [24, 25, 30, 30];
const MSC_NAME: [&str; 12] = ["", "go", "stop", "resume", "timed_go", "load", "set", "fire", "all_off", "restore",
                              "reset", "go_off"];

pub enum Ev {
    /// OSC-Adresse von der Fernsteuerung
    Osc(String),
    /// MIDI-Nachricht; `show`: kam vom gewählten Show-Eingang
    Midi { show: bool, bytes: Vec<u8> },
    /// Tracker-Position → Mikroport (Nummer, x, y)
    Psn(i64, f64, f64),
}

/// Was der Wirt mit einer MIDI-Nachricht tun soll
#[derive(Debug, PartialEq)]
pub enum Act {
    Fader(i64, i64),
    Remote(String, String),
    Trigger(String),
    Tc(i64, String),
}

pub struct ShowIo {
    tx: Sender<Ev>,
    pub rx: Receiver<Ev>,
    bind: String,
    osc_port: u16,
    osc_stop: Option<(Arc<AtomicBool>, thread::JoinHandle<()>)>,
    ins: Vec<(String, MidiInputConnection<()>, Arc<AtomicBool>)>,
    want_in: String,
    want_out: String,
    out: Option<(String, MidiOutputConnection)>,
    warned: (String, String),
    pub sent: u64,
    qf: [u8; 8],
}

fn own(name: &str) -> bool {
    name.contains(CLIENT)
}

/// MIDI-Anschlüsse dieses Rechners für das Pult (ohne die eigenen)
pub fn port_names() -> Value {
    let list = |names: Vec<String>| {
        let mut v: Vec<String> = names.into_iter().filter(|n| !own(n)).collect();
        v.sort();
        v.dedup();
        v
    };
    let ins = MidiInput::new(CLIENT).map(|m| m.ports().iter().filter_map(|p| m.port_name(p).ok()).collect()).unwrap_or_default();
    let outs = MidiOutput::new(CLIENT).map(|m| m.ports().iter().filter_map(|p| m.port_name(p).ok()).collect()).unwrap_or_default();
    json!({"in": list(ins), "out": list(outs)})
}

fn matches(name: &str, want: &str) -> bool {
    let w = want.trim().to_lowercase();
    !w.is_empty() && name.to_lowercase().contains(&w)
}

/// Gleichlautende Auslöser: Leerraum zusammenfassen, klein
fn norm(t: &str) -> String {
    t.split_whitespace().collect::<Vec<_>>().join(" ").to_lowercase()
}

impl ShowIo {
    /// `bind`: Adresse für die OSC-Fernsteuerung (127.0.0.1 nur dieser Rechner, sonst 0.0.0.0)
    pub fn new(bind: &str) -> ShowIo {
        let (tx, rx) = channel();
        ShowIo { tx, rx, bind: bind.into(), osc_port: 0, osc_stop: None, ins: Vec::new(), want_in: String::new(),
                 want_out: String::new(), out: None, warned: Default::default(), sent: 0, qf: [0; 8] }
    }

    pub fn sender(&self) -> Sender<Ev> {
        self.tx.clone()
    }

    /// Show-Einstellungen übernehmen (nach jedem Laden/Ändern der Show). Rückgabe: Meldungen (Stufe, Text)
    pub fn configure(&mut self, s: &Value) -> Vec<(&'static str, String)> {
        let mut log = Vec::new();
        let port = s["oscIn"].as_u64().or_else(|| s["oscIn"].as_str().and_then(|x| x.parse().ok())).unwrap_or(0) as u16;
        if port != self.osc_port {
            if let Some((stop, thread)) = self.osc_stop.take() {
                stop.store(true, Ordering::Relaxed);
                // Empfänger wecken und abwarten: sonst hält er den Port noch, wenn die nächste Show denselben will
                if let Ok(s) = UdpSocket::bind("127.0.0.1:0") {
                    s.send_to(&[], ("127.0.0.1", self.osc_port)).ok();
                }
                thread.join().ok();
            }
            self.osc_port = port;
            if let Err(e) = self.open_osc() {
                log.push(("err", e));
            }
        }
        let (win, wout) = (s["midiIn"].as_str().unwrap_or("").to_string(), s["midiOut"].as_str().unwrap_or("").to_string());
        if wout != self.want_out {
            self.out = None;
        }
        self.want_in = win;
        self.want_out = wout;
        log.extend(self.scan());
        log
    }

    /// OSC-Fernsteuerung öffnen (Port war belegt: beim nächsten Abgleich wieder versuchen)
    fn open_osc(&mut self) -> Result<(), String> {
        let port = self.osc_port;
        if port == 0 || self.osc_stop.is_some() {
            return Ok(());
        }
        let sock = UdpSocket::bind((self.bind.as_str(), port)).map_err(|e| format!("OSC-Fernsteuerung Port {port}: {e}"))?;
        let stop = Arc::new(AtomicBool::new(false));
        let tx = self.tx.clone();
        sock.set_read_timeout(Some(Duration::from_millis(200))).ok();
        let flag = stop.clone();
        let thread = thread::spawn(move || {
            let mut buf = [0u8; 4096];
            while !stop.load(Ordering::Relaxed) {
                if let Ok(n) = sock.recv(&mut buf) {
                    for m in stagecore::osc::unbundle(&buf[..n]) {
                        if let Some((addr, _)) = stagecore::osc::decode(m) {
                            tx.send(Ev::Osc(addr)).ok();
                        }
                    }
                }
            }
        });
        self.osc_stop = Some((flag, thread));
        Ok(())
    }

    /// Anschlüsse abgleichen: neue Eingänge öffnen, verschwundene schließen, Ausgang suchen
    pub fn scan(&mut self) -> Vec<(&'static str, String)> {
        let mut log = Vec::new();
        if self.osc_stop.is_none() && self.open_osc().is_ok() && self.osc_port != 0 {
            log.push(("info", format!("OSC-Fernsteuerung auf Port {}", self.osc_port)));
        }
        let names: Vec<String> = MidiInput::new(CLIENT)
            .map(|m| m.ports().iter().filter_map(|p| m.port_name(p).ok()).filter(|n| !own(n)).collect())
            .unwrap_or_default();
        self.ins.retain(|(n, _, _)| names.contains(n));
        for name in &names {
            if self.ins.iter().any(|(n, _, _)| n == name) {
                continue;
            }
            let Ok(mut mi) = MidiInput::new(CLIENT) else { break };
            mi.ignore(Ignore::ActiveSense);
            let Some(port) = mi.ports().into_iter().find(|p| mi.port_name(p).ok().as_ref() == Some(name)) else { continue };
            let flag = Arc::new(AtomicBool::new(false));
            let (tx, f) = (self.tx.clone(), flag.clone());
            match mi.connect(&port, "in", move |_, b, _| { tx.send(Ev::Midi { show: f.load(Ordering::Relaxed), bytes: b.to_vec() }).ok(); }, ()) {
                Ok(c) => self.ins.push((name.clone(), c, flag)),
                Err(e) => log.push(("warn", format!("MIDI-Eingang {name}: {e}"))),
            }
        }
        let mut found = false;
        for (n, _, f) in &self.ins {
            let on = matches(n, &self.want_in);
            found |= on;
            f.store(on, Ordering::Relaxed);
        }
        let w_in = if found || self.want_in.is_empty() { String::new() } else { self.want_in.clone() };
        if !w_in.is_empty() && w_in != self.warned.0 {
            log.push(("warn", format!("MIDI-Eingang „{w_in}“ nicht gefunden")));
        }
        self.warned.0 = w_in;
        // Ausgang
        if let Some((n, _)) = &self.out {
            let still = MidiOutput::new(CLIENT).map(|m| m.ports().iter().any(|p| m.port_name(p).ok().as_ref() == Some(n))).unwrap_or(false);
            if !still {
                log.push(("warn", format!("MIDI-Ausgang {n} ist weg")));
                self.out = None;
            }
        }
        if self.out.is_none() && !self.want_out.is_empty() {
            if let Ok(mo) = MidiOutput::new(CLIENT) {
                let hit = mo.ports().into_iter().find_map(|p| mo.port_name(&p).ok().filter(|n| !own(n) && matches(n, &self.want_out)).map(|n| (n, p)));
                match hit {
                    Some((n, p)) => match mo.connect(&p, "out") {
                        Ok(c) => {
                            log.push(("info", format!("MIDI-Ausgang: {n}")));
                            self.out = Some((n, c));
                            self.warned.1.clear();
                        }
                        Err(e) => log.push(("err", format!("MIDI-Ausgang {n}: {e}"))),
                    },
                    None if self.warned.1 != self.want_out => {
                        log.push(("warn", format!("MIDI-Ausgang „{}“ nicht gefunden", self.want_out)));
                        self.warned.1 = self.want_out.clone();
                    }
                    None => {}
                }
            }
        }
        log
    }

    pub fn send_midi(&mut self, bytes: &[u8]) -> bool {
        let ok = self.out.as_mut().is_some_and(|(_, c)| c.send(bytes).is_ok());
        if ok {
            self.sent += 1;
        }
        ok
    }

    pub fn status(&self) -> Value {
        json!({"midiOut": self.out.as_ref().map(|o| o.0.as_str()).unwrap_or(""), "sent": self.sent,
               "midiIn": self.ins.iter().filter(|i| i.2.load(Ordering::Relaxed)).map(|i| i.0.clone()).collect::<Vec<_>>()})
    }

    /// MIDI-Nachricht deuten (Einstellungen `s` der Show)
    pub fn parse(&mut self, show: bool, b: &[u8], s: &Value) -> Vec<Act> {
        let mut out = Vec::new();
        let Some(&st) = b.first() else { return out };
        let ch = (st & 0x0F) as i64 + 1;
        let d1 = b.get(1).copied().unwrap_or(0) as i64;
        let d2 = b.get(2).copied().unwrap_or(0) as i64;
        if st & 0xF0 == 0xB0 {
            out.push(Act::Fader(d1, d2)); // Fader hören auf jedem Eingang und jedem Kanal
        }
        if !show {
            return out;
        }
        let mtc_on = s["mtcIn"].as_bool().unwrap_or(false);
        let key = match st & 0xF0 {
            0x90 if d2 > 0 => Some(format!("note {ch} {d1}")),
            0xB0 if d2 > 0 => Some(format!("cc {ch} {d1}")),
            0xC0 => Some(format!("pc {ch} {d1}")),
            _ => None,
        };
        if st == 0xF0 {
            let d: Vec<u8> = b[1..].iter().copied().take_while(|x| *x != 0xF7).collect();
            if d.len() >= 8 && d[0] == 0x7F && d[2] == 0x01 && d[3] == 0x01 {
                if mtc_on {
                    out.push(self.tc(d[4] & 0x1F, d[5], d[6], d[7], (d[4] >> 5) & 3));
                }
            } else if d.len() >= 5 && d[0] == 0x7F && d[2] == 0x02 && s["mscIn"].as_bool().unwrap_or(true) {
                let cue = String::from_utf8_lossy(d[5..].split(|x| *x == 0).next().unwrap_or(&[])).to_string();
                let r = |w: &str, a: &str| Act::Remote(w.into(), a.into());
                match MSC_NAME.get(d[4] as usize).copied().unwrap_or("") {
                    "go" | "fire" | "timed_go" => out.push(if cue.is_empty() { r("go", "") } else { r("start", &cue) }),
                    "stop" => out.push(if cue.is_empty() { r("stop", "") } else { r("stopcue", &cue) }),
                    "all_off" => out.push(r("panic", "")),
                    _ => {}
                }
            }
            return out;
        }
        if st == 0xF1 {
            if mtc_on {
                let (ty, v) = ((d1 >> 4) as usize & 7, (d1 & 0x0F) as u8);
                self.qf[ty] = v;
                if ty == 7 {
                    let q = self.qf;
                    out.push(self.tc((q[7] & 1) << 4 | q[6], q[5] << 4 | q[4], q[3] << 4 | q[2], q[1] << 4 | q[0], (q[7] >> 1) & 3));
                }
            }
            return out;
        }
        if let Some(key) = key {
            let map: HashMap<String, String> = s["midiMap"].as_object().map(|m| {
                m.iter().filter_map(|(k, v)| v.as_str().filter(|x| !x.trim().is_empty()).map(|x| (norm(x), k.clone()))).collect()
            }).unwrap_or_default();
            if let Some(what) = map.get(&key) {
                out.push(Act::Remote(what.clone(), String::new()));
            }
            out.push(Act::Trigger(key));
        }
        out
    }

    fn tc(&self, h: u8, mi: u8, s: u8, f: u8, rate: u8) -> Act {
        let fps = MTC_FPS[rate as usize & 3];
        // Marken zählen in 25 Bildern/s
        let frames = ((h as i64 * 60 + mi as i64) * 60 + s as i64) * 25 + ((f as f64 * 25.0 / fps as f64).round() as i64);
        Act::Tc(frames, format!("{h:02}:{mi:02}:{s:02}:{f:02}"))
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn osc_port_sofort_wieder_frei() {
        let port = UdpSocket::bind("127.0.0.1:0").unwrap().local_addr().unwrap().port();
        let mut io = ShowIo::new("127.0.0.1");
        for p in [port, 0, port, 0, port] {
            let log = io.configure(&json!({"oscIn": p}));
            assert!(!log.iter().any(|l| l.0 == "err"), "{log:?}");
        }
    }

    #[test]
    fn deuten() {
        let mut io = ShowIo::new("127.0.0.1");
        let s = json!({"midiMap": {"go": "Note 1  60", "stop": ""}, "mscIn": true, "mtcIn": true});
        assert_eq!(io.parse(false, &[0x90, 60, 100], &s), vec![]);
        assert_eq!(io.parse(true, &[0x90, 60, 100], &s), vec![Act::Remote("go".into(), "".into()), Act::Trigger("note 1 60".into())]);
        assert_eq!(io.parse(true, &[0x90, 60, 0], &s), vec![]);
        assert_eq!(io.parse(false, &[0xB2, 7, 64], &s), vec![Act::Fader(7, 64)]);
        assert_eq!(io.parse(true, &[0xC0, 5], &s), vec![Act::Trigger("pc 1 5".into())]);
        // MSC GO Cue 12 und ALL_OFF
        let mut go = vec![0xF0, 0x7F, 0x01, 0x02, 0x01, 0x01];
        go.extend(b"12");
        go.push(0xF7);
        assert_eq!(io.parse(true, &go, &s), vec![Act::Remote("start".into(), "12".into())]);
        assert_eq!(io.parse(true, &[0xF0, 0x7F, 0x01, 0x02, 0x01, 0x08, 0xF7], &s), vec![Act::Remote("panic".into(), "".into())]);
        // MTC volle Meldung 01:02:03:12 bei 30 fps → 12 Bilder = 10 Marken-Bilder
        let full = [0xF0, 0x7F, 0x7F, 0x01, 0x01, (3 << 5) | 1, 2, 3, 12, 0xF7];
        assert_eq!(io.parse(true, &full, &s), vec![Act::Tc(((60 + 2) * 60 + 3) * 25 + 10, "01:02:03:12".into())]);
        // Viertelbilder 00:00:01:05 bei 25 fps
        let v = [5u8, 0, 1, 0, 0, 0, 0, 1 << 1];
        let mut last = vec![];
        for (k, x) in v.iter().enumerate() {
            last = io.parse(true, &[0xF1, ((k as u8) << 4) | x], &s);
        }
        assert_eq!(last, vec![Act::Tc(30, "00:00:01:05".into())]);
    }
}
