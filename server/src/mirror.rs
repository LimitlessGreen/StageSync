//! Backup-Rechner, portiert aus `tools/bridge.py`. Start mit `SHOW_ROLE=backup SHOW_PRIMARY=<Hauptrechner>[:8765]`.
//! Der Backup hängt per WebSocket am Hauptrechner und führt alles mit aus:
//!   /mirror/doc   [Show-JSON]            Show-Dokument (bei jeder Änderung)
//!   /mirror/state [Sicherung-JSON]       ganzer Klangzustand beim Anmelden (neu gegenüber dem alten Pult)
//!   /mirror/cmd   [Adresse, Args-JSON]   Transport der Cue-Liste (`Out::Mirror`)
//!   /mirror/eng   [Adresse, Args-JSON]   Pult-Befehle an die Klang-Ebene
//!   /mirror/media [Dateien-JSON]         Audio-Dateien der Shows; fehlende holt sich der Backup über HTTP
//!   /mirror/play  [Stand-JSON]           laufende Audio-Dateien beim Anmelden
//!   /mirror/hb    [Playhead]             Herzschlag alle 0,5 s
//!   /mirror/hold  [Sekunden]             Hauptrechner startet für ein Update neu: so lange nicht übernehmen
//!   /mirror/update                       Backup soll sich selbst aktualisieren
//! Verstummt der Hauptrechner länger als `SHOW_TAKEOVER` (2,5 s) und lässt sich nicht neu erreichen, übernimmt der Backup.

use crate::media::MediaFiles;
use serde_json::{json, Value};
use stagecore::show::Val;
use std::io::{BufRead, BufReader, Read, Write};
use std::net::{TcpStream, ToSocketAddrs};
use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::mpsc::Sender;
use std::sync::{Arc, Mutex};
use std::thread;
use std::time::{Duration, Instant};
use tungstenite::Message;

pub enum MEv {
    Msg(String, Vec<Value>),
    /// erstmals verbunden
    Seen(String),
    AuthFail,
    /// Hauptrechner verloren → übernehmen
    Lost,
}

pub fn val_json(args: &[Val]) -> String {
    Value::Array(args.iter().map(|v| match v {
        Val::I(i) => json!(i),
        Val::F(x) => json!(x),
        Val::S(s) => json!(s),
    }).collect()).to_string()
}

pub fn json_val(text: &str) -> Vec<Val> {
    serde_json::from_str::<Value>(text).ok().and_then(|v| v.as_array().cloned()).unwrap_or_default().iter().map(|x| match x {
        Value::String(s) => Val::S(s.clone()),
        Value::Number(n) if n.is_i64() => Val::I(n.as_i64().unwrap()),
        Value::Number(n) => Val::F(n.as_f64().unwrap_or(0.0)),
        Value::Bool(b) => Val::I(*b as i64),
        o => Val::S(o.to_string()),
    }).collect()
}

/// `primary` mit Port (Vorgabe 8765)
pub fn primary_addr(p: &str) -> String {
    if p.contains(':') { p.to_string() } else { format!("{p}:8765") }
}

fn connect(addr: &str, wait: Duration) -> Option<TcpStream> {
    let sa = addr.to_socket_addrs().ok()?.next()?;
    TcpStream::connect_timeout(&sa, wait).ok()
}

fn pct(s: &str) -> String {
    s.bytes().map(|b| if b.is_ascii_alphanumeric() || b"-_.~".contains(&b) { (b as char).to_string() } else { format!("%{b:02X}") }).collect()
}

