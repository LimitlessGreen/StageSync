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
//! state/session.json (offene Show, Zeiger, Sperre), seq/<name>.json, shows/<name>.json (frühere Stände in
//! shows/.verlauf/), soundcheck.json (siehe `soundcheck.rs`), media/ (Audio-Dateien der Cues, siehe `media.rs`), logs/<Tag>.log, rec/. Endet scsynth, startet der Wirt es neu und spielt die Sicherung ein.
//! Beim Start öffnet er die Show, die zuletzt offen war.

mod find;
mod media;
mod mirror;
mod net;
mod psn;
mod record;
mod showio;
mod soundcheck;
mod ui;
mod update;
mod venue;
mod video;
mod wing;
mod wire;

use chrono::{Datelike, Local, Timelike};
use media::Media;
use mirror::MEv;
use record::{Journal, Session};
use showio::{Act, Ev, ShowIo};
use std::collections::HashMap;
use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::mpsc::{channel, Receiver, Sender};
use std::sync::{Arc, Mutex};

use net::{msg, In, Net, NetCfg};
use serde_json::{json, Value};
use stagecore::desk::{self, Desk, HostJob};
use stagecore::osc::{self, Arg};
use stagecore::show::{Kind, Out, Val};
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
/// Doppel-GO-Schutz, wenn die Show nichts einstellt (s)
const GO_LOCK: f64 = 0.3;
/// Mindestabstand zwischen zwei aufgehobenen Ständen einer Show beim Bearbeiten (s)
const VERSION_GAP: f64 = 180.0;
/// So alt darf der Stand höchstens sein, auf den hin ein Bedienplatz GO drückt (s)
const GO_AGE: f64 = 2.5;

/// Strg+C bzw. SIGTERM: geordnet beenden (Engine stoppen, Sitzung als sauber beendet vermerken)
static QUIT: AtomicBool = AtomicBool::new(false);

#[cfg(unix)]
fn catch_signals() {
    extern "C" fn on(_: libc::c_int) {
        QUIT.store(true, Ordering::Relaxed);
    }
    let f = on as extern "C" fn(libc::c_int);
    unsafe {
        libc::signal(libc::SIGINT, f as libc::sighandler_t);
        libc::signal(libc::SIGTERM, f as libc::sighandler_t);
    }
}
#[cfg(not(unix))]
fn catch_signals() {}

/// Im Show-Modus gesperrt: alles, was Show, Szenen oder Abläufe dauerhaft ändert. Regler und Fahren bleiben frei.
fn needs_unlock(addr: &str) -> bool {
    matches!(addr, "/show/open" | "/show/new" | "/show/saveas" | "/show/delete" | "/show/restore" | "/scene/save" | "/room/save"
                   | "/seq/rec" | "/seq/delete")
}

