//! Live-Wirt: der Kern in Echtzeit gegen ein laufendes scsynth (Schritt 3g-1 aus PLAN_FUSION.md).
//!
//!   stageserver [--port 8080] [--ws-port 8765] [--host 127.0.0.1] [--pin <pin>] [--scene <name>] [--restore]
//!               [--audio pw|jack|native|off] [--root <repo>] [--data <ordner>] [--cmd-port 57150] [--synth-port 57140]
//!   Alle Optionen: `stageserver --help`. Umgebung (Optionen gehen vor): SC80_HTTP_PORT, SC80_WS_PORT, PULT_HOST, PULT_PIN
//!             SC80_TRACKING (andere Datei statt config/tracking.json)
//!             SC80_MDNS=0 (im Netz nicht als `_stagesync._tcp` ankündigen)
//!             Backup-Rechner: SHOW_ROLE=backup SHOW_PRIMARY=<Hauptrechner>[:8765] [SHOW_TAKEOVER=2.5]
//!
//! Show-Ein-/Ausgänge: OSC-Fernsteuerung, MIDI, MSC, MTC (`showio.rs`), PSN-Tracking (`psn.rs`), Backup (`mirror.rs`).
//!
//! Bedienplätze: das Browser-Pult aus `ui/` unter http://localhost:8080 (WebSocket und HTTP wie die bisherige Brücke,
//! siehe `net.rs`), Zustand 10-mal je Sekunde (`ui.rs`), Verkabelung der Ausgänge über PipeWire (`wire.rs`).
//!
//! Startet scsynth als eigenen Prozess, lädt Klangdefinitionen, Layout, Bibliothek, Szenen (`scenes/kern/`), Abläufe und
//! Show, taktet den Kern alle 5 ms und schickt dessen Befehle als Bündel mit Zeitstempel. Befehle kommen als OSC über UDP
//! (Adressen des alten Pults: `/scene/load`, `/obj/<id>/…`, `/show/go`, `/seq/run`, `/rec/start` …). Zusätzlich:
//!   /scene/save <name>   Szene nach scenes/kern/<name>.json (Plugin-Presets nach <name>.fx/)
//!   /dump                Zustand als JSON auf die Standardausgabe
//!   /quit                beenden
//! Daten des Wirts unter `<data>` (Vorgabe `<root>/kerndata`): state/autosave.json, state/fx/, state/plugins.ini,
//! seq/<name>.json, shows/show.json, rec/. Endet scsynth, startet der Wirt es neu und spielt die Sicherung ein.

mod find;
mod mirror;
mod net;
mod psn;
mod showio;
mod ui;
mod wire;

use mirror::MEv;
use showio::{Act, Ev, ShowIo};
use std::collections::HashMap;
use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::mpsc::{channel, Receiver, Sender};
use std::sync::Arc;

use net::{msg, In, Net, NetCfg};
use serde_json::{json, Value};
use stagecore::desk::{Desk, HostJob};
use stagecore::osc::{self, Arg};
use stagecore::show::{Out, Val};
use stagecore::stage::{Config, Layout, Stage};
use stagecore::Event;
use std::io::{BufRead, BufReader};
use std::net::UdpSocket;
use std::path::{Path, PathBuf};
use std::process::{Child, Command, Stdio};
use std::time::{Duration, Instant, SystemTime, UNIX_EPOCH};
use std::{env, fs, thread};

/// Vorlauf: so weit in der Zukunft liegen die Zeitstempel der Befehle (gleicht Takt und Netz aus)
const LEAD: f64 = 0.06;
const TICK: Duration = Duration::from_millis(5);
const OUTS: i32 = 24;
const INS: i32 = 12;

struct Opt {
    root: PathBuf,
    data: PathBuf,
    audio: String,
    restore: bool,
    cmd_port: u16,
    synth_port: u16,
    scene: Option<String>,
    host: String,
    http_port: u16,
    ws_port: u16,
    pin: String,
    backup: bool,
    primary: String,
    takeover: f64,
    /// Programm der Engine: SC80_SCSYNTH, sonst ein mitgeliefertes neben dem Server, sonst `scsynth` aus PATH
    scsynth: PathBuf,
}

const HELP: &str = "\
stageserver – StageSync-Server (Kern + scsynth + Bedienplätze)

Aufruf: stageserver [Optionen]

Optionen:
  --port <n>          HTTP-Port des Pults und der App (8080; Umgebung SC80_HTTP_PORT)
  --ws-port <n>       WebSocket-Port (8765; Umgebung SC80_WS_PORT)
  --host <adresse>    Adresse, auf der gelauscht wird (127.0.0.1 = nur dieser Rechner,
                      0.0.0.0 = im Netz; Umgebung PULT_HOST)
  --pin <pin>         PIN für Bedienplätze (Umgebung PULT_PIN)
  --scene <name>      Szene beim Start laden (scenes/kern/<name>.json)
  --restore           letzten Zustand aus <data>/state/autosave.json wiederherstellen
  --audio <art>       pw = scsynth über PipeWire (Linux-Standard); jack bzw. native = scsynth direkt
                      (laufender JACK-Server bzw. Standardgerät, z. B. Windows) (Umgebung SC80_AUDIO)
  --root <ordner>     Programmordner mit config/, scenes/, engine/ (Standard: aktueller Ordner)
  --data <ordner>     Ordner für Zustand, Shows, Mitschnitte (Standard: <root>/kerndata)
  --cmd-port <n>      OSC-Befehlsport (57150)
  --synth-port <n>    Port für scsynth (57140)
  -h, --help          diese Hilfe
  -V, --version       Version

Weitere Umgebungsvariablen:
  SC80_SCSYNTH (Pfad zu scsynth), SC80_MDNS=0 (nicht im Netz ankündigen), SC80_WIRE=0 (nicht verkabeln),
  SC80_TRACKING (andere Tracking-Datei), SC80_DEBUG=1, SC80_RESTORE=1,
  Backup-Rechner: SHOW_ROLE=backup SHOW_PRIMARY=<Hauptrechner>[:8765] [SHOW_TAKEOVER=2.5]
";

/// Ergebnis der Befehlszeile: starten, oder Hilfe/Version ausgeben
enum Cli {
    Run(Opt),
    Help,
    Version,
}

