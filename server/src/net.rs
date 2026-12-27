//! Bedienplätze: HTTP (Pult-Dateien aus `ui/`, Layout, Verkabelung, Klangbibliothek) und WebSocket mit dem
//! Nachrichtenformat der bisherigen Brücke `tools/bridge.py`: JSON `{"addr": "/obj/x/gain", "args": [-6, 0.3]}` in
//! beide Richtungen. Zugang standardmäßig nur von diesem Rechner; im Netz `PULT_HOST=0.0.0.0`, dazu `PULT_PIN=…`.
//!
//! Alles hier läuft in eigenen Threads und fasst den Kern nicht an: Befehle gehen als `In` an den Takt des Wirts.

use crate::media::MediaFiles;
use crate::soundcheck::Web;
use crate::video::Previews;
use crate::wire;
use serde_json::{json, Value};
use stagecore::show::Val;
use std::collections::HashMap;
use std::io::Read;
use std::net::{TcpListener, TcpStream};
use std::path::{Path, PathBuf};
use std::process::Command;
use std::sync::mpsc::{channel, Receiver, Sender};
use std::sync::{Arc, Mutex};
use std::thread;
use std::time::{Duration, Instant};
use tiny_http::{Header, Method, Request, Response, Server};
use tungstenite::Message;

pub enum In {
    /// neuer Bedienplatz (nach der PIN)
    Hello(u64),
    Msg(u64, String, Vec<Val>),
    /// Bedienplatz getrennt
    Bye(u64),
    /// Layout geändert, gleiche Lautsprecher: live übernehmen
    LayoutReload,
    /// andere Lautsprecher: Klangdefinitionen neu bauen, Engine neu starten
    LayoutRebuild,
    LibRescan,
}

/// je Bedienplatz: Ausgang, Adresse der Gegenstelle, Backup-Rechner (bekommt keine Pult-Meldungen)
struct Client {
    out: Sender<String>,
    ip: String,
    mirror: bool,
}

type Clients = Arc<Mutex<HashMap<u64, Client>>>;

pub struct Net {
    pub rx: Receiver<In>,
    clients: Clients,
    /// für GET /cfg: Rolle, Mitlauf, Gegenstellen
    status: Arc<Mutex<Value>>,
}

pub struct NetCfg {
    /// Programmordner (nur lesen) und Spielort (Layout, Klänge)
    pub root: PathBuf,
    pub venue: PathBuf,
    pub host: String,
    pub http_port: u16,
    pub ws_port: u16,
    pub pin: String,
    pub media: MediaFiles,
    /// Nullpunkt der Uhr des Wirts; die Bildrechner gleichen sich danach ab
    pub start: Instant,
    pub previews: Arc<Previews>,
    /// Soundcheck der Darsteller: eigener Schlüssel statt PIN, kein Zugriff auf die Show
    pub check: Arc<Web>,
}

pub fn msg(addr: &str, args: Vec<Value>) -> String {
    json!({"addr": addr, "args": args}).to_string()
}

impl Net {
    pub fn start(cfg: NetCfg) -> Result<Net, String> {
        let (tx, rx) = channel();
        let clients: Clients = Arc::new(Mutex::new(HashMap::new()));
        let ws = TcpListener::bind((cfg.host.as_str(), cfg.ws_port)).map_err(|e| format!("WebSocket-Port {}: {e}", cfg.ws_port))?;
        let http = Server::http((cfg.host.as_str(), cfg.http_port)).map_err(|e| format!("HTTP-Port {}: {e}", cfg.http_port))?;
        let cfg = Arc::new(cfg);
        let status = Arc::new(Mutex::new(json!({"role": "main", "standby": false, "peers": []})));
        {
            let (tx, clients, cfg) = (tx.clone(), clients.clone(), cfg.clone());
            thread::spawn(move || {
                let mut next = 0u64;
                for s in ws.incoming().flatten() {
                    next += 1;
                    let (id, tx, clients, cfg) = (next, tx.clone(), clients.clone(), cfg.clone());
                    thread::spawn(move || ws_client(s, id, tx, clients, &cfg));
                }
            });
        }
        {
            let status = status.clone();
            thread::spawn(move || {
                for req in http.incoming_requests() {
                    let (tx, cfg, status) = (tx.clone(), cfg.clone(), status.clone());
                    thread::spawn(move || http_request(req, &cfg, &tx, &status));
                }
            });
        }
        Ok(Net { rx, clients, status })
    }