struct Opt {
    root: PathBuf,
    data: PathBuf,
    /// Layout, Szenen, Klänge (siehe `venue.rs`); ohne Angabe der Programmordner
    venue: PathBuf,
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
  --venue <ordner>    Ordner des Spielorts: Layout, Szenen, Klänge (Standard: wie --root)
  --cmd-port <n>      OSC-Befehlsport (57150)
  --synth-port <n>    Port für scsynth (57140)
  -h, --help          diese Hilfe
  -V, --version       Version

Weitere Umgebungsvariablen:
  SC80_SCSYNTH (Pfad zu scsynth), SC80_MDNS=0 (nicht im Netz ankündigen), SC80_WIRE=0 (nicht verkabeln),
  SC80_TRACKING (andere Tracking-Datei), SC80_DEBUG=1, SC80_RESTORE=1,
  SC80_STAGEVIDEO (Pfad zu stagevideo, 0 = nie selbst starten),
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
            "--venue" => "venue",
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
        venue: o.get("venue").map(PathBuf::from).unwrap_or_else(|| root.clone()),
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
            println!("stageserver {}", stageupdate::VERSION);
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
            if t0.elapsed() > Duration::from_secs(20) || QUIT.load(Ordering::Relaxed) {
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

    /// Marke setzen: `/synced` mit dieser Nummer kommt, wenn alles bisher Geschickte erledigt ist
    fn mark(&mut self) -> i32 {
        self.sync_id += 1;
        self.send(&osc::msg("/sync", &[Arg::I(self.sync_id)]));
        self.sync_id
    }

    /// warten, bis die Engine alles bisher Geschickte erledigt hat (Klänge laden, Definitionen lesen)
    fn sync(&mut self, max: Duration) -> bool {
        let id = self.mark();
        self.wait(id, max)
    }

    fn wait(&mut self, id: i32, max: Duration) -> bool {
        let id = id as i64;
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
    defs_dir: PathBuf,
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
    journal: Journal,
    /// zuletzt geschriebene Sitzung
    session: Session,
    /// wann zuletzt ein früherer Stand der Show aufgehoben wurde
    t_version: f64,
    /// Prüfung der Cue-Liste: nächster Lauf
    t_check: f64,
    /// letzter gemeldeter Schreibfehler
    write_err: String,
    media: Media,
    /// zuletzt übernommener Stand der Audio-Dateien
    media_rev: u64,
    /// Puffer, die scsynth gerade lädt: (Nummer des `/sync` danach, Puffer)
    loading: Vec<(i32, i32)>,
    t_loading: f64,
    /// Backup: Audio-Dateien werden gerade geholt
    fetching: Arc<Mutex<()>>,
    /// Backup: laufende Dateien des Hauptrechners, sobald sie hier bereitliegen (Stand, Zeit)
    join: Option<(Vec<stagecore::show::Saved>, f64)>,
    t_clock: i64,
    t_play: f64,
    video: video::Video,
    previews: Arc<video::Previews>,
    t_video: f64,
    check: soundcheck::Soundcheck,
    web: Arc<soundcheck::Web>,
    t_live: f64,
    update: update::Updater,
    /// Hauptrechner: Name und Version der Backup-Rechner
    backups: HashMap<u64, Value>,
    /// mit der eingestellten Version neu starten
    restart: bool,
}

enum Next {
    Run,
    /// Ton-Engine neu starten
    Restart,
    /// Server in der eingestellten Version neu starten
    Update,
    Quit,
}

fn read(p: &Path) -> Result<String, String> {
    fs::read_to_string(p).map_err(|e| format!("{}: {e}", p.display()))
}

impl Host {
    fn now(&self) -> f64 {
        self.start.elapsed().as_secs_f64()
    }

    /// Ortszeit für Big Ben „jetzt“
    fn day_secs() -> f64 {
        Local::now().num_seconds_from_midnight() as f64
    }

    /// Klang-Ebene mit allem, was aus Dateien kommt
    fn new_stage(opt: &Opt, defs: &str, plugin_file: &Path, now: f64) -> Result<(Stage, bool), String> {
        let layout = Layout::parse(&read(&opt.venue.join("config/layout.json"))?)?;
        let mut st = Stage::new(layout, Config { spk_bus: 0, mon_bus: 22, first_private: OUTS + INS }, seed());
        st.set_library(&read(&opt.venue.join("samples/lib/index.json"))?)?;
        if let Ok(x) = read(&opt.venue.join("samples/extra.json")) {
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
        for f in [opt.venue.join("config/rooms.json"), opt.data.join("rooms.json")] {
            if let Ok(x) = read(&f) {
                st.set_rooms(&x).ok();
            }
        }
        st.set_rec_dir(Some(&abs(&opt.data.join("rec"))));
        st.set_state_fx_dir(Some(&abs(&opt.data.join("state/fx"))));
        st.set_wall_clock(Self::day_secs(), now);
        if let Ok(dir) = fs::read_dir(opt.venue.join("scenes/kern")) {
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
        let (mut notes, version) = (Vec::new(), stageupdate::VERSION);
        if opt.venue != opt.root {
            match venue::keep_copy(&opt.data, &opt.venue, version, &Local::now().format("%Y-%m-%d_%H-%M-%S").to_string()) {
                Ok(None) => {}
                Ok(Some(n)) => notes.push(("info", format!("Neue Version {version}: Stand von vorher liegt in sicherungen/{n}"))),
                Err(e) => notes.push(("err", e)),
            }
            venue::fill(&opt.root, &opt.venue)?;
        }
        let (defs_dir, note) = venue::defs(&opt.root, &opt.venue);
        notes.extend(note);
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
        let media = Media::open(&opt.data);
        let start = Instant::now();
        let previews = Arc::new(video::Previews::default());
        let web = Arc::new(soundcheck::Web::default());
        let net = Net::start(NetCfg { check: web.clone(), media: media.files(), start, previews: previews.clone(), root: opt.root.clone(), venue: opt.venue.clone(), host: opt.host.clone(), http_port: opt.http_port,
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
            let root = opt.venue.clone();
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
        let ntp0 = SystemTime::now().duration_since(UNIX_EPOCH).unwrap().as_secs_f64() + 2208988800.0 - start.elapsed().as_secs_f64();
        let (stage, has_vst) = Self::new_stage(&opt, &defs, &plugin_file, 0.0)?;
        let mut desk = Desk::new(Layout::parse(&read(&opt.venue.join("config/layout.json"))?)?,
                                 Config { spk_bus: 0, mon_bus: 22, first_private: OUTS + INS }, seed());
        desk.set_library(&read(&opt.venue.join("samples/lib/index.json"))?)?;
        desk.stage = stage;
        if let Ok(dir) = fs::read_dir(opt.data.join("seq")) {
            for f in dir.flatten().map(|f| f.path()).filter(|f| f.extension().is_some_and(|e| e == "json")) {
                let name = f.file_stem().and_then(|s| s.to_str()).unwrap_or("").to_string();
                if let Err(e) = read(&f).and_then(|j| desk.set_seq(&name, &j)) {
                    log("warn", &format!("Ablauf {name} nicht lesbar: {e}"));
                }
            }
        }
        if let Ok(x) = read(&opt.venue.join("config/midi.json")) {
            desk.set_midi_map(&x).ok();
        }
        desk.set_autosave(true);
        let io = ShowIo::new(if opt.host == "127.0.0.1" { "127.0.0.1" } else { "0.0.0.0" });
        let tracking = env::var("SC80_TRACKING").map(PathBuf::from).unwrap_or_else(|_| opt.venue.join("config/tracking.json"));
        if let Ok(cfg) = read(&tracking).and_then(|t| serde_json::from_str::<Value>(&t).map_err(|e| e.to_string())) {
            if cfg["enabled"].as_bool().unwrap_or(false) {
                match psn::start(&cfg, io.sender()) {
                    Ok(info) => log("info", &info),
                    Err(e) => log("warn", &e),
                }
            }
        }
        let (mirror_tx, mirror_rx) = channel();
        let journal = Journal::new(&opt.data);
        let standby = Arc::new(AtomicBool::new(opt.backup && !opt.primary.is_empty()));
        let primary_url = if opt.primary.is_empty() { String::new() } else {
            let host = mirror::primary_addr(&opt.primary);
            let host = host.rsplit_once(':').map(|h| h.0).unwrap_or(&host).to_string();
            format!("http://{host}:{}", env::var("SHOW_PRIMARY_HTTP").ok().and_then(|p| p.parse().ok()).unwrap_or(opt.http_port))
        };
        let data = opt.data.clone();
        let video = video::Video::new(&opt.data);
        let check = soundcheck::Soundcheck::new(&opt.data);
        let mut h = Host { check, web, t_live: 0.0, video, previews, t_video: 0.0, opt, desk, engine, start, ntp0, cmd, defs, defs_dir, plugin_file, has_vst, update: update::Updater::new(&data), backups: HashMap::new(), restart: false,
                              debug: env::var("SC80_DEBUG").is_ok(), net, sent: Vec::new(), cpu: 0.0,
                              t_state: 0.0, t_slow: 0.0, t_show: 0.0, io, io_cfg: String::new(), t_scan: 0.0,
                              mirrors: HashMap::new(), t_hb: 0.0, standby, mirror_tx, mirror_rx, primary_url,
                              journal, session: Session::default(), t_version: f64::NEG_INFINITY, t_check: 0.0,
                              write_err: String::new(), media, media_rev: 0, loading: Vec::new(), t_loading: 0.0,
                              fetching: Arc::new(Mutex::new(())), join: None, t_clock: -1, t_play: 0.0 };
        h.desk.runner.go_lock = GO_LOCK;
        h.show_log("info", &format!("Server gestartet (Version {})", stageupdate::VERSION));
        for (level, text) in notes {
            h.show_log(level, &text);
        }
        let fallback = h.update.fallback();
        if !fallback.is_empty() {
            h.show_log("err", &fallback);
        }
        let full = h.opt.restore;
        let session = h.opt.data.join("state/session.json");
        let (age, was) = (record::session_age(&session), Session::read(&session));
        h.take_media(0.0);
        h.open_last(full);
        h.start_engine(full)?;
        if let (true, Some(age), Some((s, true))) = (full, age, was) {
            h.resume_files(&s, age);
        }
        h.configure_io();
        if h.standby.load(Ordering::Relaxed) {
            h.desk.runner.standby = true;
            h.follow();
        }
        Ok(h)
    }

    /// Die zuletzt offene Show öffnen. Nach einem Abbruch mitten im Betrieb steht der Zeiger wieder da, wo er war.
    fn open_last(&mut self, restore: bool) {
        let ses = Session::read(&self.opt.data.join("state/session.json"));
        let have = Self::names(&self.opt.data.join("shows"));
        let mut try_open: Vec<String> = ses.iter().map(|(s, _)| s.show.clone()).filter(|n| have.contains(n)).collect();
        try_open.extend(have.iter().filter(|n| *n == "show").cloned());
        let now = self.now();
        for name in try_open {
            match read(&self.opt.data.join(format!("shows/{name}.json"))).and_then(|x| self.desk.open_show(&x, &name, now)) {
                Ok(()) => {
                    self.keep_version(now);
                    break;
                }
                Err(e) => self.show_log("err", &format!("Show „{name}“ nicht lesbar: {e}")),
            }
        }
        let Some((s, broken)) = ses.filter(|(s, _)| s.show == self.show_name()) else { return };
        self.desk.runner.locked = s.locked;
        if !(broken || restore) || (self.desk.runner.cue(&s.playhead).is_none() && !s.playhead.is_empty()) {
            return;
        }
        let nr = self.desk.runner.cue(&s.playhead).and_then(|c| c["number"].as_str()).unwrap_or("").to_string();
        self.desk.runner.playhead = s.playhead;
        let at = if nr.is_empty() { "am Ende der Liste".into() } else { format!("wieder auf Cue {nr}") };
        if !broken {
            return; // geplanter Neustart, etwa nach einem Update
        }
        self.show_log("warn", &format!("Server wurde unterbrochen – Zeiger steht {at}{}",
                                       if restore { "" } else { "; laufende Klänge wurden nicht fortgesetzt" }));
    }

    /// Nach einem Absturz mit `--restore`: Audio-Dateien dort fortsetzen, wo sie jetzt wären
    fn resume_files(&mut self, s: &Session, age: f64) {
        if s.show != self.show_name() || (s.playing.is_empty() && s.pics.as_array().is_none_or(|p| p.is_empty())) {
            return;
        }
        self.load_now();
        let now = self.now();
        let n = s.playing.iter().filter(|p| self.desk.with_runner(now, |r| r.resume_file(p, age + now, now))).count();
        if n > 0 {
            self.show_log("info", &format!("{n} laufende Datei(en) fortgesetzt"));
        }
        self.desk.with_runner(now, |r| r.resume_pics(&s.pics, age + now, now));
    }

    /// Audio-Dateien an den Kern melden, wenn sich im Ordner etwas getan hat
    fn take_media(&mut self, now: f64) {
        let rev = self.media.rev();
        if rev == self.media_rev {
            return;
        }
        self.media_rev = rev;
        let ready: Vec<desk::Media> = self.media.items().iter().filter(|(_, i)| !i.file.is_empty())
            .map(|(k, i)| desk::Media {
                name: k.clone(), path: self.media.ready(i), stereo: i.channels > 1, seconds: i.seconds,
                kind: Kind { pic: i.pic.is_some(), still: i.pic.as_ref().is_some_and(|p| p.still), sound: i.channels > 0 },
            }).collect();
        self.desk.set_media(&ready, now);
        self.desk.preload();
        self.t_check = 0.0;
        self.t_loading = 0.0;
        self.want_media();
        self.to_mirrors("/mirror/media", vec![json!(self.media_sizes()), json!(self.opt.http_port)]);
        self.to_players("/video/media", vec![json!(self.video_media())]);
        self.video.last.clear();
    }

    /// Fassungen mit gleicher Tonhöhe bestellen, die die Show braucht
    fn want_media(&self) {
        for (n, r) in self.desk.runner.wanted() {
            self.media.stretch(&n, r);
        }
    }

    /// Ladeaufträge an scsynth geben, ohne auf sie zu warten
    fn send_loads(&mut self) {
        for l in self.desk.take_loads() {
            // absolute Pfade (Audio-Dateien) ersetzen den Ordner der Klangbibliothek
            let p = abs(&self.opt.venue.join("samples/lib").join(&l.file));
            self.engine.send(&osc::msg("/b_allocReadChannel",
                                       &[Arg::I(l.buf), Arg::S(&p), Arg::I(0), Arg::I(0), Arg::I(l.channel)]));
            let id = self.engine.mark();
            self.loading.push((id, l.buf));
        }
    }

    /// alles laden und darauf warten (Neustart)
    fn load_now(&mut self) {
        self.send_loads();
        if !self.loading.is_empty() && !self.engine.sync(Duration::from_secs(120)) {
            self.show_log("warn", "Klänge laden dauert zu lange");
        }
        self.loading.clear();
    }

    /// Klangdefinitionen laden, Engine-Struktur aufbauen, Sicherung einspielen
    fn start_engine(&mut self, restore_full: bool) -> Result<(), String> {
        self.engine.send(&osc::msg("/d_loadDir", &[Arg::S(&abs(&self.defs_dir))]));
        if !self.engine.sync(Duration::from_secs(20)) {
            return Err("Klangdefinitionen ließen sich nicht laden".into());
        }
        let now = self.now();
        self.desk.stage.start(now);
        if let Ok(x) = read(&self.opt.data.join("state/autosave.json")) {
            match self.desk.restore(&x, restore_full, now) {
                Ok(()) if restore_full => self.show_log("info", "Zustand wiederhergestellt"),
                Ok(()) => {}
                Err(e) => self.show_log("warn", &format!("Sicherung nicht lesbar: {e}")),
            }
        }
        if self.has_vst {
            self.desk.command("/vst/scan", &[], now);
        }
        if let (Some(s), false) = (self.opt.scene.clone(), restore_full) {
            self.desk.command("/scene/load", &[Val::S(s), Val::F(2.0)], now);
        }
        self.check.engine_ready();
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
        self.loading.clear();
        self.media_rev = 0;
        self.take_media(now);
        self.load_now(); // erst laden, dann weiterspielen – sonst hinkt der Ton der Liste hinterher
        self.start_engine(true)?;
        self.show_log("info", "Ton-Engine läuft wieder");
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

    fn to_players(&self, addr: &str, args: Vec<Value>) {
        if self.video.players.is_empty() {
            return;
        }
        let m = msg(addr, args);
        for id in self.video.players.keys() {
            self.net.send_to(*id, m.clone());
        }
    }

    /// Filme und Bilder für die Bildrechner: Name → Stand und Bildformat
    fn video_media(&self) -> String {
        // nur was die offene Show braucht: der Ordner gilt für alle Shows, und ferne Bildrechner holen alles hier Genannte
        let used: Vec<&str> = self.desk.runner.doc["cues"].as_array().into_iter().flatten()
            .filter(|c| c["type"] == "video").filter_map(|c| c["src"].as_str()?.strip_prefix("file:")).collect();
        let m: serde_json::Map<String, Value> = self.media.items().iter().filter(|(k, _)| used.contains(&k.as_str())).filter_map(|(k, i)| {
            let p = i.pic.as_ref()?;
            Some((k.clone(), json!({"stamp": i.stamp, "sec": i.seconds, "w": p.w, "h": p.h, "fps": p.fps, "still": p.still,
                                    "alpha": p.alpha, "matrix": p.matrix, "hdr": p.hdr})))
        }).collect();
        Value::Object(m).to_string()
    }

    fn video_rig(&self) -> Value {
        let mut r = self.video.rig.clone();
        r["lead"] = json!(LEAD);
        // Bildrechner schalten bei Ausfall dorthin um
        r["peers"] = json!(self.mirrors.values().cloned().collect::<Vec<_>>());
        r["http"] = json!(self.opt.http_port);
        r
    }

    /// Frei für ein Update: kein Show-Modus, und nichts läuft
    fn free(&self) -> bool {
        !self.desk.runner.locked && self.desk.runner.active_ids().is_empty()
    }

    fn update_msg(&mut self, what: &str, args: &[Val], now: f64) {
        if what != "auto" && !self.free() {
            let why = if self.desk.runner.locked { "Show-Modus" } else { "Es laufen noch Cues" };
            return self.show_log("warn", &format!("{why}: Updates sind gesperrt"));
        }
        match what {
            "auto" => self.update.set_auto(args.first() != Some(&Val::I(0))),
            "check" => self.update.check(false),
            "install" => self.update.install(vec![stageupdate::Source::Web]),
            "back" => match self.update.back() {
                Ok(v) => self.leave(&format!("Zurück zu Version {v}")),
                Err(e) => self.show_log("err", &e),
            },
            // [Name]: Backup- oder Bildrechner
            "machine" => {
                let Some(Val::S(name)) = args.first() else { return };
                let all = self.video.players.iter().map(|p| (p, "/video/update")).chain(self.backups.iter().map(|p| (p, "/mirror/update")));
                let hit: Vec<(u64, &str, String)> = all.filter(|((_, m), _)| m["name"] == name.as_str() && m["upd"] == true)
                    .map(|((id, m), addr)| (*id, addr, m["version"].as_str().unwrap_or("").to_string())).collect();
                for (id, addr, version) in hit {
                    self.net.send_to(id, msg(addr, vec![json!(self.opt.http_port)]));
                    self.update.ask(name, &version, now);
                }
            }
            _ => {}
        }
        self.t_slow = 0.0;
    }

    /// Server gleich in einer anderen Version neu starten; der Backup soll deshalb nicht übernehmen
    fn leave(&mut self, text: &str) {
        self.show_log("info", &format!("{text} – der Server startet neu"));
        self.to_mirrors("/mirror/hold", vec![json!(90)]);
        thread::sleep(Duration::from_millis(300)); // Meldungen noch hinausschicken
        self.restart = true;
    }

    fn run_update(&mut self, now: f64) {
        let free = self.free();
        self.update.tick(now, free);
        if !self.update.due() {
            return;
        }
        if !free {
            self.update.forget_go();
            return self.show_log("warn", "Update ist geladen, wartet aber: Show-Modus ist an oder Cues laufen");
        }
        match self.update.switch() {
            Ok(v) => self.leave(&format!("Update auf Version {v}")),
            Err(e) => self.show_log("err", &e),
        }
    }

    /// Backup- und Bildrechner mit ihrer Version
    fn machines(&self) -> Vec<Value> {
        let me = find::host_name();
        let mut v: Vec<Value> = self.backups.values().cloned().collect();
        // die eigene Bildausgabe gehört zum Server
        v.extend(self.video.players.values().filter(|p| p["name"] != me.as_str() || p["version"] != stageupdate::VERSION)
            .map(|p| json!({"name": p["name"], "role": "bild", "version": p["version"], "upd": p["upd"] == true})));
        v.sort_by_key(|m| m["name"].as_str().unwrap_or("").to_string());
        v
    }

    /// Soundcheck einen Takt weiter, und was er will, ausführen
    fn run_check(&mut self, now: f64) {
        let standby = self.standby.load(Ordering::Relaxed);
        let stage = &self.desk.stage;
        for d in self.check.tick(now, self.desk.runner.locked, standby, &self.web, &|m| stage.muted(&format!("mic{m}"))) {
            match d {
                soundcheck::Do::Cmd(addr, args) => {
                    self.desk.command(&addr, &args, now);
                    if !addr.ends_with("/strip") {
                        self.to_mirrors("/mirror/eng", vec![json!(addr), json!(mirror::val_json(&args))]);
                    }
                }
                soundcheck::Do::Osc(after, m) => self.engine.send(&osc::bundle(self.ntp0 + now + LEAD + after, &[&m])),
                soundcheck::Do::Log(level, text) => self.show_log(level, &text),
                soundcheck::Do::Save => {
                    let j = self.check.conf_json();
                    self.write("soundcheck.json", &j);
                    self.to_mirrors("/mirror/check", vec![json!(j)]);
                }
            }
        }
        if now >= self.t_live {
            self.t_live = now + 0.2;
            let (conf, live) = (self.check.app_json(now).to_string(), self.check.live_json().to_string());
            self.publish("/soundcheck/conf", msg("/soundcheck/conf", vec![json!(conf)]));
            self.publish("/soundcheck/live", msg("/soundcheck/live", vec![json!(live)]));
        }
    }

    fn set_test(&mut self, t: Option<(u64, String)>) {
        self.to_players("/video/test", vec![json!(t.is_some()), json!(t.as_ref().map(|t| t.1.as_str()).unwrap_or(""))]);
        self.video.test = t;
        self.t_check = 0.0;
    }

    /// Aufbau der Bildausgabe geändert: sichern und allen sagen
    fn set_rig(&mut self, rig: Value) {
        self.video.rig = rig;
        self.write("video.json", &self.video.rig.to_string());
        self.publish("/video/rig", msg("/video/rig", vec![json!(self.video.rig.to_string())]));
        self.to_players("/video/rig", vec![json!(self.video_rig().to_string())]);
        self.to_mirrors("/mirror/rig", vec![json!(self.video.rig.to_string())]);
        self.t_check = 0.0;
        self.t_video = 0.0;
    }

    /// Bildzustand an die Bildrechner, sobald sich etwas daran ändert
    fn publish_video(&mut self, now: f64, dirty: bool) {
        if dirty {
            self.video.soon = self.desk.runner.soon_json();
        }
        if !self.video.players.is_empty() {
            let mut v = self.desk.runner.video_json();
            v["soon"] = self.video.soon.clone();
            v["standby"] = json!(self.standby.load(Ordering::Relaxed));
            v["watch"] = json!(self.previews.watched());
            let t = v.to_string();
            if t != self.video.last {
                self.to_players("/video/state", vec![json!(t)]);
                self.video.last = t;
            }
        }
        if now >= self.t_video {
            self.t_video = now + 1.0;
            let (port, pin, data) = (self.opt.ws_port, self.opt.pin.clone(), self.opt.data.clone());
            if let Some((level, text)) = self.video.keep(now, port, &pin, &data) {
                self.show_log(level, &text);
            }
            self.publish("/video/rig", msg("/video/rig", vec![json!(self.video.rig.to_string())]));
            self.publish("/video/players", msg("/video/players", vec![json!(self.video.players_json().to_string())]));
            self.publish("/video/fonts", msg("/video/fonts", vec![json!(self.video.fonts_json().to_string())]));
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
                            self.show_log("warn", &format!("Backup: Show nicht lesbar: {e}"));
                        }
                    }
                    "/mirror/state" => {
                        if let Err(e) = self.desk.restore(&text(&a, 0), true, now) {
                            self.show_log("warn", &format!("Backup: Zustand nicht lesbar: {e}"));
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
                    "/mirror/media" => {
                        // der Hauptrechner weiß selbst am besten, wo er Dateien ausgibt
                        if let (Some(p), Err(_), Some((h, _))) = (a.get(1).and_then(Value::as_u64), env::var("SHOW_PRIMARY_HTTP"), self.primary_url.rsplit_once(':')) {
                            self.primary_url = format!("{h}:{p}");
                        }
                        let list: Vec<(String, u64)> = serde_json::from_str::<Value>(&text(&a, 0)).ok().and_then(|v| v.as_array().cloned())
                            .unwrap_or_default().iter().filter_map(|f| Some((f[0].as_str()?.to_string(), f[1].as_u64()?))).collect();
                        mirror::sync_media(self.primary_url.clone(), self.opt.pin.clone(), list, self.media.files(), self.fetching.clone());
                    }
                    "/mirror/rig" => {
                        if let Some(r) = serde_json::from_str::<Value>(&text(&a, 0)).ok().and_then(|v| video::clean_rig(&v).ok()) {
                            // eigene Bildausgabe bleibt, wie sie an diesem Rechner eingestellt ist
                            let mut r = r;
                            r["local"] = self.video.rig["local"].clone();
                            if r != self.video.rig {
                                self.set_rig(r);
                            }
                        }
                    }
                    "/mirror/check" => self.check.mirror(&text(&a, 0)),
                    // vom Hauptrechner aufgetragen: Paket dort holen, sonst aus dem Internet
                    "/mirror/update" => {
                        let peer = self.primary_url.trim_start_matches("http://").to_string();
                        self.update.install(vec![stageupdate::Source::Peer(peer), stageupdate::Source::Web]);
                    }
                    "/mirror/pics" => {
                        let v: Value = serde_json::from_str(&text(&a, 0)).unwrap_or(Value::Null);
                        self.desk.with_runner(now, |r| r.resume_pics(&v, 0.0, now));
                    }
                    "/mirror/play" => {
                        let v = serde_json::from_str(&text(&a, 0)).unwrap_or(Value::Null);
                        self.join = Some((record::playing(&v), now));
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
        v["locked"] = json!(self.desk.runner.locked);
        v["t"] = json!((now * 10.0).round() / 10.0);
        v.to_string()
    }

    /// Originale für den Backup-Rechner: [[Name, Größe], …]
    fn media_sizes(&self) -> String {
        let v: Vec<Value> = self.media.items().iter().filter(|(_, i)| i.rate.is_none())
            .filter_map(|(k, i)| Some(json!([k, u64::from_str_radix(i.stamp.split_once('-')?.0, 16).ok()?]))).collect();
        Value::Array(v).to_string()
    }

    /// Audio-Dateien für die Bedienplätze: Name, Länge, Kanäle, Lautheit, Stand
    fn publish_media(&mut self) {
        let busy = |s: &Self, k: &str| s.desk.stage.file_bufs(k).is_some_and(|(l, r)| s.loading.iter().any(|b| b.1 == l || b.1 == r));
        let list: Vec<Value> = self.media.items().iter().filter(|(_, i)| i.rate.is_none()).map(|(k, i)| {
            let state = if !i.err.is_empty() { "err" } else if i.file.is_empty() { "work" } else if busy(self, k) { "load" } else { "ok" };
            json!({"name": k, "sec": (i.seconds * 1000.0).round() / 1000.0, "ch": i.source, "lufs": i.lufs, "state": state, "err": i.err,
                   "stamp": i.stamp, "pic": i.pic.as_ref().map(|p| json!({"w": p.w, "h": p.h, "fps": p.fps, "still": p.still, "alpha": p.alpha}))})
        }).collect();
        self.publish("/show/media", msg("/show/media", vec![json!(Value::Array(list).to_string())]));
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
                let text = |i: usize| if let Some(Val::S(s)) = args.get(i) { s.clone() } else { String::new() };
                self.backups.insert(id, json!({"name": text(1), "ip": ip, "role": "backup", "version": text(2), "upd": args.get(3) == Some(&Val::I(1))}));
                self.t_check = 0.0;
                self.to_players("/video/rig", vec![json!(self.video_rig().to_string())]);
                let state = self.desk.stage.autosave_data(now).to_string();
                self.net.send_to(id, msg("/mirror/doc", vec![json!(self.desk.runner.doc_json())]));
                self.net.send_to(id, msg("/mirror/state", vec![json!(state)]));
                self.net.send_to(id, msg("/mirror/media", vec![json!(self.media_sizes()), json!(self.opt.http_port)]));
                self.net.send_to(id, msg("/mirror/rig", vec![json!(self.video.rig.to_string())]));
                self.net.send_to(id, msg("/mirror/check", vec![json!(self.check.conf_json())]));
                self.net.send_to(id, msg("/mirror/pics", vec![json!(self.desk.runner.pics_saved(now).to_string())]));
                self.net.send_to(id, msg("/mirror/play", vec![json!(json!(self.desk.runner.playing(now)).to_string())]));
                let lock = mirror::val_json(&[Val::I(self.desk.runner.locked as i64)]);
                self.net.send_to(id, msg("/mirror/cmd", vec![json!("/show/lock"), json!(lock)]));
                return;
            }
            "/video/hello" => {
                let Some(Val::S(t)) = args.first() else { return };
                let v: Value = serde_json::from_str(t).unwrap_or(json!({}));
                let ip = self.net.mark_mirror(id).unwrap_or_default();
                let new = !self.video.players.contains_key(&id);
                if new {
                    self.show_log("info", &format!("Bildrechner „{}“ verbunden ({ip})", v["name"].as_str().unwrap_or("?")));
                }
                self.video.players.insert(id, v);
                if new {
                    self.net.send_to(id, msg("/video/rig", vec![json!(self.video_rig().to_string())]));
                    self.net.send_to(id, msg("/video/media", vec![json!(self.video_media())]));
                    self.video.last.clear();
                    self.set_test(self.video.test.clone());
                }
                self.t_video = 0.0;
                self.t_check = 0.0;
                return;
            }
            // {"outputs": {Ausgang: "ok" | Fehler}, "fps": …, "late": …}
            "/video/status" => {
                if let (Some(Val::S(t)), Some(p)) = (args.first(), self.video.players.get_mut(&id)) {
                    p["status"] = serde_json::from_str(t).unwrap_or(Value::Null);
                }
                return;
            }
            "/video/log" => {
                if let Some(Val::S(t)) = args.first() {
                    let name = self.video.players.get(&id).and_then(|p| p["name"].as_str()).unwrap_or("?").to_string();
                    self.show_log("warn", &format!("Bildrechner „{name}“: {t}"));
                }
                return;
            }
            // Testbild: [an, Leinwand („“ = alle)] – gilt nur bis zum Ausschalten, nie für die Datei
            "/video/test" => {
                let on = matches!(args.first(), Some(Val::I(n)) if *n != 0);
                let st = if let Some(Val::S(s)) = args.get(1) { s.clone() } else { String::new() };
                self.set_test(on.then_some((id, st)));
                return;
            }
            "/video/set" => {
                if self.desk.runner.locked {
                    return self.show_log("warn", "Show-Modus: Ändern ist gesperrt. Zum Bearbeiten erst entsperren.");
                }
                if standby {
                    return self.show_log("warn", "Backup im Mitlauf: Änderungen bitte am Hauptrechner");
                }
                let Some(Val::S(t)) = args.first() else { return };
                match serde_json::from_str::<Value>(t).map_err(|e| e.to_string()).and_then(|v| video::clean_rig(&v)) {
                    Ok(r) => self.set_rig(r),
                    Err(e) => self.show_log("err", &format!("Bild-Ausgänge: {e}")),
                }
                return;
            }
            a if a.starts_with("/soundcheck/") => {
                if standby {
                    return self.show_log("warn", "Backup im Mitlauf: Änderungen bitte am Hauptrechner");
                }
                self.check.command(&a[12..], &args);
                return;
            }
            a if a.starts_with("/update/") => return self.update_msg(&a[8..], &args, now),
            "/show/versions" => {
                let v = record::versions(&self.opt.data, &self.show_name());
                self.net.send_to(id, msg("/show/versions", vec![json!(v.to_string())]));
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
        if let ("/show/go", Some(Val::F(_) | Val::I(_))) = (addr.as_str(), args.get(1)) {
            // [Cue, Uhr des Servers im letzten Stand, den der Bedienplatz gesehen hat]: ein GO, das im WLAN hängen blieb,
            // darf nicht Sekunden später losgehen
            let seen = match args[1] { Val::F(x) => x, Val::I(i) => i as f64, _ => now };
            if now - seen > GO_AGE {
                return self.show_log("err", &format!("GO kam {:.1} s zu spät an und wurde verworfen – WLAN des Bedienplatzes prüfen", now - seen));
            }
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

    /// Prüfung der Cue-Liste, dazu was nur der Wirt weiß: fehlende Klangdateien, MIDI-Geräte
    fn publish_check(&mut self) {
        let mut all = self.desk.check();
        let lib: Value = read(&self.opt.venue.join("samples/lib/index.json")).ok()
            .and_then(|t| serde_json::from_str(&t).ok()).unwrap_or(Value::Null);
        for c in self.desk.runner.doc["cues"].as_array().into_iter().flatten() {
            let Some(sid) = c["src"].as_str().and_then(|s| s.strip_prefix("lib:")) else { continue };
            let files = lib["sounds"][sid]["files"].as_array().cloned().unwrap_or_default();
            if files.iter().filter_map(Value::as_str).any(|f| !self.opt.venue.join("samples/lib").join(f).is_file()) {
                all.push(json!({"id": c["id"], "level": "err", "text": format!("Klangdatei von „{sid}“ fehlt auf dem Server")}));
            }
        }
        let (io, s) = (self.io.status(), &self.desk.runner.doc["settings"]);
        let want = |k: &str| s[k].as_str().unwrap_or("").trim().to_string();
        if !want("midiOut").is_empty() && io["midiOut"] == "" {
            all.push(json!({"id": "", "level": "err", "text": format!("MIDI-Ausgang „{}“ nicht gefunden", want("midiOut"))}));
        }
        if !want("midiIn").is_empty() && io["midiIn"].as_array().is_none_or(|a| a.is_empty()) {
            all.push(json!({"id": "", "level": "err", "text": format!("MIDI-Eingang „{}“ nicht gefunden", want("midiIn"))}));
        }
        all.extend(self.video.check(&self.desk.runner.doc["cues"]));
        all.extend(self.check.check(self.now()));
        for m in self.machines().iter().filter(|m| m["version"] != stageupdate::VERSION) {
            let kind = if m["role"] == "backup" { "Backup-Rechner" } else { "Bildrechner" };
            let has = m["version"].as_str().filter(|v| !v.is_empty()).unwrap_or("unbekannt");
            all.push(json!({"id": "", "level": "warn", "text": format!("{kind} „{}“ hat Version {has}, der Server {}", m["name"].as_str().unwrap_or("?"), stageupdate::VERSION)}));
        }
        if !self.defs.contains("\"recMic\"") {
            all.push(json!({"id": "", "level": "warn", "text": "Klangdefinitionen sind veraltet: Soundcheck geht erst nach engine/defs/build.scd"}));
        }
        self.publish("/show/check", msg("/show/check", vec![json!(Value::Array(all).to_string())]));
    }

    fn publish_setup(&mut self) {
        let layout = net::read_layout(&self.opt.venue);
        let library: Value = read(&self.opt.venue.join("samples/lib/index.json")).ok()
            .and_then(|t| serde_json::from_str(&t).ok()).unwrap_or(Value::Null);
        let fx = self.desk.stage.fx_state();
        let all = ui::setup(&ui::SetupIn {
            layout: &layout, library: &library, scenes: Self::names(&self.opt.venue.join("scenes/kern")),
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
        self.net.send_to(id, msg("/show/entries", vec![json!(self.journal.recent().to_string())]));
        self.net.send_to(id, msg("/show/state", vec![json!(self.show_state(now))]));
    }

    /// Zustand an die Bedienplätze: schnell laufender Teil alle 100 ms, Einrichtung jede Sekunde, Show alle 200 ms
    fn publish_state(&mut self, now: f64) {
        if now - self.t_slow >= 1.0 {
            self.t_slow = now;
            self.publish_setup();
            let u = self.update.json(self.machines(), now).to_string();
            self.publish("/update/state", msg("/update/state", vec![json!(u)]));
            self.engine.send(&osc::msg("/status", &[]));
        }
        if now >= self.t_loading {
            self.t_loading = now + 0.5;
            self.publish_media();
        }
        if now >= self.t_check {
            self.t_check = now + 5.0;
            self.publish_check();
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
                                       "standby": self.standby.load(Ordering::Relaxed), "peers": self.peers(),
                                       "show": self.show_name(), "locked": self.desk.runner.locked}));
            self.save_session(false);
        }
        if now - self.t_hb >= 0.5 {
            self.t_hb = now;
            self.to_mirrors("/mirror/hb", vec![json!(self.desk.runner.playhead)]);
        }
    }

    /// Meldung: Konsole, Protokoll, Bedienplätze. Stufe „cue“ (Ablauf) steht nur im Protokoll und poppt nirgends auf.
    fn show_log(&mut self, level: &str, text: &str) {
        log(level, text);
        let e = self.journal.add(Local::now(), level, text);
        if level != "cue" {
            self.net.broadcast(&msg("/show/log", vec![json!(level), json!(text)]));
        }
        self.net.broadcast(&msg("/show/entry", e.as_array().cloned().unwrap_or_default()));
    }

    fn save_session(&mut self, clean: bool) {
        let r = &self.desk.runner;
        let s = Session { show: self.show_name(), playhead: r.playhead.clone(), locked: r.locked, playing: r.playing(self.now()),
                          pics: r.pics_saved(self.now()) };
        // laufende Dateien ändern sich ständig: alle 2 s genügt, der Rest rechnet sich aus der Uhrzeit
        let still = |v: &Value| v.as_array().map(|a| a.iter().map(|p| (p[0].clone(), p[1].clone())).collect::<Vec<_>>());
        let same = Session { playing: self.session.playing.clone(), pics: self.session.pics.clone(), ..s.clone() } == self.session
            && still(&s.pics) == still(&self.session.pics)
            && s.playing.len() == self.session.playing.len();
        let due = !s.playing.is_empty() && self.now() - self.t_play >= 2.0;
        if clean || !same || due {
            self.t_play = self.now();
            self.write("state/session.json", &s.json(clean));
            self.session = s;
        }
    }

    /// Den gespeicherten Stand der offenen Show als früheren Stand aufheben
    fn keep_version(&mut self, now: f64) {
        self.t_version = now;
        if let Err(e) = record::keep_version(&self.opt.data, &self.show_name(), Local::now()) {
            self.show_log("warn", &format!("Früherer Stand nicht gesichert: {e}"));
        }
    }

    fn save_show(&mut self) {
        let (name, json) = (self.show_name(), self.desk.runner.doc_json());
        self.write(&format!("shows/{name}.json"), &json);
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
                self.keep_version(now);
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
                record::keep_version(&self.opt.data, name, Local::now())?; // gelöscht heißt nicht verloren
                fs::remove_file(&file).map_err(|_| format!("Show „{name}“ gibt es nicht"))?;
                let l = self.show_list();
                self.net.broadcast(&l);
            }
        }
        Ok(())
    }

    /// Backup, der in eine laufende Vorstellung dazukommt: laufende Dateien mitspielen, sobald sie hier bereitliegen
    fn join_files(&mut self, now: f64) {
        let Some((list, at)) = &self.join else { return };
        let at = *at;
        let (ready, wait): (Vec<_>, Vec<_>) = list.clone().into_iter().partition(|p| {
            let src = self.desk.runner.cue(&p.0).and_then(|c| c["src"].as_str()).and_then(|s| s.strip_prefix("file:"));
            src.is_some_and(|n| self.desk.stage.file_bufs(n).is_some_and(|b| !self.loading.iter().any(|l| l.1 == b.0 || l.1 == b.1)))
        });
        for p in &ready {
            self.desk.with_runner(now, |r| r.resume_file(p, now - at, now));
        }
        // nach fünf Minuten hat sich das erledigt
        self.join = (!wait.is_empty() && now - at < 300.0).then_some((wait, at));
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
        if self.desk.runner.locked && needs_unlock(addr) && !(addr == "/seq/rec" && matches!(text(0).as_str(), "" | "stop")) {
            self.show_log("warn", "Show-Modus: Ändern ist gesperrt. Zum Bearbeiten erst entsperren.");
            return Some(Next::Run);
        }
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
            "/show/restore" => {
                self.keep_version(now);
                let name = self.show_name();
                let r = record::read_version(&self.opt.data, &name, &text(0)).and_then(|j| self.desk.runner.replace_doc(&j, now));
                match r {
                    Ok(()) => self.show_log("info", &format!("Früherer Stand vom {} geöffnet (Rückgängig bringt den letzten zurück)",
                                                             text(0).replace('_', " "))),
                    Err(e) => self.show_log("err", &e),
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
                    self.show_log("warn", &format!("Szenen-Name {name} geht nicht"));
                    return Some(Next::Run);
                }
                let dir = self.opt.venue.join("scenes/kern");
                let fx = dir.join(format!("{name}.fx"));
                fs::create_dir_all(&fx).ok();
                self.desk.stage.set_fx_paths(Some(&abs(&fx)), Some(&self.plugin_file.to_string_lossy()));
                self.desk.stage.write_presets(true, now);
                let json = self.desk.stage.scene_data(false).to_string();
                match fs::write(dir.join(format!("{name}.json")), &json) {
                    Ok(()) => {
                        self.desk.stage.set_scene(&name, &json);
                        self.desk.stage.set_current_scene(Some(&name));
                        self.show_log("info", &format!("Szene gespeichert: {name}"));
                        self.t_slow = 0.0;
                    }
                    Err(e) => self.show_log("warn", &format!("Szene {name} nicht gespeichert: {e}")),
                }
            }
            _ => return None,
        }
        Some(Next::Run)
    }

    fn write(&mut self, rel: &str, text: &str) {
        // erst daneben schreiben, dann umbenennen: nie eine halbe Datei
        let p = self.opt.data.join(rel);
        let tmp = p.with_extension("tmp");
        if let Err(e) = fs::write(&tmp, text).and_then(|_| fs::rename(&tmp, &p)) {
            // einmal melden reicht: bei vollem Laufwerk käme das sonst alle 3 s
            let m = format!("{} lässt sich nicht speichern: {e}", p.display());
            if self.write_err != m {
                self.show_log("err", &m);
                self.write_err = m;
            }
        } else if !self.write_err.is_empty() {
            self.write_err.clear();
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
                    if let Some(p) = self.video.players.remove(&id) {
                        self.show_log("err", &format!("Bildrechner „{}“ getrennt", p["name"].as_str().unwrap_or("?")));
                        self.t_check = 0.0;
                    }
                    // der Bedienplatz ist weg: sein Testbild soll nicht über der Show stehen bleiben
                    if self.video.test.as_ref().is_some_and(|t| t.0 == id) {
                        self.set_test(None);
                    }
                    self.backups.remove(&id);
                    if self.mirrors.remove(&id).is_some() {
                        self.show_log("warn", "Backup-Rechner getrennt");
                    }
                }
                In::LayoutReload => {
                    let r = read(&self.opt.venue.join("config/layout.json")).and_then(|t| Layout::parse(&t))
                        .and_then(|l| self.desk.stage.set_layout(l, now));
                    if let Err(e) = r {
                        self.show_log("warn", &format!("Layout: {e}"));
                    }
                    self.t_slow = 0.0;
                }
                In::LayoutRebuild => {
                    // andere Lautsprecher: Klangdefinitionen neu bauen (sclang), dann Engine neu starten
                    self.show_log("info", "Layout mit anderen Lautsprechern: baue Klangdefinitionen neu");
                    let built = venue::build_defs(&self.opt.root, &self.opt.venue).and_then(|d| Ok((read(&d.join("defs.json"))?, d)));
                    match built {
                        Ok((defs, dir)) => {
                            (self.defs, self.defs_dir) = (defs, dir);
                            next = Next::Restart;
                        }
                        Err(e) => self.show_log("err", &format!("{e} – Engine läuft mit dem alten Layout weiter")),
                    }
                }
                In::LibRescan => {
                    if let Err(e) = read(&self.opt.venue.join("samples/lib/index.json")).and_then(|t| self.desk.set_library(&t)) {
                        self.show_log("warn", &format!("Klangbibliothek: {e}"));
                    }
                    self.t_slow = 0.0;
                }
            }
        }
        self.take_media(now);
        let clock = Local::now();
        let sec = clock.num_seconds_from_midnight() as i64;
        if sec != self.t_clock {
            self.t_clock = sec;
            self.desk.with_runner(now, |r| r.on_clock(sec, clock.weekday().number_from_monday(), now));
        }
        self.io_events(now);
        self.mirror_events(now);
        self.join_files(now);
        // Antworten der Engine
        for (addr, args) in self.engine.replies() {
            if self.debug && !addr.starts_with("/n_") && addr != "/meters" && addr != "/inmeters" {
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
                "/inmeters" => {
                    let v: Vec<f64> = args.iter().skip(2).map(|v| if let Val::F(x) = v { *x } else { 0.0 }).collect();
                    self.check.levels(&v, now);
                }
                "/status.reply" => {
                    if let Some(Val::F(c)) = args.get(5) {
                        self.cpu = *c;
                    }
                }
                "/synced" => {
                    if let Some(Val::I(id)) = args.first() {
                        self.loading.retain(|l| l.0 as i64 != *id);
                    }
                }
                "/cueseg" | "/cuepos" => self.desk.engine_reply(&addr, &args, now - LEAD),
                _ => self.desk.engine_reply(&addr, &args, now),
            }
        }
        self.run_check(now);
        let ev = self.desk.advance(now);
        self.send_loads();
        // Warten nur, wenn ein Einsatz einen Klang braucht, der noch nicht geladen ist – sonst spielte er einen leeren Puffer
        let needs = self.desk.stage.take_needs();
        if let Some(id) = self.loading.iter().filter(|l| needs.contains(&l.1)).map(|l| l.0).max() {
            let ok = self.engine.wait(id, Duration::from_secs(30));
            self.loading.retain(|l| l.0 > id);
            let late = self.now() - now;
            if !ok {
                self.show_log("warn", "Klänge laden dauert zu lange");
            } else if late > 0.05 {
                self.show_log("warn", &format!("Klang war noch nicht geladen, Einsatz {late:.1} s später"));
                self.desk.runner.late(late, now);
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
                        self.show_log("warn", &format!("OSC an {host}:{port}: {e}"));
                    }
                }
                Out::Midi { bytes } => {
                    if !self.io.send_midi(&bytes) {
                        self.show_log("warn", "MIDI: kein Ausgang gewählt oder gefunden");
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
        for e in self.desk.runner.take_journal() {
            self.show_log("cue", &e);
        }
        let dirty = self.desk.runner.take_dirty();
        if dirty.0 {
            let m = self.video_media();
            if m != self.video.media {
                self.to_players("/video/media", vec![json!(m)]);
                self.video.media = m;
            }
        }
        self.publish_video(now, dirty.0 || dirty.1);
        if dirty.0 {
            if now - self.t_version >= VERSION_GAP {
                self.keep_version(now);
            }
            self.save_show();
            self.desk.preload();
            self.want_media();
            self.t_check = 0.0;
            self.net.broadcast(&msg("/show/doc", vec![json!(self.desk.runner.doc_json())]));
            let l = self.show_list();
            self.net.broadcast(&l);
            self.to_mirrors("/mirror/doc", vec![json!(self.desk.runner.doc_json())]);
            self.configure_io();
        }
        self.publish_state(now);
        self.run_update(now);
        if self.restart {
            return Next::Update;
        }
        if !self.engine.alive() {
            self.show_log("err", "Ton-Engine ist ausgefallen – startet mit dem letzten Zustand neu");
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
    catch_signals();
    let mut h = match Host::boot(opt) {
        Ok(h) => h,
        Err(e) => {
            log("fehler", &e);
            std::process::exit(1);
        }
    };
    log("info", &format!("bereit – Pult: http://{}:{} · Befehle als OSC an 127.0.0.1:{}",
                         if h.opt.host == "127.0.0.1" { "localhost" } else { h.opt.host.as_str() }, h.opt.http_port, h.opt.cmd_port));
    let (mut fails, mut code) = (0, 0);
    'lauf: loop {
        let t0 = Instant::now();
        if QUIT.load(Ordering::Relaxed) {
            break;
        }
        match h.tick() {
            Next::Run => {}
            Next::Quit => break,
            Next::Update => {
                code = stageupdate::RESTART;
                break;
            }
            Next::Restart if QUIT.load(Ordering::Relaxed) => break, // Strg+C trifft auch scsynth
            Next::Restart => {
                // nicht endlos neu starten, wenn scsynth gar nicht mehr hochkommt
                while let Err(e) = h.restart_engine() {
                    if QUIT.load(Ordering::Relaxed) {
                        break 'lauf;
                    }
                    fails += 1;
                    h.show_log("err", &format!("Neustart der Ton-Engine misslungen ({fails}. Versuch): {e}"));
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
    h.show_log("info", "Server beendet");
    h.save_session(true);
    h.video.stop();
    h.engine.stop();
    std::process::exit(code);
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