/// Befehlszeile lesen; `envv` liefert Umgebungsvariablen (im Test austauschbar). Optionen gehen vor Umgebung.
fn parse_args(args: &[String], envv: &dyn Fn(&str) -> Option<String>) -> Result<Cli, String> {
    let mut o: HashMap<&str, String> = HashMap::new();
    let mut restore = false;
    let mut it = args.iter();
    while let Some(a) = it.next() {
        let (k, inline) = match a.split_once('=') {
            Some((k, v)) if k.starts_with("--") => (k, Some(v.to_string())),
            _ => (a.as_str(), None),
        };
        let key = match k {
            "-h" | "--help" => return Ok(Cli::Help),
            "-V" | "--version" => return Ok(Cli::Version),
            "--restore" => {
                restore = true;
                continue;
            }
            "--port" | "--http-port" => "port",
            "--ws-port" => "ws",
            "--host" => "host",
            "--pin" => "pin",
            "--scene" => "scene",
            "--audio" => "audio",
            "--root" => "root",
            "--data" => "data",
            "--cmd-port" => "cmd",
            "--synth-port" => "synth",
            _ => return Err(format!("unbekannte Option „{a}“ (stageserver --help zeigt alle)")),
        };
        let v = match inline {
            Some(v) => v,
            None => it.next().cloned().ok_or_else(|| format!("{k} braucht einen Wert"))?,
        };
        o.insert(key, v);
    }
    let pick = |k: &str, var: &str| o.get(k).cloned().or_else(|| envv(var));
    let port = |k: &str, var: &str, def: u16| -> Result<u16, String> {
        match pick(k, var) {
            None => Ok(def),
            Some(p) => p.parse::<u16>().ok().filter(|n| *n > 0).ok_or_else(|| format!("ungültiger Port „{p}“ für {k}")),
        }
    };
    let audio = pick("audio", "SC80_AUDIO").unwrap_or_else(|| if cfg!(target_os = "linux") { "pw" } else { "native" }.into());
    if !["pw", "jack", "native"].contains(&audio.as_str()) {
        return Err(format!("unbekannte Audio-Art „{audio}“ (pw, jack, native)"));
    }
    let root = PathBuf::from(o.get("root").cloned().unwrap_or_else(|| ".".into()));
    Ok(Cli::Run(Opt {
        data: o.get("data").map(PathBuf::from).unwrap_or_else(|| root.join("kerndata")),
        audio,
        restore: restore || envv("SC80_RESTORE").is_some_and(|v| v == "1"),
        cmd_port: port("cmd", "", 57150)?,
        synth_port: port("synth", "", 57140)?,
        scene: o.get("scene").cloned(),
        host: pick("host", "PULT_HOST").unwrap_or_else(|| "127.0.0.1".into()),
        http_port: port("port", "SC80_HTTP_PORT", 8080)?,
        ws_port: port("ws", "SC80_WS_PORT", 8765)?,
        pin: pick("pin", "PULT_PIN").unwrap_or_default(),
        backup: envv("SHOW_ROLE").is_some_and(|r| r == "backup"),
        primary: envv("SHOW_PRIMARY").unwrap_or_default(),
        takeover: envv("SHOW_TAKEOVER").and_then(|t| t.parse().ok()).unwrap_or(2.5),
        scsynth: envv("SC80_SCSYNTH").map(PathBuf::from).unwrap_or_else(bundled_scsynth),
        root,
    }))
}

fn options() -> Opt {
    let args: Vec<String> = env::args().skip(1).collect();
    match parse_args(&args, &|k| if k.is_empty() { None } else { env::var(k).ok() }) {
        Ok(Cli::Run(o)) => o,
        Ok(Cli::Help) => {
            print!("{HELP}");
            std::process::exit(0);
        }
        Ok(Cli::Version) => {
            println!("stageserver {}", env!("CARGO_PKG_VERSION"));
            std::process::exit(0);
        }
        Err(e) => {
            eprintln!("stageserver: {e}");
            std::process::exit(2);
        }
    }
}

/// `<Paket>/scsynth/scsynth[.exe]` neben `bin/` bzw. neben dem Programm (Windows-Installer)
fn bundled_scsynth() -> PathBuf {
    let exe = if cfg!(windows) { "scsynth.exe" } else { "scsynth" };
    if let Some(dir) = env::current_exe().ok().and_then(|e| e.parent().map(Path::to_path_buf)) {
        for c in [dir.join("scsynth").join(exe), dir.join("..").join("scsynth").join(exe)] {
            if c.is_file() {
                return c;
            }
        }
    }
    PathBuf::from("scsynth")
}

fn log(level: &str, text: &str) {
    eprintln!("[{level}] {text}");
}

fn abs(p: &Path) -> String {
    fs::canonicalize(p).unwrap_or_else(|_| p.to_path_buf()).to_string_lossy().to_string()
}

/// Namen, die zu Dateinamen werden
fn name_ok(n: &str) -> bool {
    stagecore::seq::name_ok(n)
}

// ---------------------------------------------------------------- Engine-Prozess
struct Engine {
    child: Child,
    sock: UdpSocket,
    /// Antworten, die beim Warten auf `/synced` ankamen
    pending: Vec<(String, Vec<Val>)>,
    sync_id: i32,
}

impl Engine {
    fn boot(opt: &Opt) -> Result<Engine, String> {
        let port = opt.synth_port.to_string();
        let args = ["-u", &port, "-o", &OUTS.to_string(), "-i", &INS.to_string(), "-z", "64", "-S", "48000",
                    "-m", "524288", "-n", "8192", "-w", "256", "-b", "2048", "-l", "4", "-R", "0"];
        let mut cmd = if opt.audio == "pw" {
            let mut c = Command::new("pw-jack");
            c.arg(&opt.scsynth);
            c
        } else {
            Command::new(&opt.scsynth)
        };
        // nicht von selbst an die Standard-Ausgabe hängen: die Verkabelung macht wire.rs
        for k in ["SC_JACK_DEFAULT_OUTPUTS", "SC_JACK_DEFAULT_INPUTS"] {
            if env::var(k).is_err() {
                cmd.env(k, "");
            }
        }
        cmd.args(args).stdin(Stdio::null()).stdout(Stdio::piped()).stderr(Stdio::piped());
        // scsynth soll nicht weiterlaufen, wenn der Wirt stirbt
        #[cfg(target_os = "linux")]
        unsafe {
            use std::os::unix::process::CommandExt;
            cmd.pre_exec(|| {
                libc::prctl(libc::PR_SET_PDEATHSIG, libc::SIGKILL);
                Ok(())
            });
        }
        let mut child = cmd.spawn().map_err(|e| format!("scsynth startet nicht: {e}"))?;
        for (name, pipe) in [("out", child.stdout.take().map(|p| Box::new(p) as Box<dyn std::io::Read + Send>)),
                             ("err", child.stderr.take().map(|p| Box::new(p) as Box<dyn std::io::Read + Send>))] {
            if let Some(p) = pipe {
                thread::spawn(move || {
                    for l in BufReader::new(p).lines().map_while(Result::ok) {
                        if !l.trim().is_empty() && !(name == "err" && l.contains("Bad file descriptor")) {
                            eprintln!("[engine] {l}");
                        }
                    }
                });
            }
        }
        let sock = UdpSocket::bind("127.0.0.1:0").map_err(|e| e.to_string())?;
        sock.connect(("127.0.0.1", opt.synth_port)).map_err(|e| e.to_string())?;
        sock.set_read_timeout(Some(Duration::from_millis(100))).ok();
        let mut e = Engine { child, sock, pending: Vec::new(), sync_id: 0 };
        // warten, bis scsynth antwortet
        let t0 = Instant::now();
        loop {
            if let Ok(Some(st)) = e.child.try_wait() {
                return Err(format!("scsynth endete beim Start ({st})"));
            }
            if t0.elapsed() > Duration::from_secs(20) {
                e.child.kill().ok();
                return Err("scsynth antwortet nicht".into());
            }
            e.sock.send(&osc::msg("/status", &[])).ok();
            let mut buf = [0u8; 65536];
            if let Ok(n) = e.sock.recv(&mut buf) {
                if buf[..n].starts_with(b"/status.reply") {
                    break;
                }
            }
        }
        e.sock.set_nonblocking(true).ok();
        e.send(&osc::msg("/notify", &[Arg::I(1)]));
        Ok(e)
    }