    pub fn count(&self) -> usize {
        self.clients.lock().unwrap().values().filter(|c| !c.mirror).count()
    }

    pub fn broadcast(&self, text: &str) {
        self.clients.lock().unwrap().retain(|_, c| c.mirror || c.out.send(text.to_string()).is_ok());
    }

    pub fn send_to(&self, id: u64, text: String) {
        if let Some(c) = self.clients.lock().unwrap().get(&id) {
            c.out.send(text).ok();
        }
    }

    /// Verbindung als Backup-Rechner markieren; gibt die Adresse der Gegenstelle zurück
    pub fn mark_mirror(&self, id: u64) -> Option<String> {
        self.clients.lock().unwrap().get_mut(&id).map(|c| {
            c.mirror = true;
            c.ip.clone()
        })
    }

    pub fn set_status(&self, v: Value) {
        *self.status.lock().unwrap() = v;
    }
}

fn vals(args: &Value) -> Vec<Val> {
    args.as_array().map(|a| a.iter().map(|x| match x {
        Value::String(s) => Val::S(s.clone()),
        Value::Number(n) if n.is_i64() => Val::I(n.as_i64().unwrap()),
        Value::Number(n) => Val::F(n.as_f64().unwrap_or(0.0)),
        Value::Bool(b) => Val::I(*b as i64),
        other => Val::S(other.to_string()),
    }).collect()).unwrap_or_default()
}

fn ws_client(stream: TcpStream, id: u64, tx: Sender<In>, clients: Clients, cfg: &NetCfg) {
    let pin = &cfg.pin;
    stream.set_read_timeout(Some(Duration::from_secs(10))).ok();
    stream.set_nodelay(true).ok();
    let ip = stream.peer_addr().map(|a| a.ip().to_string()).unwrap_or_default();
    let Ok(mut ws) = tungstenite::accept(stream) else { return };
    if !pin.is_empty() {
        // erste Nachricht muss die PIN sein
        let ok = matches!(ws.read(), Ok(Message::Text(t))
            if serde_json::from_str::<Value>(&t).is_ok_and(|v| v["pin"].as_str() == Some(pin.as_str())));
        ws.send(Message::Text(msg(if ok { "/auth/ok" } else { "/auth/fail" }, vec![]))).ok();
        if !ok {
            return;
        }
    }
    ws.get_ref().set_read_timeout(Some(Duration::from_millis(15))).ok();
    // Gerät ohne WLAN: nach 3 s abhängen, statt Meldungen endlos aufzustauen – es verbindet sich von selbst neu
    ws.get_ref().set_write_timeout(Some(Duration::from_secs(3))).ok();
    let (out_tx, out_rx) = channel::<String>();
    clients.lock().unwrap().insert(id, Client { out: out_tx, ip, mirror: false });
    tx.send(In::Hello(id)).ok();
    'run: loop {
        match ws.read() {
            Ok(Message::Text(t)) => {
                if let Ok(m) = serde_json::from_str::<Value>(&t) {
                    if let Some(addr) = m["addr"].as_str() {
                        // Uhrenabgleich sofort beantworten, nicht erst im Takt des Wirts
                        if addr == "/video/ping" {
                            let now = cfg.start.elapsed().as_secs_f64();
                            if ws.send(Message::Text(msg("/video/pong", vec![m["args"][0].clone(), json!(now)]))).is_err() {
                                break 'run;
                            }
                            continue;
                        }
                        tx.send(In::Msg(id, addr.to_string(), vals(&m["args"]))).ok();
                    }
                }
            }
            Ok(Message::Close(_)) => break,
            Ok(_) => {}
            Err(tungstenite::Error::Io(e))
                if matches!(e.kind(), std::io::ErrorKind::WouldBlock | std::io::ErrorKind::TimedOut) => {}
            Err(_) => break,
        }
        while let Ok(t) = out_rx.try_recv() {
            if ws.send(Message::Text(t)).is_err() {
                break 'run;
            }
        }
    }
    clients.lock().unwrap().remove(&id);
    tx.send(In::Bye(id)).ok();
}

