//! Verbindung zum Server: Bildzustand empfangen, Uhr abgleichen, bei Ausfall zum Backup wechseln.
//!
//! Reißt die Verbindung ab, läuft das Bild nach dem letzten Zustand weiter – der beschreibt ja auch die Zukunft.

use serde_json::{json, Value};
use std::io::{BufRead, BufReader, Read, Write};
use std::net::{TcpStream, ToSocketAddrs};
use std::sync::{Arc, Mutex};
use std::thread;
use std::time::{Duration, Instant};
use tungstenite::Message;

#[derive(Default)]
pub struct Shared {
    pub rig: Value,
    pub media: Value,
    pub layers: Vec<Value>,
    pub soon: Vec<Value>,
    pub watch: bool,
    /// Testbild: None = aus, „“ = alle Leinwände
    pub test: Option<String>,
    /// zählen bei jeder Änderung weiter
    pub rig_rev: u64,
    pub media_rev: u64,
    pub state_rev: u64,
    /// Uhr des Servers = eigene Uhr + offset
    pub offset: f64,
    pub online: bool,
    /// Host:Port für HTTP
    pub http: String,
    /// Host:Port des Servers, der zuletzt die Show führte
    main: String,
    /// er ist wieder da, während wir am Backup hängen
    main_back: bool,
    /// was gemeldet werden soll
    pub hello: Value,
    pub status: Value,
    pub logs: Vec<String>,
}

pub type Link = Arc<Mutex<Shared>>;

pub fn connect(addr: &str, wait: Duration) -> Option<TcpStream> {
    addr.to_socket_addrs().ok()?.find_map(|a| TcpStream::connect_timeout(&a, wait).ok())
}

pub fn pct(s: &str) -> String {
    s.bytes().map(|b| if b.is_ascii_alphanumeric() || b"-_.~".contains(&b) { (b as char).to_string() } else { format!("%{b:02X}") }).collect()
}

/// HTTP/1.0-Anfrage; zurück kommt der Rumpf und seine Länge
pub fn http(addr: &str, head: &str, send: &[u8]) -> Result<(BufReader<TcpStream>, Option<u64>), String> {
    let mut s = connect(addr, Duration::from_secs(4)).ok_or("nicht erreichbar")?;
    s.set_read_timeout(Some(Duration::from_secs(20))).ok();
    s.set_write_timeout(Some(Duration::from_secs(10))).ok();
    let len = if send.is_empty() { String::new() } else { format!("Content-Length: {}\r\n", send.len()) };
    write!(s, "{head} HTTP/1.0\r\nHost: {addr}\r\n{len}\r\n").and_then(|_| s.write_all(send)).map_err(|e| e.to_string())?;
    let mut r = BufReader::with_capacity(1 << 18, s);
    let (mut line, mut size, mut first) = (String::new(), None, true);
    loop {
        line.clear();
        if r.read_line(&mut line).map_err(|e| e.to_string())? == 0 {
            return Err("Antwort abgebrochen".into());
        }
        if first && !line.contains(" 200") {
            return Err(line.trim().to_string());
        }
        first = false;
        if let Some(n) = line.to_lowercase().strip_prefix("content-length:") {
            size = n.trim().parse().ok();
        }
        if line.trim().is_empty() {
            return Ok((r, size));
        }
    }
}

/// Uhrenabgleich: die Messung mit der kürzesten Laufzeit ist die genaueste
#[derive(Default)]
struct Clock {
    got: Vec<(f64, f64)>,
    count: u32,
}

impl Clock {
    fn add(&mut self, sent: f64, back: f64, server: f64) {
        self.got.push((back - sent, server - (sent + back) / 2.0));
        self.count += 1;
        if self.got.len() > 40 {
            self.got.remove(0);
        }
    }
    fn offset(&self) -> f64 {
        self.got.iter().min_by(|a, b| a.0.total_cmp(&b.0)).map(|b| b.1).unwrap_or(0.0)
    }
}

/// Server im Netz suchen: Host:WebSocket-Port, Hauptrechner zuerst
fn browse() -> Vec<String> {
    let Ok(d) = mdns_sd::ServiceDaemon::new() else { return vec![] };
    let mut out: Vec<(bool, String)> = Vec::new();
    if let Ok(rx) = d.browse("_stagesync._tcp.local.") {
        let t0 = Instant::now();
        while let Some(rest) = Duration::from_secs(3).checked_sub(t0.elapsed()) {
            if let Ok(mdns_sd::ServiceEvent::ServiceResolved(i)) = rx.recv_timeout(rest) {
                let ws = i.get_property_val_str("ws").unwrap_or("8765").to_string();
                let backup = i.get_property_val_str("role") == Some("backup");
                out.extend(i.get_addresses_v4().iter().map(|a| (backup, format!("{a}:{ws}"))));
            }
        }
    }
    d.shutdown().ok();
    out.sort();
    out.into_iter().map(|o| o.1).collect()
}