    fn send(&self, m: &[u8]) {
        if let Err(e) = self.sock.send(m) {
            if e.kind() != std::io::ErrorKind::ConnectionRefused {
                log("warn", &format!("Engine nicht erreichbar: {e}"));
            }
        }
    }

    /// alle bisher eingetroffenen Antworten
    fn replies(&mut self) -> Vec<(String, Vec<Val>)> {
        let mut out = std::mem::take(&mut self.pending);
        let mut buf = [0u8; 65536];
        while let Ok(n) = self.sock.recv(&mut buf) {
            out.extend(osc::unbundle(&buf[..n]).into_iter().filter_map(osc::decode));
        }
        out
    }

    /// warten, bis die Engine alles bisher Geschickte erledigt hat (Klänge laden, Definitionen lesen)
    fn sync(&mut self, max: Duration) -> bool {
        self.sync_id += 1;
        let id = self.sync_id as i64;
        self.send(&osc::msg("/sync", &[Arg::I(self.sync_id)]));
        let t0 = Instant::now();
        while t0.elapsed() < max {
            let got = self.replies();
            let mut done = false;
            for r in got {
                if r.0 == "/synced" && r.1.first() == Some(&Val::I(id)) {
                    done = true;
                } else {
                    self.pending.push(r);
                }
            }
            if done {
                return true;
            }
            if matches!(self.child.try_wait(), Ok(Some(_))) {
                return false;
            }
            thread::sleep(Duration::from_millis(2));
        }
        false
    }

    fn alive(&mut self) -> bool {
        matches!(self.child.try_wait(), Ok(None))
    }

    fn stop(&mut self) {
        self.send(&osc::msg("/quit", &[]));
        let t0 = Instant::now();
        while self.alive() && t0.elapsed() < Duration::from_millis(800) {
            thread::sleep(Duration::from_millis(20));
        }
        self.child.kill().ok();
        self.child.wait().ok();
    }
}

// ---------------------------------------------------------------- Wirt
struct Host {
    opt: Opt,
    desk: Desk,
    engine: Engine,
    start: Instant,
    /// NTP-Zeit (Sekunden seit 1900) zum Zeitpunkt `start`
    ntp0: f64,
    cmd: UdpSocket,
    defs: String,
    plugin_file: PathBuf,
    has_vst: bool,
    /// SC80_DEBUG=1: Antworten der Engine mitschreiben
    debug: bool,
    net: Net,
    /// zuletzt verschickte Meldungen, die neue Bedienplätze sofort bekommen (Adresse → Nachricht)
    sent: Vec<(String, String)>,
    cpu: f64,
    t_state: f64,
    t_slow: f64,
    t_show: f64,
    io: ShowIo,
    /// Show-Einstellungen, mit denen `io` zuletzt eingerichtet wurde
    io_cfg: String,
    t_scan: f64,
    /// Hauptrechner: angemeldete Backup-Rechner (Verbindung → Adresse ihres Pults)
    mirrors: HashMap<u64, String>,
    t_hb: f64,
    /// Backup: im Mitlauf
    standby: Arc<AtomicBool>,
    mirror_tx: Sender<MEv>,
    mirror_rx: Receiver<MEv>,
    /// Backup: Adresse des Hauptrechner-Pults
    primary_url: String,
}

enum Next {
    Run,
    Restart,
    Quit,
}

fn read(p: &Path) -> Result<String, String> {
    fs::read_to_string(p).map_err(|e| format!("{}: {e}", p.display()))
}

impl Host {
    fn now(&self) -> f64 {
        self.start.elapsed().as_secs_f64()
    }

    fn day_secs() -> f64 {
        // Ortszeit für Big Ben „jetzt“
        #[cfg(unix)]
        unsafe {
            let t = libc::time(std::ptr::null_mut());
            let mut tm: libc::tm = std::mem::zeroed();
            libc::localtime_r(&t, &mut tm);
            return (tm.tm_hour * 3600 + tm.tm_min * 60 + tm.tm_sec) as f64;
        }
        #[allow(unreachable_code)]
        {
            (SystemTime::now().duration_since(UNIX_EPOCH).map(|d| d.as_secs()).unwrap_or(0) % 86400) as f64
        }
    }

    /// Klang-Ebene mit allem, was aus Dateien kommt
    fn new_stage(opt: &Opt, defs: &str, plugin_file: &Path, now: f64) -> Result<(Stage, bool), String> {
        let layout = Layout::parse(&read(&opt.root.join("config/layout.json"))?)?;
        let mut st = Stage::new(layout, Config { spk_bus: 0, mon_bus: 22, first_private: OUTS + INS }, seed());
        st.set_library(&read(&opt.root.join("samples/lib/index.json"))?)?;
        if let Ok(x) = read(&opt.root.join("samples/extra.json")) {
            st.set_extra_samples(&x)?;
        }
        st.set_defs_info(defs)?;
        let has_vst = serde_json::from_str::<serde_json::Value>(defs).ok()
            .and_then(|v| v["vstIndex"].as_object().map(|m| !m.is_empty())).unwrap_or(false);
        st.set_fx_paths(None, Some(&plugin_file.to_string_lossy()));
        if let Ok(x) = read(plugin_file) {
            st.set_plugins(&x);
        }
        // eigene Hall-Presets: erst die des alten Pults, dann die hier gespeicherten
        for f in [opt.root.join("config/rooms.json"), opt.data.join("rooms.json")] {
            if let Ok(x) = read(&f) {
                st.set_rooms(&x).ok();
            }
        }
        st.set_rec_dir(Some(&abs(&opt.data.join("rec"))));
        st.set_state_fx_dir(Some(&abs(&opt.data.join("state/fx"))));
        st.set_wall_clock(Self::day_secs(), now);
        if let Ok(dir) = fs::read_dir(opt.root.join("scenes/kern")) {
            for f in dir.flatten().map(|f| f.path()).filter(|f| f.extension().is_some_and(|e| e == "json")) {
                if let (Some(name), Ok(json)) = (f.file_stem().and_then(|s| s.to_str()), read(&f)) {
                    st.set_scene(name, &json);
                }
            }
        }
        Ok((st, has_vst))
    }