// ---------------------------------------------------------------- HTTP
fn mime(p: &Path) -> &'static str {
    match p.extension().and_then(|e| e.to_str()).unwrap_or("") {
        "html" => "text/html; charset=utf-8",
        "js" => "text/javascript; charset=utf-8",
        "css" => "text/css; charset=utf-8",
        "json" | "webmanifest" => "application/json; charset=utf-8",
        "svg" => "image/svg+xml",
        "wav" => "audio/wav",
        "png" => "image/png",
        "ico" => "image/x-icon",
        "woff2" => "font/woff2",
        _ => "application/octet-stream",
    }
}

fn header(k: &str, v: &str) -> Header {
    Header::from_bytes(k.as_bytes(), v.as_bytes()).unwrap()
}

fn reply(req: Request, code: u16, body: Vec<u8>, ctype: &str) {
    let r = Response::from_data(body).with_status_code(code).with_header(header("Content-Type", ctype))
        .with_header(header("Cache-Control", "no-store")).with_header(header("Access-Control-Allow-Origin", "*"));
    req.respond(r).ok();
}

fn reply_json(req: Request, code: u16, v: Value) {
    reply(req, code, v.to_string().into_bytes(), "application/json; charset=utf-8");
}

fn pct_decode(s: &str) -> String {
    let b = s.as_bytes();
    let mut out = Vec::with_capacity(b.len());
    let mut i = 0;
    while i < b.len() {
        if b[i] == b'%' {
            if let Some(x) = s.get(i + 1..i + 3).and_then(|h| u8::from_str_radix(h, 16).ok()) {
                out.push(x);
                i += 3;
                continue;
            }
        }
        out.push(if b[i] == b'+' { b' ' } else { b[i] });
        i += 1;
    }
    String::from_utf8_lossy(&out).to_string()
}

fn query(q: &str) -> HashMap<String, String> {
    q.split('&').filter_map(|kv| kv.split_once('=')).map(|(k, v)| (pct_decode(k), pct_decode(v))).collect()
}

pub fn read_layout(root: &Path) -> Value {
    let mut d: Value = std::fs::read_to_string(root.join("config/layout.json")).ok()
        .and_then(|t| serde_json::from_str(&t).ok()).unwrap_or_else(|| json!({"speakers": []}));
    if d.get("listener").is_none() {
        d["listener"] = json!([0, 24]);
    }
    if d.get("zones").is_none() {
        d["zones"] = default_zones();
    }
    d
}

fn default_zones() -> Value {
    json!([{"id": "area", "kind": "area", "name": "Gelände", "x": -12.5, "y": -10, "w": 25, "h": 57},
           {"id": "stage", "kind": "stage", "name": "Bühne", "x": -10, "y": -8, "w": 20, "h": 8},
           {"id": "aud", "kind": "audience", "name": "Publikum", "x": -12, "y": 2, "w": 24, "h": 45}])
}

fn r2(v: &Value) -> Result<f64, String> {
    let x = v.as_f64().or_else(|| v.as_str().and_then(|s| s.parse().ok())).ok_or("Zahl erwartet")?;
    Ok((x * 100.0).round() / 100.0)
}

