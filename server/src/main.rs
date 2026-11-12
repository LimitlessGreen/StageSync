//! Live-Wirt: der Kern in Echtzeit gegen ein laufendes scsynth (Schritt 3g-1 aus PLAN_FUSION.md).
//!
//!   stageserver [--root <repo>] [--data <ordner>] [--audio pw|jack] [--restore]
//!               [--cmd-port 57150] [--synth-port 57140] [--scene <name>]
//!
//! Startet scsynth als eigenen Prozess, lädt Klangdefinitionen, Layout, Bibliothek, Szenen (`scenes/kern/`), Abläufe und
//! Show, taktet den Kern alle 5 ms und schickt dessen Befehle als Bündel mit Zeitstempel. Befehle kommen als OSC über UDP
//! (Adressen des alten Pults: `/scene/load`, `/obj/<id>/…`, `/show/go`, `/seq/run`, `/rec/start` …). Zusätzlich:
//!   /scene/save <name>   Szene nach scenes/kern/<name>.json (Plugin-Presets nach <name>.fx/)
//!   /dump                Zustand als JSON auf die Standardausgabe
//!   /quit                beenden
//! Daten des Wirts unter `<data>` (Vorgabe `<root>/kerndata`): state/autosave.json, state/fx/, state/plugins.ini,
//! seq/<name>.json, shows/show.json, rec/. Endet scsynth, startet der Wirt es neu und spielt die Sicherung ein.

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
}

fn options() -> Opt {
    let a: Vec<String> = env::args().collect();
    let get = |k: &str| a.iter().position(|x| x == k).and_then(|i| a.get(i + 1)).cloned();
    let root = PathBuf::from(get("--root").unwrap_or_else(|| ".".into()));
    Opt {
        data: get("--data").map(PathBuf::from).unwrap_or_else(|| root.join("kerndata")),
        audio: get("--audio").or_else(|| env::var("SC80_AUDIO").ok()).unwrap_or_else(|| "pw".into()),
        restore: a.iter().any(|x| x == "--restore") || env::var("SC80_RESTORE").is_ok_and(|v| v == "1"),
        cmd_port: get("--cmd-port").and_then(|p| p.parse().ok()).unwrap_or(57150),
        synth_port: get("--synth-port").and_then(|p| p.parse().ok()).unwrap_or(57140),
        scene: get("--scene"),
        root,
    }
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
            c.arg("scsynth");
            c
        } else {
            Command::new("scsynth")
        };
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
        let mut h = Host { opt, desk, engine, start, ntp0, cmd, defs, plugin_file, has_vst,
                              debug: env::var("SC80_DEBUG").is_ok() };
        if let Ok(x) = read(&h.opt.data.join("shows/show.json")) {
            let now = h.now();
            if let Err(e) = h.desk.open_show(&x, "show", now) {
                log("warn", &format!("Show nicht lesbar: {e}"));
            }
            h.desk.runner.take_dirty();
        }
        let full = h.opt.restore;
        h.start_engine(full)?;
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
        self.start_engine(true)
    }

    fn send_events(&mut self, ev: Vec<Event>) {
        for e in ev {
            self.engine.send(&osc::bundle(self.ntp0 + e.t + LEAD, &[&e.msg]));
        }
    }

    fn host_command(&mut self, addr: &str, args: &[Val], now: f64) -> Option<Next> {
        let text = |i: usize| match args.get(i) {
            Some(Val::S(s)) => s.clone(),
            Some(Val::I(i)) => i.to_string(),
            Some(Val::F(x)) => x.to_string(),
            None => String::new(),
        };
        match addr {
            "/quit" => return Some(Next::Quit),
            "/dump" => {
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
                match self.host_command(&addr, &args, now) {
                    Some(Next::Run) => {}
                    Some(other) => return other,
                    None => self.desk.command(&addr, &args, now),
                }
            }
        }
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
                Out::Log { level, text } => log(&level, &text),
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
                _ => {} // MIDI, Spiegeln an das Backup: Schritt 4
            }
        }
        let mut next = Next::Run;
        for j in self.desk.take_host() {
            match j {
                HostJob::SaveSeq { name, json } => self.write(&format!("seq/{name}.json"), &json),
                HostJob::DeleteSeq { name } => {
                    fs::remove_file(self.opt.data.join(format!("seq/{name}.json"))).ok();
                }
                HostJob::Autosave { json } => self.write("state/autosave.json", &json),
                HostJob::Restart => next = Next::Restart,
            }
        }
        if self.desk.runner.take_dirty().0 {
            self.write("shows/show.json", &self.desk.runner.doc_json());
        }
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
    log("info", &format!("bereit – Befehle als OSC an 127.0.0.1:{}", h.opt.cmd_port));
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