    fn boot(opt: Opt) -> Result<Host, String> {
        for d in ["state/fx", "seq", "shows", "rec"] {
            fs::create_dir_all(opt.data.join(d)).map_err(|e| e.to_string())?;
        }
        let defs_dir = opt.root.join("engine/defs/out");
        let defs = read(&defs_dir.join("defs.json"))
            .map_err(|e| format!("{e} – erst die Klangdefinitionen bauen (engine/defs/build.scd)"))?;
        let plugin_file = PathBuf::from(abs(&opt.data.join("state"))).join("plugins.ini");
        // beim ersten Start Shows und Abläufe des alten Pults übernehmen (Kopie; das alte Pult behält seine)
        for d in ["shows", "seq"] {
            let empty = fs::read_dir(opt.data.join(d)).map(|mut x| x.next().is_none()).unwrap_or(false);
            if let (true, Ok(dir)) = (empty, fs::read_dir(opt.root.join(d))) {
                for f in dir.flatten().map(|f| f.path()).filter(|f| f.extension().is_some_and(|e| e == "json")) {
                    fs::copy(&f, opt.data.join(d).join(f.file_name().unwrap())).ok();
                }
            }
        }
        let net = Net::start(NetCfg { root: opt.root.clone(), host: opt.host.clone(), http_port: opt.http_port,
                                      ws_port: opt.ws_port, pin: opt.pin.clone() })?;
        if opt.host != "127.0.0.1" && env::var("SC80_MDNS").map(|v| v != "0").unwrap_or(true) {
            match find::announce(opt.http_port, opt.ws_port, !opt.pin.is_empty(), opt.backup) {
                // läuft in eigenen Threads weiter, bis der Server endet
                Ok(d) => std::mem::forget(d),
                Err(e) => log("warn", &format!("mDNS: {e}")),
            }
        }
        // SC80_WIRE=0: nichts verkabeln (stumm testen, Verkabelung von Hand)
        if opt.audio == "pw" && env::var("SC80_WIRE").map(|v| v != "0").unwrap_or(true) {
            let root = opt.root.clone();
            thread::spawn(move || loop {
                let n = net::read_layout(&root)["speakers"].as_array().map(|a| a.len()).unwrap_or(0);
                if let Err(e) = wire::apply(&root, n) {
                    log("warn", &format!("Verkabelung: {e}"));
                }
                thread::sleep(Duration::from_secs(2));
            });
        }
        let cmd = UdpSocket::bind(("127.0.0.1", opt.cmd_port)).map_err(|e| format!("Port {}: {e}", opt.cmd_port))?;
        cmd.set_nonblocking(true).ok();
        let engine = Engine::boot(&opt)?;
        let start = Instant::now();
        let ntp0 = SystemTime::now().duration_since(UNIX_EPOCH).unwrap().as_secs_f64() + 2208988800.0;
        let (stage, has_vst) = Self::new_stage(&opt, &defs, &plugin_file, 0.0)?;
        let mut desk = Desk::new(Layout::parse(&read(&opt.root.join("config/layout.json"))?)?,
                                 Config { spk_bus: 0, mon_bus: 22, first_private: OUTS + INS }, seed());
        desk.set_library(&read(&opt.root.join("samples/lib/index.json"))?)?;
        desk.stage = stage;
        if let Ok(dir) = fs::read_dir(opt.data.join("seq")) {
            for f in dir.flatten().map(|f| f.path()).filter(|f| f.extension().is_some_and(|e| e == "json")) {
                let name = f.file_stem().and_then(|s| s.to_str()).unwrap_or("").to_string();
                if let Err(e) = read(&f).and_then(|j| desk.set_seq(&name, &j)) {
                    log("warn", &format!("Ablauf {name} nicht lesbar: {e}"));
                }
            }
        }
        if let Ok(x) = read(&opt.root.join("config/midi.json")) {
            desk.set_midi_map(&x).ok();
        }
        desk.set_autosave(true);
        let io = ShowIo::new(if opt.host == "127.0.0.1" { "127.0.0.1" } else { "0.0.0.0" });
        let tracking = env::var("SC80_TRACKING").map(PathBuf::from).unwrap_or_else(|_| opt.root.join("config/tracking.json"));
        if let Ok(cfg) = read(&tracking).and_then(|t| serde_json::from_str::<Value>(&t).map_err(|e| e.to_string())) {
            if cfg["enabled"].as_bool().unwrap_or(false) {
                match psn::start(&cfg, io.sender()) {
                    Ok(info) => log("info", &info),
                    Err(e) => log("warn", &e),
                }
            }
        }
        let (mirror_tx, mirror_rx) = channel();
        let standby = Arc::new(AtomicBool::new(opt.backup && !opt.primary.is_empty()));
        let primary_url = if opt.primary.is_empty() { String::new() } else {
            let host = mirror::primary_addr(&opt.primary);
            let host = host.rsplit_once(':').map(|h| h.0).unwrap_or(&host).to_string();
            format!("http://{host}:{}", env::var("SHOW_PRIMARY_HTTP").ok().and_then(|p| p.parse().ok()).unwrap_or(opt.http_port))
        };
        let mut h = Host { opt, desk, engine, start, ntp0, cmd, defs, plugin_file, has_vst,
                              debug: env::var("SC80_DEBUG").is_ok(), net, sent: Vec::new(), cpu: 0.0,
                              t_state: 0.0, t_slow: 0.0, t_show: 0.0, io, io_cfg: String::new(), t_scan: 0.0,
                              mirrors: HashMap::new(), t_hb: 0.0, standby, mirror_tx, mirror_rx, primary_url };
        if let Ok(x) = read(&h.opt.data.join("shows/show.json")) {
            let now = h.now();
            if let Err(e) = h.desk.open_show(&x, "show", now) {
                log("warn", &format!("Show nicht lesbar: {e}"));
            }
        }
        let full = h.opt.restore;
        h.start_engine(full)?;
        h.configure_io();
        if h.standby.load(Ordering::Relaxed) {
            h.desk.runner.standby = true;
            h.follow();
        }
        Ok(h)
    }

    /// Klangdefinitionen laden, Engine-Struktur aufbauen, Sicherung einspielen
    fn start_engine(&mut self, restore_full: bool) -> Result<(), String> {
        self.engine.send(&osc::msg("/d_loadDir", &[Arg::S(&abs(&self.opt.root.join("engine/defs/out")))]));
        if !self.engine.sync(Duration::from_secs(20)) {
            return Err("Klangdefinitionen ließen sich nicht laden".into());
        }
        let now = self.now();
        self.desk.stage.start(now);
        if let Ok(x) = read(&self.opt.data.join("state/autosave.json")) {
            match self.desk.restore(&x, restore_full, now) {
                Ok(()) if restore_full => log("info", "Zustand wiederhergestellt"),
                Ok(()) => {}
                Err(e) => log("warn", &format!("Sicherung nicht lesbar: {e}")),
            }
        }
        if self.has_vst {
            self.desk.command("/vst/scan", &[], now);
        }
        if let (Some(s), false) = (self.opt.scene.clone(), restore_full) {
            self.desk.command("/scene/load", &[Val::S(s), Val::F(2.0)], now);
        }
        Ok(())
    }