fn check_layout(d: &Value) -> Result<Value, String> {
    let spk = d["speakers"].as_array().filter(|a| (1..=22).contains(&a.len())).ok_or("1 bis 22 Lautsprecher erwartet")?;
    let mut out = Vec::new();
    let mut names: Vec<String> = Vec::new();
    for sp in spk {
        let n = sp["name"].as_str().unwrap_or("").to_string();
        let ok = n.len() <= 8 && n.chars().next().is_some_and(|c| c.is_ascii_alphabetic())
            && n.chars().all(|c| c.is_ascii_alphanumeric() || c == '_');
        if !ok || names.contains(&n) {
            return Err(format!("Name „{n}“ ungültig oder doppelt (Buchstabe + max. 7 Zeichen)"));
        }
        let role = sp["role"].as_str().filter(|r| ["main", "ff", "delay", "surr", "sub"].contains(r))
            .ok_or(format!("{n}: Rolle unbekannt"))?;
        out.push(json!({"name": n, "x": r2(&sp["x"])?, "y": r2(&sp["y"])?, "role": role}));
        names.push(n);
    }
    if !out.iter().any(|sp| ["main", "delay", "surr"].contains(&sp["role"].as_str().unwrap())) {
        return Err("mindestens ein Lautsprecher mit Rolle main/delay/surr nötig".into());
    }
    let zs = d.get("zones").cloned().unwrap_or_else(default_zones);
    let zs = zs.as_array().filter(|a| a.len() <= 40).ok_or("Zonen: Liste erwartet")?;
    let mut zones = Vec::new();
    let mut ids: Vec<String> = Vec::new();
    for (i, z) in zs.iter().enumerate() {
        let kind = z["kind"].as_str().filter(|k| ["stage", "audience", "area"].contains(k)).ok_or("Zone: Art unbekannt")?;
        let mut id: String = z["id"].as_str().unwrap_or("").chars().filter(|c| c.is_ascii_alphanumeric() || *c == '_').collect();
        if id.is_empty() {
            id = format!("z{i}");
        }
        while ids.contains(&id) {
            id.push('x');
        }
        let (w, h) = (r2(&z["w"])?.abs(), r2(&z["h"])?.abs());
        if w < 0.5 || h < 0.5 {
            return Err("Zone zu klein (mind. 0,5 m)".into());
        }
        let name: String = z["name"].as_str().unwrap_or("").chars().take(30).collect();
        zones.push(json!({"id": id, "kind": kind, "name": name, "x": r2(&z["x"])?, "y": r2(&z["y"])?, "w": w, "h": h}));
        ids.push(id);
    }
    let lis = d.get("listener").cloned().unwrap_or(json!([0, 24]));
    Ok(json!({"listener": [r2(&lis[0])?, r2(&lis[1])?], "speakers": out, "zones": zones}))
}

fn python(root: &Path) -> PathBuf {
    let venv = root.join(".venv/bin/python");
    if venv.exists() { venv } else { PathBuf::from("python3") }
}

fn body(req: &mut Request, max: usize) -> Result<Vec<u8>, String> {
    let mut v = Vec::new();
    req.as_reader().take(max as u64 + 1).read_to_end(&mut v).map_err(|e| e.to_string())?;
    if v.len() > max {
        return Err("Datei ist zu groß".into());
    }
    Ok(v)
}