/// Datei vom Hauptrechner holen (HTTP/1.0: Antwort endet mit der Verbindung)
fn fetch(base: &str, pin: &str, name: &str, media: &MediaFiles) -> Result<(), String> {
    let addr = base.trim_start_matches("http://");
    let mut s = connect(addr, Duration::from_secs(5)).ok_or("nicht erreichbar")?;
    s.set_read_timeout(Some(Duration::from_secs(20))).ok();
    write!(s, "GET /media/file?name={}&pin={} HTTP/1.0\r\nHost: {addr}\r\n\r\n", pct(name), pct(pin)).map_err(|e| e.to_string())?;
    let mut r = BufReader::with_capacity(1 << 18, s);
    let (mut line, mut size, mut first) = (String::new(), None, true);
    loop {
        line.clear();
        r.read_line(&mut line).map_err(|e| e.to_string())?;
        if first && !line.contains(" 200") {
            return Err(line.trim().to_string());
        }
        first = false;
        if let Some(n) = line.to_lowercase().strip_prefix("content-length:") {
            size = n.trim().parse::<u64>().ok();
        }
        if line.trim().is_empty() {
            break;
        }
    }
    let mut body = r.take(size.unwrap_or(u64::MAX));
    media.put(name, &mut body, size, true).map(|_| ())
}

/// Fehlende Audio-Dateien im Hintergrund nachladen: `list` = [[Name, Größe], …]
pub fn sync_media(base: String, pin: String, list: Vec<(String, u64)>, media: MediaFiles, busy: Arc<Mutex<()>>) {
    thread::spawn(move || {
        let _one = busy.lock();
        for (name, size) in list {
            if !media.has(&name, size) {
                if let Err(e) = fetch(&base, &pin, &name, &media) {
                    eprintln!("[warn] Backup: {name} nicht geholt: {e}");
                }
            }
        }
    });
}

/// Mitlauf-Schleife in einem eigenen Thread; endet, wenn `standby` falsch wird oder der Hauptrechner verloren ist
pub fn spawn(primary: String, pin: String, http_port: u16, takeover: f64, standby: Arc<AtomicBool>, tx: Sender<MEv>) {
    thread::spawn(move || {
        let addr = primary_addr(&primary);
        let wait = Duration::from_secs_f64(takeover);
        let mut seen = false;
        let (name, upd) = (crate::find::host_name(), crate::update::able().is_ok());
        // angekündigter Neustart des Hauptrechners (Update): so lange nicht übernehmen
        let mut hold: Option<Instant> = None;
        while standby.load(Ordering::Relaxed) {
            if let Some(s) = connect(&addr, wait) {
                s.set_read_timeout(Some(wait)).ok();
                s.set_nodelay(true).ok();
                if let Ok((mut ws, _)) = tungstenite::client(format!("ws://{addr}/"), s) {
                    if !pin.is_empty() {
                        ws.send(Message::Text(json!({"pin": pin}).to_string())).ok();
                    }
                    ws.send(Message::Text(json!({"addr": "/mirror/hello", "args": [http_port, name, stageupdate::VERSION, upd as i32]}).to_string())).ok();
                    while standby.load(Ordering::Relaxed) {
                        let Ok(m) = ws.read() else { break };
                        let Message::Text(t) = m else { continue };
                        let Ok(v) = serde_json::from_str::<Value>(&t) else { continue };
                        let a = v["addr"].as_str().unwrap_or("").to_string();
                        if a == "/auth/fail" {
                            tx.send(MEv::AuthFail).ok();
                            thread::sleep(Duration::from_secs(5));
                            break;
                        }
                        if !a.starts_with("/mirror/") {
                            continue; // gewöhnliche Pult-Meldungen des Hauptrechners
                        }
                        if a == "/mirror/hold" {
                            hold = Some(Instant::now() + Duration::from_secs(v["args"][0].as_u64().unwrap_or(0).min(180)));
                            continue;
                        }
                        if a == "/mirror/doc" {
                            hold = None; // wieder da
                        }
                        if a == "/mirror/doc" && !seen {
                            seen = true;
                            tx.send(MEv::Seen(addr.clone())).ok();
                        }
                        tx.send(MEv::Msg(a, v["args"].as_array().cloned().unwrap_or_default())).ok();
                    }
                }
            }
            if !standby.load(Ordering::Relaxed) {
                return;
            }
            if seen {
                // Verbindung verloren: ein kurzer Versuch, dann übernehmen
                if connect(&addr, wait).is_none() {
                    if hold.is_some_and(|t| Instant::now() < t) {
                        thread::sleep(Duration::from_millis(500));
                        continue;
                    }
                    tx.send(MEv::Lost).ok();
                    return;
                }
                continue;
            }
            thread::sleep(Duration::from_secs(1));
        }
    });
}