    /// scsynth neu starten; Cue-Liste und Abläufe laufen weiter, die Klang-Ebene kommt aus der Sicherung
    fn restart_engine(&mut self) -> Result<(), String> {
        self.engine.stop();
        thread::sleep(Duration::from_millis(500));
        self.engine = Engine::boot(&self.opt)?;
        let now = self.now();
        let (stage, has_vst) = Self::new_stage(&self.opt, &self.defs, &self.plugin_file, now)?;
        self.desk.stage = stage;
        self.has_vst = has_vst;
        self.start_engine(true)?;
        self.desk.stage.graph.dirty = true;
        self.desk.stage.fx_dirty = true;
        Ok(())
    }

    // ------------------------------------------------------------ Show-Ein-/Ausgänge und Backup
    fn configure_io(&mut self) {
        let s = self.desk.runner.doc["settings"].clone();
        let sig = s.to_string();
        if sig != self.io_cfg {
            self.io_cfg = sig;
            for (level, text) in self.io.configure(&s) {
                self.show_log(level, &text);
            }
        }
    }

    fn io_events(&mut self, now: f64) {
        while let Ok(e) = self.io.rx.try_recv() {
            match e {
                Ev::Osc(addr) => self.desk.with_runner(now, |r| r.on_osc(&addr, now)),
                // nur an vorhandene Mikroports (ein Tracker ohne Mikroport ist in der Probe normal)
                Ev::Psn(mic, x, y) if self.desk.stage.has_obj(&format!("mic{mic}")) => {
                    self.desk.command(&format!("/mic/{mic}/pos"), &[Val::F(x), Val::F(y)], now)
                }
                Ev::Psn(..) => {}
                Ev::Midi { show, bytes } => {
                    let s = self.desk.runner.doc["settings"].clone();
                    for a in self.io.parse(show, &bytes, &s) {
                        match a {
                            Act::Fader(n, v) => self.desk.midi_cc(n, v, now),
                            Act::Remote(w, arg) => self.desk.with_runner(now, |r| r.on_remote(&w, &arg, now)),
                            Act::Trigger(k) => self.desk.with_runner(now, |r| r.on_trigger(&k, now)),
                            Act::Tc(f, t) => self.desk.with_runner(now, |r| r.on_timecode(f, &t, now)),
                        }
                    }
                }
            }
        }
        if now - self.t_scan >= 2.0 {
            self.t_scan = now;
            for (level, text) in self.io.scan() {
                self.show_log(level, &text);
            }
        }
    }

    /// Backup: Mitlauf am Hauptrechner starten
    fn follow(&mut self) {
        mirror::spawn(self.opt.primary.clone(), self.opt.pin.clone(), self.opt.http_port, self.opt.takeover,
                      self.standby.clone(), self.mirror_tx.clone());
    }

    fn takeover(&mut self, why: &str) {
        self.standby.store(false, Ordering::Relaxed);
        self.desk.runner.standby = false;
        self.show_log("err", &format!("BACKUP AKTIV – {why}"));
    }

    fn to_mirrors(&self, addr: &str, args: Vec<Value>) {
        if self.mirrors.is_empty() {
            return;
        }
        let m = msg(addr, args);
        for id in self.mirrors.keys() {
            self.net.send_to(*id, m.clone());
        }
    }

    fn mirror_events(&mut self, now: f64) {
        while let Ok(e) = self.mirror_rx.try_recv() {
            let text = |a: &[Value], i: usize| a.get(i).and_then(Value::as_str).unwrap_or("").to_string();
            match e {
                MEv::Seen(a) => self.show_log("info", &format!("Backup im Mitlauf am Hauptrechner {a}")),
                MEv::AuthFail => self.show_log("err", "Backup: PIN stimmt nicht mit dem Hauptrechner überein"),
                MEv::Lost => {
                    if self.standby.load(Ordering::Relaxed) {
                        self.takeover("Hauptrechner antwortet nicht");
                    }
                }
                MEv::Msg(_, _) if !self.standby.load(Ordering::Relaxed) => {}
                MEv::Msg(addr, a) => match addr.as_str() {
                    "/mirror/doc" => {
                        if let Err(e) = self.desk.runner.load_doc(&text(&a, 0)) {
                            log("warn", &format!("Backup: Show nicht lesbar: {e}"));
                        }
                    }
                    "/mirror/state" => {
                        if let Err(e) = self.desk.restore(&text(&a, 0), true, now) {
                            log("warn", &format!("Backup: Zustand nicht lesbar: {e}"));
                        }
                    }
                    "/mirror/cmd" => {
                        let (c, args) = (text(&a, 0), mirror::json_val(&text(&a, 1)));
                        self.desk.with_runner(now, |r| r.command(&c, &args, true, now));
                    }
                    "/mirror/eng" => {
                        let (c, args) = (text(&a, 0), mirror::json_val(&text(&a, 1)));
                        self.desk.command(&c, &args, now);
                    }
                    "/mirror/hb" => {
                        let ph = text(&a, 0);
                        let r = &mut self.desk.runner;
                        if r.active_ids().is_empty() && ph != r.playhead && r.cue(&ph).is_some() {
                            r.playhead = ph;
                        }
                    }
                    _ => {}
                },
            }
        }
    }

    /// Show-Zustand wie beim alten Pult: dazu Rolle, Gegenstellen, Ausgänge
    fn show_state(&self, now: f64) -> String {
        let mut v: Value = serde_json::from_str(&self.desk.runner.state_json(now)).unwrap_or(json!({}));
        v["role"] = json!(if self.opt.backup { "backup" } else { "main" });
        v["peers"] = json!(self.peers());
        v["out"] = self.io.status();
        v.to_string()
    }

    fn peers(&self) -> Vec<String> {
        if self.opt.backup {
            if self.primary_url.is_empty() { vec![] } else { vec![self.primary_url.clone()] }
        } else {
            let mut p: Vec<String> = self.mirrors.values().cloned().collect();
            p.sort();
            p.dedup();
            p
        }
    }

    fn net_msg(&mut self, id: u64, addr: String, args: Vec<Val>, now: f64) {
        let standby = self.standby.load(Ordering::Relaxed);
        match addr.as_str() {
            "/mirror/hello" if !self.opt.backup => {
                let ip = self.net.mark_mirror(id).unwrap_or_default();
                let port = match args.first() { Some(Val::I(p)) => *p, Some(Val::F(p)) => *p as i64, _ => self.opt.http_port as i64 };
                let url = format!("http://{ip}:{port}");
                self.show_log("info", &format!("Backup-Rechner verbunden: {url}"));
                self.mirrors.insert(id, url);
                let state = self.desk.stage.autosave_data(now).to_string();
                self.net.send_to(id, msg("/mirror/doc", vec![json!(self.desk.runner.doc_json())]));
                self.net.send_to(id, msg("/mirror/state", vec![json!(state)]));
                return;
            }
            "/show/takeover" => {
                if self.opt.backup && standby {
                    self.takeover("von Hand übernommen");
                }
                return;
            }
            "/show/standby" => {
                if self.opt.backup && !standby && !self.opt.primary.is_empty() {
                    self.standby.store(true, Ordering::Relaxed);
                    self.desk.runner.standby = true;
                    self.show_log("info", "Backup wieder im Mitlauf");
                    self.follow();
                }
                return;
            }
            _ => {}
        }
        if self.host_command(&addr, &args, false, now).is_some() {
            return;
        }
        if addr.starts_with("/show/") {
            self.desk.command(&addr, &args, now); // der Kern weist im Mitlauf selbst ab
        } else if standby && !addr.starts_with("/ui/") {
            self.show_log("warn", "Backup im Mitlauf: Bedienung am Hauptrechner (oder „Übernehmen“)");
        } else {
            self.desk.command(&addr, &args, now);
            self.to_mirrors("/mirror/eng", vec![json!(addr), json!(mirror::val_json(&args))]);
        }
    }