fn http_post(req: &mut Request, path: &str, q: &HashMap<String, String>, cfg: &NetCfg, tx: &Sender<In>) -> Result<Value, (u16, String)> {
    let bad = |e: String| (400, e);
    let (prog, root) = (&cfg.root, &cfg.venue);
    let n_spk = || read_layout(root)["speakers"].as_array().map(|a| a.len()).unwrap_or(0);
    match path {
        "/layout" => {
            let d: Value = serde_json::from_slice(&body(req, 200_000).map_err(bad)?).map_err(|e| bad(e.to_string()))?;
            let lay = check_layout(&d).map_err(bad)?;
            let old = read_layout(root);
            let sig = |d: &Value| d["speakers"].as_array().map(|a| a.iter().map(|sp| (sp["name"].clone(), sp["role"].clone())).collect::<Vec<_>>());
            let restart = sig(&old) != sig(&lay);
            let file = root.join("config/layout.json");
            if restart && file.exists() {
                std::fs::copy(&file, root.join("config/layout.bak.json")).ok(); // Strukturänderung: alte Fassung aufheben
            }
            std::fs::write(&file, serde_json::to_string_pretty(&lay).unwrap()).map_err(|e| bad(e.to_string()))?;
            tx.send(if restart { In::LayoutRebuild } else { In::LayoutReload }).ok();
            Ok(json!({"ok": true, "restart": restart, "layout": lay}))
        }
        "/audio" => {
            let d: Value = serde_json::from_slice(&body(req, 100_000).map_err(bad)?).map_err(|e| bad(e.to_string()))?;
            wire::save_cfg(root, &d).map_err(bad)?;
            wire::apply(root, n_spk()).ok();
            Ok(wire::view(root, n_spk()))
        }
        "/upload" => {
            // Rohdatei → samples/raw → Import mit tools/soundlib.py (Normalisieren, Zerlegen) → Kern lädt nach
            let data = body(req, 600 * 1024 * 1024).map_err(|e| (413, e))?;
            if data.is_empty() {
                return Err((413, "Datei fehlt".into()));
            }
            let fname: String = q.get("file").map(|f| f.rsplit('/').next().unwrap_or("").to_string()).unwrap_or_default()
                .chars().map(|c| if c.is_alphanumeric() || c == '.' || c == '-' || c == '_' { c } else { '_' }).collect();
            let fname = if fname.trim_matches('.').is_empty() { "upload.wav".to_string() } else { fname };
            let raw = root.join("samples/raw");
            std::fs::create_dir_all(&raw).map_err(|e| bad(e.to_string()))?;
            let dst = raw.join(&fname);
            std::fs::write(&dst, data).map_err(|e| bad(e.to_string()))?;
            let stem = Path::new(&fname).file_stem().and_then(|s| s.to_str()).unwrap_or("klang").to_string();
            let name = q.get("name").filter(|n| !n.is_empty()).cloned().unwrap_or(stem);
            let mut c = Command::new(python(prog));
            c.env("SC80_LIB", root.join("samples/lib")).arg(prog.join("tools/soundlib.py")).arg("add").arg(&dst).args(["--name", &name])
                .args(["--mode", q.get("mode").map(String::as_str).unwrap_or("loop")]);
            if q.get("slice").map(String::as_str) == Some("1") {
                c.arg("--slice");
            }
            for k in ["license", "author", "source"] {
                c.args([&format!("--{k}"), q.get(k).map(String::as_str).unwrap_or("")]);
            }
            let out = c.current_dir(prog).output().map_err(|e| bad(e.to_string()))?;
            let text = String::from_utf8_lossy(&out.stdout).to_string();
            let sid = text.lines().rev().find_map(|l| l.strip_prefix("lib:")).and_then(|l| l.split_whitespace().next());
            let Some(sid) = sid.filter(|_| out.status.success()) else {
                std::fs::remove_file(&dst).ok(); // Unbrauchbares nicht in samples/raw liegen lassen
                let err = String::from_utf8_lossy(&out.stderr).lines().last().unwrap_or("Import misslungen").to_string();
                return Err((400, err));
            };
            let idx: Value = std::fs::read_to_string(root.join("samples/lib/index.json")).ok()
                .and_then(|t| serde_json::from_str(&t).ok()).unwrap_or(Value::Null);
            let mut e = idx["sounds"][sid].clone();
            if !e.is_object() {
                e = json!({});
            }
            e["id"] = json!(sid);
            e["src"] = json!(format!("lib:{sid}"));
            tx.send(In::LibRescan).ok();
            Ok(e)
        }
        // Audio-Datei für Cues: der Rumpf ist die Datei selbst und geht ohne Umweg über den Speicher auf die Platte
        "/media" => {
            let name = q.get("name").cloned().unwrap_or_default();
            let size = req.body_length().map(|n| n as u64);
            let name = cfg.media.put(&name, req.as_reader(), size, q.get("replace").is_some_and(|r| r == "1")).map_err(bad)?;
            Ok(json!({"name": name, "src": format!("file:{name}")}))
        }
        // Kontrollbild eines Ausgangs, vom Bildrechner
        "/video/preview" => {
            let d = body(req, 2_000_000).map_err(bad)?;
            cfg.previews.put(q.get("id").map(String::as_str).unwrap_or(""), d);
            Ok(json!({"ok": true}))
        }
        "/mediadel" => {
            cfg.media.remove(q.get("name").map(String::as_str).unwrap_or("")).map_err(|e| (404, e))?;
            Ok(json!({"ok": true}))
        }
        "/libdel" => {
            let id = q.get("id").cloned().unwrap_or_default();
            if id.is_empty() || id.contains(['/', '\\', '.']) {
                return Err((404, "unbekannt".into()));
            }
            let out = Command::new(python(prog)).env("SC80_LIB", root.join("samples/lib")).arg(prog.join("tools/soundlib.py")).args(["remove", &id])
                .current_dir(prog).output().map_err(|e| bad(e.to_string()))?;
            if !out.status.success() {
                return Err((404, "unbekannt".into()));
            }
            tx.send(In::LibRescan).ok();
            Ok(json!({"ok": true}))
        }
        _ => Err((404, "unbekannter Pfad".into())),
    }
}