pub fn spawn(link: Link, servers: Vec<String>, pin: String, t0: Instant) {
    thread::spawn(move || {
        let given: Vec<String> = servers.iter().map(|s| if s.contains(':') { s.clone() } else { format!("{s}:8765") }).collect();
        let mut at = 0;
        loop {
            let mut all = if given.is_empty() { browse() } else { given.clone() };
            all.extend(peers(&link.lock().unwrap().rig));
            all.dedup();
            if all.is_empty() {
                thread::sleep(Duration::from_secs(1));
                continue;
            }
            let addr = all[at % all.len()].clone();
            at += 1;
            let alone = all.len() < 2;
            if let Err(e) = session(&link, &addr, &pin, t0, alone) {
                if !e.is_empty() {
                    eprintln!("[bild] {addr}: {e}");
                }
            }
            link.lock().unwrap().online = false;
            thread::sleep(Duration::from_millis(if at % all.len() == 0 { 500 } else { 50 }));
        }
    });
}

/// Backup-Rechner aus dem Aufbau: ihre WebSocket-Adresse steht in /cfg
fn peers(rig: &Value) -> Vec<String> {
    rig["peers"].as_array().into_iter().flatten().filter_map(|p| {
        let http = p.as_str()?.trim_start_matches("http://").to_string();
        let mut s = String::new();
        self::http(&http, "GET /cfg", &[]).ok()?.0.read_to_string(&mut s).ok()?;
        let v: Value = serde_json::from_str(&s).ok()?;
        Some(format!("{}:{}", http.rsplit_once(':')?.0, v["ws"].as_u64()?))
    }).collect()
}