    // ------------------------------------------------------------ Bedienplätze
    fn names(dir: &Path) -> Vec<String> {
        let mut v: Vec<String> = fs::read_dir(dir).map(|d| {
            d.flatten().map(|f| f.path()).filter(|f| f.extension().is_some_and(|e| e == "json"))
                .filter_map(|f| f.file_stem().and_then(|s| s.to_str()).map(String::from)).collect()
        }).unwrap_or_default();
        v.sort();
        v
    }

    fn show_name(&self) -> String {
        self.desk.runner.doc["name"].as_str().unwrap_or("show").to_string()
    }

    fn show_list(&self) -> String {
        let mut v = Self::names(&self.opt.data.join("shows"));
        if v.is_empty() {
            v.push(self.show_name());
        }
        msg("/show/list", v.into_iter().map(|x| json!(x)).collect())
    }

    /// Meldung an alle, und für neue Bedienplätze merken
    fn publish(&mut self, addr: &str, text: String) {
        match self.sent.iter_mut().find(|s| s.0 == addr) {
            Some(s) if s.1 == text => return,
            Some(s) => s.1 = text.clone(),
            None => self.sent.push((addr.to_string(), text.clone())),
        }
        self.net.broadcast(&text);
    }

    fn publish_setup(&mut self) {
        let layout = net::read_layout(&self.opt.root);
        let library: Value = read(&self.opt.root.join("samples/lib/index.json")).ok()
            .and_then(|t| serde_json::from_str(&t).ok()).unwrap_or(Value::Null);
        let fx = self.desk.stage.fx_state();
        let all = ui::setup(&ui::SetupIn {
            layout: &layout, library: &library, scenes: Self::names(&self.opt.root.join("scenes/kern")),
            seqs: self.desk.seqs.names(), rooms: self.desk.stage.room_names(), inputs: INS, fx: self.has_vst,
            plugins: &fx["plugins"],
        });
        for (addr, text) in all {
            self.publish(addr, text);
        }
        self.publish("/state/room", msg("/state/room", vec![json!(self.desk.stage.room_json().to_string())]));
    }

    fn hello(&mut self, id: u64, now: f64) {
        for (_, text) in &self.sent {
            self.net.send_to(id, text.clone());
        }
        let g = &self.desk.stage.graph;
        self.net.send_to(id, msg("/graph/state", vec![json!(g.doc().to_string()), json!(g.tag)]));
        self.net.send_to(id, msg("/state/fx", vec![json!(self.desk.stage.fx_state()["chains"].to_string())]));
        self.net.send_to(id, msg("/show/doc", vec![json!(self.desk.runner.doc_json())]));
        self.net.send_to(id, self.show_list());
        self.net.send_to(id, msg("/show/state", vec![json!(self.show_state(now))]));
    }

    /// Zustand an die Bedienplätze: schnell laufender Teil alle 100 ms, Einrichtung jede Sekunde, Show alle 200 ms
    fn publish_state(&mut self, now: f64) {
        if now - self.t_slow >= 1.0 {
            self.t_slow = now;
            self.publish_setup();
            self.engine.send(&osc::msg("/status", &[]));
        }
        if now - self.t_state >= 0.1 && self.net.count() > 0 {
            self.t_state = now;
            let st: Value = serde_json::from_str(&self.desk.stage.state_json()).unwrap_or(Value::Null);
            for m in ui::state(&st, self.cpu) {
                self.net.broadcast(&m);
            }
            let io: Value = serde_json::from_str(&self.desk.io_state()).unwrap_or(Value::Null);
            self.net.broadcast(&ui::show_io(&io));
            let g = &mut self.desk.stage.graph;
            if g.dirty {
                g.dirty = false;
                let m = msg("/graph/state", vec![json!(g.doc().to_string()), json!(g.tag)]);
                self.net.broadcast(&m);
            }
            if self.desk.stage.fx_dirty {
                self.desk.stage.fx_dirty = false;
                let m = msg("/state/fx", vec![json!(self.desk.stage.fx_state()["chains"].to_string())]);
                self.net.broadcast(&m);
            }
            self.publish("/state/room", msg("/state/room", vec![json!(self.desk.stage.room_json().to_string())]));
        }
        if now - self.t_show >= 0.2 {
            self.t_show = now;
            let st = self.show_state(now);
            self.publish("/show/state", msg("/show/state", vec![json!(st)]));
            self.net.set_status(json!({"role": if self.opt.backup { "backup" } else { "main" },
                                       "standby": self.standby.load(Ordering::Relaxed), "peers": self.peers()}));
        }
        if now - self.t_hb >= 0.5 {
            self.t_hb = now;
            self.to_mirrors("/mirror/hb", vec![json!(self.desk.runner.playhead)]);
        }
    }

    fn show_log(&mut self, level: &str, text: &str) {
        log(level, text);
        self.net.broadcast(&msg("/show/log", vec![json!(level), json!(text)]));
    }

    fn save_show(&self) {
        self.write(&format!("shows/{}.json", self.show_name()), &self.desk.runner.doc_json());
    }

    /// Show-Dateien: öffnen, neu, speichern unter, löschen (Namen: Buchstaben, Ziffern, _ und -, höchstens 40)
    fn show_file(&mut self, what: &str, name: &str, now: f64) -> Result<(), String> {
        if name.is_empty() || name.len() > 40 || !name.chars().all(|c| c.is_ascii_alphanumeric() || c == '_' || c == '-') {
            return Err("Name: nur Buchstaben, Ziffern, _ und - (max. 40)".into());
        }
        let file = self.opt.data.join(format!("shows/{name}.json"));
        match what {
            "open" => {
                let json = read(&file).map_err(|_| format!("Show „{name}“ gibt es nicht"))?;
                self.desk.open_show(&json, name, now)?;
            }
            "new" => {
                if file.exists() {
                    return Err("Diese Show gibt es schon".into());
                }
                self.save_show();
                self.desk.open_show("{}", name, now)?;
            }
            "saveas" => {
                if file.exists() {
                    return Err("Diese Show gibt es schon".into());
                }
                self.save_show();
                self.desk.runner.doc["name"] = json!(name);
                self.save_show();
                let json = self.desk.runner.doc_json();
                self.desk.open_show(&json, name, now)?;
            }
            _ => {
                if name == self.show_name() {
                    return Err("Die geöffnete Show kann nicht gelöscht werden".into());
                }
                fs::remove_file(&file).map_err(|_| format!("Show „{name}“ gibt es nicht"))?;
                let l = self.show_list();
                self.net.broadcast(&l);
            }
        }
        Ok(())
    }