fn http_request(mut req: Request, cfg: &NetCfg, tx: &Sender<In>, status: &Mutex<Value>) {
    let url = req.url().to_string();
    let (path, q) = url.split_once('?').unwrap_or((&url, ""));
    let path = pct_decode(&path.replace('+', "%2B"));
    let q = query(q);
    let root = &cfg.venue;
    let arg = |k: &str| q.get(k).map(String::as_str).unwrap_or("");
    if let Some(what) = path.strip_prefix("/soundcheck/") {
        let v = match (req.method(), what) {
            (Method::Get, "state") => cfg.check.view(arg("k"), arg("me")),
            (Method::Post, "do") => cfg.check.act(arg("k"), arg("me"), arg("do"), arg("id")).then(|| json!({"ok": true})),
            _ => None,
        };
        return match v {
            Some(v) => reply_json(req, 200, v),
            None => reply_json(req, 403, json!({"error": "Der QR-Code gilt nicht mehr"})),
        };
    }
    if *req.method() == Method::Post {
        if !cfg.pin.is_empty() && q.get("pin") != Some(&cfg.pin) {
            return reply_json(req, 403, json!({"error": "PIN fehlt oder falsch"}));
        }
        if matches!(path.as_str(), "/layout" | "/libdel" | "/media" | "/mediadel") && status.lock().unwrap()["locked"] == true {
            return reply_json(req, 409, json!({"error": "Show-Modus: Ändern ist gesperrt"}));
        }
        return match http_post(&mut req, &path, &q, cfg, tx) {
            Ok(v) => reply_json(req, 200, v),
            Err((code, e)) => reply_json(req, code, json!({"error": e})),
        };
    }
    match path.as_str() {
        "/cfg" => {
            let mut v = status.lock().unwrap().clone();
            v["ws"] = json!(cfg.ws_port);
            v["version"] = json!(stageupdate::VERSION);
            v["pin"] = json!(!cfg.pin.is_empty());
            // für „Handy verbinden“: unter diesen Adressen ist der Server im Netz erreichbar (leer = nur lokal)
            v["name"] = json!(crate::find::host_name());
            v["http"] = json!(cfg.http_port);
            v["addrs"] = json!(if cfg.host == "127.0.0.1" { Vec::new() } else { crate::find::lan_addrs() });
            return reply_json(req, 200, v);
        }
        "/midiports" => return reply_json(req, 200, crate::showio::port_names()),
        "/catalog" => return reply(req, 200, stagecore::catalog::CATALOG.as_bytes().to_vec(), "application/json; charset=utf-8"),
        "/layout" => return reply_json(req, 200, read_layout(root)),
        "/audio" => {
            let n = read_layout(root)["speakers"].as_array().map(|a| a.len()).unwrap_or(0);
            return reply_json(req, 200, wire::view(root, n));
        }
        // Wellenform: je 1/200 s Tiefst- und Höchstwert als vorzeichenbehaftetes Byte
        "/media/peaks" => {
            return match cfg.media.peaks(q.get("name").map(String::as_str).unwrap_or("")) {
                Some(d) => reply(req, 200, d, "application/octet-stream"),
                None => reply_json(req, 404, json!({"error": "keine Wellenform"})),
            };
        }
        // Vorschaubild eines Films oder Bildes, mit `t` das an dieser Stelle
        "/media/thumb" => {
            return match cfg.media.thumb(q.get("name").map(String::as_str).unwrap_or(""), q.get("t").and_then(|t| t.parse().ok())) {
                Some(d) => {
                    let kind = if d.starts_with(b"\x89PNG") { "image/png" } else { "image/jpeg" };
                    reply(req, 200, d, kind)
                }
                None => reply_json(req, 404, json!({"error": "kein Bild"})),
            };
        }
        "/video/preview" => {
            let d = cfg.previews.get(q.get("id").map(String::as_str).unwrap_or(""));
            return if d.is_empty() { reply_json(req, 404, json!({"error": "noch kein Bild"})) } else { reply(req, 200, d, "image/jpeg") };
        }
        // geladenes Update für Backup- und Bildrechner; unterschrieben, deshalb ohne PIN
        "/update/file" => {
            let f = stageupdate::Home::find().and_then(|h| h.package_file(arg("name"))).and_then(|p| std::fs::File::open(p).ok());
            return match f {
                Some(f) => {
                    req.respond(Response::from_file(f)).ok();
                }
                None => reply_json(req, 404, json!({"error": "kein Paket"})),
            };
        }
        // das Original, für Backup- und Bildrechner
        "/media/file" => {
            if !cfg.pin.is_empty() && q.get("pin") != Some(&cfg.pin) {
                return reply_json(req, 403, json!({"error": "PIN fehlt oder falsch"}));
            }
            let f = cfg.media.original(q.get("name").map(String::as_str).unwrap_or("")).and_then(|p| std::fs::File::open(p).ok());
            return match f {
                Some(f) => {
                    req.respond(Response::from_file(f)).ok();
                }
                None => reply_json(req, 404, json!({"error": "Datei gibt es nicht"})),
            };
        }
        _ => {}
    }
    // Dateien: Klangbibliothek unter /lib/, sonst das Pult aus ui/
    let (base, rel) = match path.strip_prefix("/lib/") {
        Some(r) => (root.join("samples/lib"), r.to_string()),
        None => (cfg.root.join("ui"), path.trim_start_matches('/').to_string()),
    };
    let rel = match rel.as_str() {
        "" => "index.html".to_string(),
        "soundcheck" => "soundcheck.html".to_string(),
        _ => rel,
    };
    if rel.split('/').any(|p| p == ".." || p.starts_with('.')) || rel.contains('\\') {
        return reply(req, 404, b"nicht gefunden".to_vec(), "text/plain; charset=utf-8");
    }
    let file = base.join(&rel);
    match std::fs::read(&file) {
        Ok(data) => reply(req, 200, data, mime(&file)),
        Err(_) => reply(req, 404, b"nicht gefunden".to_vec(), "text/plain; charset=utf-8"),
    }
}