fn session(link: &Link, addr: &str, pin: &str, t0: Instant, alone: bool) -> Result<(), String> {
    let s = connect(addr, Duration::from_secs(1)).ok_or("")?;
    s.set_nodelay(true).ok();
    s.set_read_timeout(Some(Duration::from_secs(3))).ok();
    s.set_write_timeout(Some(Duration::from_secs(3))).ok();
    let (mut ws, _) = tungstenite::client(format!("ws://{addr}/"), s).map_err(|e| e.to_string())?;
    let say = |addr: &str, args: Value| Message::Text(json!({"addr": addr, "args": args}).to_string());
    if !pin.is_empty() {
        ws.send(Message::Text(json!({"pin": pin}).to_string())).map_err(|e| e.to_string())?;
    }
    ws.get_ref().set_read_timeout(Some(Duration::from_millis(8))).ok();
    let mut hello = Value::Null;
    let mut clock = Clock::default();
    let (mut next_ping, mut next_status) = (0.0, 0.0);
    // Zustand erst übernehmen, wenn die Uhr stimmt
    let mut wait: Option<Value> = None;
    let mut standby = false;
    let mut heard = t0.elapsed().as_secs_f64();
    let mut next_look = 0.0;
    let host = addr.rsplit_once(':').map(|a| a.0).unwrap_or(addr).to_string();
    loop {
        let now = t0.elapsed().as_secs_f64();
        if now - heard > 4.0 {
            return Err("Server antwortet nicht mehr".into());
        }
        let (h, logs, status) = {
            let mut l = link.lock().unwrap();
            (l.hello.clone(), std::mem::take(&mut l.logs), l.status.clone())
        };
        if h != hello && !h.is_null() {
            ws.send(say("/video/hello", json!([h.to_string()]))).map_err(|e| e.to_string())?;
            hello = h;
        }
        for t in logs {
            ws.send(say("/video/log", json!([t]))).map_err(|e| e.to_string())?;
        }
        if now >= next_status && !hello.is_null() {
            next_status = now + 1.0;
            ws.send(say("/video/status", json!([status.to_string()]))).map_err(|e| e.to_string())?;
        }
        if now >= next_ping {
            next_ping = now + if clock.count < 8 { 0.01 } else { 0.7 };
            ws.send(say("/video/ping", json!([now]))).map_err(|e| e.to_string())?;
        }
        // Am Backup im Mitlauf: zurück, sobald der Hauptrechner wieder da ist (nach Neustart oder Update)
        if standby && !alone && now >= next_look {
            next_look = now + 3.0;
            let link = link.clone();
            thread::spawn(move || {
                let back = main_alive(&link);
                link.lock().unwrap().main_back = back;
            });
        }
        if standby && std::mem::take(&mut link.lock().unwrap().main_back) {
            return Err(String::new());
        }
        let m = match ws.read() {
            Ok(Message::Text(t)) => serde_json::from_str::<Value>(&t).unwrap_or(Value::Null),
            Ok(Message::Close(_)) => return Err("Server hat getrennt".into()),
            Ok(_) => continue,
            Err(tungstenite::Error::Io(e)) if matches!(e.kind(), std::io::ErrorKind::WouldBlock | std::io::ErrorKind::TimedOut) => Value::Null,
            Err(e) => return Err(e.to_string()),
        };
        let arg = |i: usize| m["args"][i].as_str().and_then(|t| serde_json::from_str::<Value>(t).ok()).unwrap_or(Value::Null);
        if !m.is_null() {
            heard = t0.elapsed().as_secs_f64();
        }
        match m["addr"].as_str().unwrap_or("") {
            "/auth/fail" => {
                thread::sleep(Duration::from_secs(3));
                return Err("PIN stimmt nicht (Umgebung PULT_PIN)".into());
            }
            "/video/pong" => {
                clock.add(m["args"][0].as_f64().unwrap_or(0.0), t0.elapsed().as_secs_f64(), m["args"][1].as_f64().unwrap_or(0.0));
                if clock.count >= 5 && wait.is_none() {
                    link.lock().unwrap().offset = clock.offset();
                }
            }
            "/video/rig" => {
                let mut l = link.lock().unwrap();
                l.rig = arg(0);
                l.rig_rev += 1;
                l.http = format!("{host}:{}", l.rig["http"].as_u64().unwrap_or(8080));
            }
            "/video/media" => {
                let mut l = link.lock().unwrap();
                l.media = arg(0);
                l.media_rev += 1;
            }
            "/video/test" => {
                let on = m["args"][0] == true;
                link.lock().unwrap().test = on.then(|| m["args"][1].as_str().unwrap_or("").to_string());
            }
            "/video/update" => {
                // Paket vom Server holen, der es auftrug; er weiß auch ohne Internet etwas Neueres
                let http = format!("{host}:{}", m["args"][0].as_u64().unwrap_or(8080));
                let link = link.clone();
                thread::spawn(move || {
                    if let Err(e) = update(&http) {
                        eprintln!("[bild] Update: {e}");
                        link.lock().unwrap().logs.push(format!("Update: {e}"));
                    }
                });
            }
            "/video/state" => wait = Some(arg(0)),
            _ => {}
        }
        if clock.count >= 5 {
            if let Some(v) = wait.take() {
                standby = v["standby"] == true;
                if standby && !alone && !link.lock().unwrap().online && main_alive(link) {
                    return Err(String::new()); // im Mitlauf: der Hauptrechner bestimmt
                }
                let mut l = link.lock().unwrap();
                if !standby {
                    l.main = l.http.clone();
                }
                if !l.online {
                    eprintln!("[bild] verbunden mit {addr}");
                }
                l.online = true;
                l.offset = clock.offset();
                l.layers = v["layers"].as_array().cloned().unwrap_or_default();
                l.soon = v["soon"].as_array().cloned().unwrap_or_default();
                l.watch = v["watch"] == true;
                l.state_rev += 1;
            }
        }
    }
}

/// Neuere Version installieren und in ihr neu starten. Zurück kommt nur, was schiefging.
fn update(http: &str) -> Result<(), String> {
    use stageupdate::{Home, Source, Version};
    static ONE: Mutex<()> = Mutex::new(());
    let Ok(_one) = ONE.try_lock() else { return Ok(()) };
    let home = Home::find().ok_or("Diese Fassung stammt nicht aus einem Paket")?;
    let find = |s: Source| s.newer(Version::own());
    let new = match find(Source::Peer(http.into())) {
        Ok(Some(r)) => Some(r),
        _ => find(Source::Web)?,
    };
    let r = new.ok_or("Es gibt keine neuere Version")?;
    eprintln!("[bild] lade Version {}", r.version);
    home.install(&r, &|_| {})?;
    home.activate(r.version, "bild")?;
    std::process::exit(stageupdate::RESTART);
}

/// Antwortet der Server noch, der zuletzt die Show führte?
fn main_alive(link: &Link) -> bool {
    let last = link.lock().unwrap().main.clone();
    let mut s = String::new();
    !last.is_empty() && http(&last, "GET /cfg", &[]).ok().and_then(|(mut r, _)| r.read_to_string(&mut s).ok()).is_some()
        && serde_json::from_str::<Value>(&s).is_ok_and(|v| v["standby"] == false)
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn die_schnellste_messung_zaehlt() {
        let mut c = Clock::default();
        c.add(1.0, 1.2, 101.18); // Antwort hing im WLAN
        c.add(2.0, 2.002, 102.001);
        c.add(3.0, 3.05, 103.04);
        assert!((c.offset() - 100.0).abs() < 1e-6);
    }
}