    fn send_events(&mut self, ev: Vec<Event>) {
        for e in ev {
            self.engine.send(&osc::bundle(self.ntp0 + e.t + LEAD, &[&e.msg]));
        }
    }

    fn host_command(&mut self, addr: &str, args: &[Val], local: bool, now: f64) -> Option<Next> {
        let text = |i: usize| match args.get(i) {
            Some(Val::S(s)) => s.clone(),
            Some(Val::I(i)) => i.to_string(),
            Some(Val::F(x)) => x.to_string(),
            None => String::new(),
        };
        match addr {
            "/quit" if local => return Some(Next::Quit),
            "/ui/hello" => {}
            "/ui/sync" => {
                self.desk.stage.graph.dirty = true;
                self.desk.stage.fx_dirty = true;
                self.sent.retain(|s| s.0 != "/state/room");
            }
            "/show/open" | "/show/new" | "/show/saveas" | "/show/delete" => {
                if let Err(e) = self.show_file(&addr[6..], &text(0), now) {
                    self.show_log("err", &e);
                }
            }
            "/room/save" => {
                let name = text(0);
                if name_ok(&name) {
                    let all = self.desk.stage.save_room(&name);
                    self.write("rooms.json", &all.to_string());
                    self.t_slow = 0.0;
                }
            }
            "/dump" if local => {
                println!("{{\"t\":{now:.3},\"stage\":{},\"io\":{},\"show\":{}}}", self.desk.stage.state_json(),
                         self.desk.io_state(), self.desk.runner.state_json(now));
            }
            "/scene/save" => {
                let name = text(0);
                if !name_ok(&name) {
                    log("warn", &format!("Szenen-Name {name} geht nicht"));
                    return Some(Next::Run);
                }
                let dir = self.opt.root.join("scenes/kern");
                let fx = dir.join(format!("{name}.fx"));
                fs::create_dir_all(&fx).ok();
                self.desk.stage.set_fx_paths(Some(&abs(&fx)), Some(&self.plugin_file.to_string_lossy()));
                self.desk.stage.write_presets(true, now);
                let json = self.desk.stage.scene_data(false).to_string();
                match fs::write(dir.join(format!("{name}.json")), &json) {
                    Ok(()) => {
                        self.desk.stage.set_scene(&name, &json);
                        self.desk.stage.set_current_scene(Some(&name));
                        log("info", &format!("Szene gespeichert: {name}"));
                        self.t_slow = 0.0;
                    }
                    Err(e) => log("warn", &format!("Szene {name} nicht gespeichert: {e}")),
                }
            }
            _ => return None,
        }
        Some(Next::Run)
    }

    fn write(&self, rel: &str, text: &str) {
        // erst daneben schreiben, dann umbenennen: nie eine halbe Datei
        let p = self.opt.data.join(rel);
        let tmp = p.with_extension("tmp");
        if let Err(e) = fs::write(&tmp, text).and_then(|_| fs::rename(&tmp, &p)) {
            log("warn", &format!("{} nicht geschrieben: {e}", p.display()));
        }
    }

    fn tick(&mut self) -> Next {
        let now = self.now();
        // Befehle der Bedienplätze
        let mut buf = [0u8; 65536];
        while let Ok((n, _)) = self.cmd.recv_from(&mut buf) {
            for m in osc::unbundle(&buf[..n]) {
                let Some((addr, args)) = osc::decode(m) else { continue };
                match self.host_command(&addr, &args, true, now) {
                    Some(Next::Run) => {}
                    Some(other) => return other,
                    None => self.desk.command(&addr, &args, now),
                }
            }
        }
        let mut next = Next::Run;
        while let Ok(m) = self.net.rx.try_recv() {
            match m {
                In::Hello(id) => self.hello(id, now),
                In::Msg(id, addr, args) => self.net_msg(id, addr, args, now),
                In::Bye(id) => {
                    if self.mirrors.remove(&id).is_some() {
                        self.show_log("warn", "Backup-Rechner getrennt");
                    }
                }
                In::LayoutReload => {
                    let r = read(&self.opt.root.join("config/layout.json")).and_then(|t| Layout::parse(&t))
                        .and_then(|l| self.desk.stage.set_layout(l, now));
                    if let Err(e) = r {
                        log("warn", &format!("Layout: {e}"));
                    }
                    self.t_slow = 0.0;
                }
                In::LayoutRebuild => {
                    // andere Lautsprecher: Klangdefinitionen neu bauen (sclang), dann Engine neu starten
                    log("info", "Layout mit anderen Lautsprechern: baue Klangdefinitionen neu");
                    let out = Command::new("sclang").arg(self.opt.root.join("engine/defs/build.scd"))
                        .env("QT_QPA_PLATFORM", "offscreen").current_dir(&self.opt.root).stdin(Stdio::null()).output();
                    match (out, read(&self.opt.root.join("engine/defs/out/defs.json"))) {
                        (Ok(o), Ok(d)) if o.status.success() => {
                            self.defs = d;
                            next = Next::Restart;
                        }
                        _ => log("fehler", "Klangdefinitionen ließen sich nicht bauen – Engine läuft mit dem alten Layout weiter"),
                    }
                }
                In::LibRescan => {
                    if let Err(e) = read(&self.opt.root.join("samples/lib/index.json")).and_then(|t| self.desk.set_library(&t)) {
                        log("warn", &format!("Klangbibliothek: {e}"));
                    }
                    self.t_slow = 0.0;
                }
            }
        }
        self.io_events(now);
        self.mirror_events(now);
        // Antworten der Engine
        for (addr, args) in self.engine.replies() {
            if self.debug && !addr.starts_with("/n_") && addr != "/meters" {
                log("engine→", &format!("{addr} {args:?}"));
            }
            match addr.as_str() {
                "/done" if matches!(args.first(), Some(Val::S(c)) if c.trim_start_matches('/') == "vst_search") => {
                    if let Ok(x) = read(&self.plugin_file) {
                        self.desk.stage.set_plugins(&x);
                        log("info", "Plugin-Liste gelesen");
                    }
                }
                "/fail" => log("warn", &format!("Engine: {args:?}")),
                "/meters" => {
                    // [Knoten, Kennung, Spitze, RMS, Spitze, RMS, …] → nur die Spitzen
                    let peaks: Vec<Value> = args.iter().skip(2).step_by(2).map(|v| match v {
                        Val::F(x) => json!((x * 10000.0).round() / 10000.0),
                        _ => json!(0),
                    }).collect();
                    self.net.broadcast(&msg("/meters", peaks));
                }
                "/status.reply" => {
                    if let Some(Val::F(c)) = args.get(5) {
                        self.cpu = *c;
                    }
                }
                _ => self.desk.engine_reply(&addr, &args, now),
            }
        }
        let ev = self.desk.advance(now);
        // Klänge zuerst laden und abwarten, sonst spielt der erste Einsatz einen leeren Puffer
        let loads = self.desk.take_loads();
        if !loads.is_empty() {
            for l in &loads {
                let p = abs(&self.opt.root.join("samples/lib").join(&l.file));
                self.engine.send(&osc::msg("/b_allocReadChannel",
                                           &[Arg::I(l.buf), Arg::S(&p), Arg::I(0), Arg::I(0), Arg::I(l.channel)]));
            }
            if !self.engine.sync(Duration::from_secs(30)) {
                log("warn", "Klänge laden dauert zu lange");
            }
        }
        self.send_events(ev);
        for o in self.desk.take_ext() {
            match o {
                Out::Log { level, text } => self.show_log(&level, &text),
                Out::Added { id, tag } => self.net.broadcast(&msg("/show/added", vec![json!(id), json!(tag)])),
                Out::Osc { host, port, addr, args } => {
                    let a: Vec<Arg> = args.iter().map(|v| match v {
                        Val::I(i) => Arg::I(*i as i32),
                        Val::F(x) => Arg::F(*x as f32),
                        Val::S(s) => Arg::S(s),
                    }).collect();
                    if let Err(e) = self.cmd.send_to(&osc::msg(&addr, &a), (host.as_str(), port)) {
                        log("warn", &format!("OSC an {host}:{port}: {e}"));
                    }
                }
                Out::Midi { bytes } => {
                    if !self.io.send_midi(&bytes) {
                        log("warn", "MIDI: kein Ausgang gewählt oder gefunden");
                    }
                }
                Out::Mirror { addr, args } => self.to_mirrors("/mirror/cmd", vec![json!(addr), json!(mirror::val_json(&args))]),
                Out::Engine { .. } => {}
            }
        }
        for j in self.desk.take_host() {
            match j {
                HostJob::SaveSeq { name, json } => {
                    self.write(&format!("seq/{name}.json"), &json);
                    self.t_slow = 0.0;
                }
                HostJob::DeleteSeq { name } => {
                    fs::remove_file(self.opt.data.join(format!("seq/{name}.json"))).ok();
                    self.t_slow = 0.0;
                }
                HostJob::Autosave { json } => self.write("state/autosave.json", &json),
                HostJob::Restart => next = Next::Restart,
            }
        }
        if self.desk.runner.take_dirty().0 {
            self.save_show();
            self.net.broadcast(&msg("/show/doc", vec![json!(self.desk.runner.doc_json())]));
            let l = self.show_list();
            self.net.broadcast(&l);
            self.to_mirrors("/mirror/doc", vec![json!(self.desk.runner.doc_json())]);
            self.configure_io();
        }
        self.publish_state(now);
        if !self.engine.alive() {
            log("warn", "scsynth ist weg – Neustart mit letztem Zustand");
            next = Next::Restart;
        }
        next
    }
}

fn seed() -> u64 {
    SystemTime::now().duration_since(UNIX_EPOCH).map(|d| d.as_nanos() as u64).unwrap_or(1872)
}

fn main() {
    let opt = options();
    let mut h = match Host::boot(opt) {
        Ok(h) => h,
        Err(e) => {
            log("fehler", &e);
            std::process::exit(1);
        }
    };
    log("info", &format!("bereit – Pult: http://{}:{} · Befehle als OSC an 127.0.0.1:{}",
                         if h.opt.host == "127.0.0.1" { "localhost" } else { h.opt.host.as_str() }, h.opt.http_port, h.opt.cmd_port));
    let mut fails = 0;
    loop {
        let t0 = Instant::now();
        match h.tick() {
            Next::Run => {}
            Next::Quit => break,
            Next::Restart => {
                // nicht endlos neu starten, wenn scsynth gar nicht mehr hochkommt
                while let Err(e) = h.restart_engine() {
                    fails += 1;
                    log("fehler", &format!("Neustart misslungen ({fails}): {e}"));
                    if fails >= 5 {
                        std::process::exit(1);
                    }
                    thread::sleep(Duration::from_secs(2));
                }
                fails = 0;
            }
        }
        if let Some(rest) = TICK.checked_sub(t0.elapsed()) {
            thread::sleep(rest);
        }
    }
    h.engine.stop();
}

#[cfg(test)]
mod cli_tests {
    use super::*;

    fn run(args: &[&str], env: &[(&str, &str)]) -> Result<Cli, String> {
        let a: Vec<String> = args.iter().map(|s| s.to_string()).collect();
        let e: HashMap<String, String> = env.iter().map(|(k, v)| (k.to_string(), v.to_string())).collect();
        parse_args(&a, &|k| e.get(k).cloned())
    }

    fn opt(args: &[&str], env: &[(&str, &str)]) -> Opt {
        match run(args, env) {
            Ok(Cli::Run(o)) => o,
            Ok(_) => panic!("Hilfe statt Start"),
            Err(e) => panic!("{e}"),
        }
    }

    #[test]
    fn ports_und_hilfe() {
        let o = opt(&[], &[]);
        assert_eq!((o.http_port, o.ws_port, o.host.as_str()), (8080, 8765, "127.0.0.1"));
        let o = opt(&["--port", "9000", "--ws-port=9001", "--host", "0.0.0.0", "--pin", "12", "--restore"], &[]);
        assert_eq!((o.http_port, o.ws_port, o.host.as_str(), o.pin.as_str(), o.restore), (9000, 9001, "0.0.0.0", "12", true));
        // Option geht vor Umgebung, Umgebung vor Vorgabe
        assert_eq!(opt(&["--port", "9100"], &[("SC80_HTTP_PORT", "9200")]).http_port, 9100);
        assert_eq!(opt(&[], &[("SC80_HTTP_PORT", "9200")]).http_port, 9200);
        assert!(matches!(run(&["--help"], &[]), Ok(Cli::Help)));
        assert!(matches!(run(&["-h"], &[]), Ok(Cli::Help)));
        assert!(matches!(run(&["--version"], &[]), Ok(Cli::Version)));
        // Fehler statt stillem Übergehen
        assert!(run(&["--prot", "1"], &[]).err().unwrap_or_default().contains("unbekannte Option"));
        assert!(run(&["--port"], &[]).err().unwrap_or_default().contains("braucht einen Wert"));
        assert!(run(&["--port", "abc"], &[]).err().unwrap_or_default().contains("ungültiger Port"));
        assert!(run(&["--port", "0"], &[]).is_err());
        assert!(run(&["--audio", "alsa"], &[]).is_err());
        assert_eq!(opt(&["--scene", "hafen", "--data", "/tmp/x"], &[]).scene.as_deref(), Some("hafen"));
    }
}
