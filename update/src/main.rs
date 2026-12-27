//! stagectl: startet StageSync in der eingestellten Version, sucht und installiert Updates.
use stageupdate::{Home, Source, Version, RESTART, STARTER, VERSION};
use std::path::PathBuf;
use std::process::{Child, Command, ExitCode, ExitStatus};
use std::sync::atomic::{AtomicBool, Ordering};
use std::time::{Duration, Instant};
use std::{env, thread};

const HELP: &str = "\
stagectl – StageSync starten und aktualisieren

  stagectl show [--jack|--dummy] [Optionen]   Show-Server (Optionen: stageserver --help)
  stagectl bild [Optionen]                    Bildausgabe auf einem weiteren Rechner (stagevideo --help)
  stagectl app                                Bedienplatz
  stagectl status                             installierte Versionen
  stagectl check                              neue Version suchen
  stagectl install [--von <Quelle>]           neueste Version installieren; Quelle: Ordner oder Stick mit den
                                              Dateien der Veröffentlichung, http://<Server>:8080 oder web
  stagectl zurueck                            wieder die Version davor nehmen
Was noch läuft, bleibt bis zum nächsten Start in seiner Version.

Daten (Shows, Szenen, Klänge, Layout) liegen in $STAGESYNC_DATA,
sonst in ~/.local/share/stagesync bzw. %LOCALAPPDATA%\\StageSync\\data.
";

/// Strg+C oder SIGTERM: das gestartete Programm beenden lassen, nichts neu starten
static QUIT: AtomicBool = AtomicBool::new(false);

#[cfg(unix)]
fn catch_signals() {
    extern "C" fn on(_: libc::c_int) {
        QUIT.store(true, Ordering::Relaxed);
    }
    let f = on as extern "C" fn(libc::c_int) as libc::sighandler_t;
    for s in [libc::SIGINT, libc::SIGTERM, libc::SIGHUP] {
        unsafe { libc::signal(s, f) };
    }
}
#[cfg(not(unix))]
fn catch_signals() {}

fn data_dir() -> PathBuf {
    if let Some(d) = env::var_os("STAGESYNC_DATA").filter(|d| !d.is_empty()) {
        return d.into();
    }
    let base = |k: &str| PathBuf::from(env::var_os(k).unwrap_or_default());
    if cfg!(windows) { base("LOCALAPPDATA").join("StageSync").join("data") } else { base("HOME").join(".local/share/stagesync") }
}

fn wait(mut c: Child) -> std::io::Result<ExitStatus> {
    let mut told = false;
    loop {
        if let Some(s) = c.try_wait()? {
            return Ok(s);
        }
        if QUIT.load(Ordering::Relaxed) && !told {
            told = true;
            #[cfg(unix)]
            unsafe {
                libc::kill(c.id() as i32, libc::SIGTERM);
            }
        }
        thread::sleep(Duration::from_millis(50));
    }
}

fn spawn(c: &mut Command) -> std::io::Result<Child> {
    // geht der Starter verloren, soll kein herrenloser Server weiterlaufen
    #[cfg(target_os = "linux")]
    unsafe {
        use std::os::unix::process::CommandExt;
        c.pre_exec(|| {
            libc::prctl(libc::PR_SET_PDEATHSIG, libc::SIGTERM);
            Ok(())
        });
    }
    c.env(STARTER, "1").spawn()
}

#[cfg(unix)]
fn dummy_jack() {
    let out = |c: &mut Command| c.output().is_ok_and(|o| o.status.success());
    if !out(Command::new("pgrep").args(["-x", "jackd"])) {
        use std::process::Stdio;
        let c = Command::new("jackd").args(["-d", "dummy", "-r", "48000", "-p", "256"]).stdin(Stdio::null()).stdout(Stdio::null()).stderr(Stdio::null()).spawn();
        if let Err(e) = c {
            eprintln!("[stagectl] jackd startet nicht: {e}");
        }
        thread::sleep(Duration::from_millis(1500));
    }
}
#[cfg(not(unix))]
fn dummy_jack() {}

/// Befehl für eine Rolle in Version `v`; Err = dieser Rechner kann diese Version nicht starten
fn command(h: &Home, v: Version, role: &str, args: &[String], restore: bool) -> Result<Command, String> {
    let dir = h.path(v);
    if role == "bild" {
        let mut c = Command::new(h.program(v, "stagevideo"));
        c.args(args);
        return Ok(c);
    }
    if cfg!(unix) && !Command::new(dir.join("check-deps.sh")).current_dir(&dir).status().is_ok_and(|s| s.success()) {
        return Err("Es fehlen Systemteile, siehe oben".into());
    }
    let data = data_dir();
    let mut c = Command::new(h.program(v, "stageserver"));
    c.arg("--root").arg(&dir).arg("--data").arg(&data).arg("--venue").arg(data.join("ort"));
    let mut args = args;
    if let Some(a @ ("--jack" | "--dummy")) = args.first().map(String::as_str) {
        if a == "--dummy" {
            dummy_jack();
        }
        c.args(["--audio", "jack"]);
        args = &args[1..];
    }
    c.args(args);
    if restore {
        c.arg("--restore");
    }
    Ok(c)
}

/// Server oder Bildausgabe am Laufen halten: nach einem Absturz neu, nach einem Update in der neuen Version
fn keep(h: &Home, role: &str, args: &[String]) -> Result<u8, String> {
    catch_signals();
    let mut restore = false;
    loop {
        let v = h.current().ok_or("Die eingestellte Version fehlt. Bitte StageSync neu installieren.")?;
        let t0 = Instant::now();
        let end = command(h, v, role, args, restore).and_then(|mut c| {
            let s = spawn(&mut c).and_then(wait).map_err(|e| format!("Start misslungen: {e}"))?;
            Ok(s.code())
        });
        if QUIT.load(Ordering::Relaxed) || end == Ok(Some(0)) {
            return Ok(0);
        }
        restore = true;
        if end == Ok(Some(RESTART)) {
            continue;
        }
        let why = match &end {
            Ok(Some(n)) => format!("Rückgabewert {n}"),
            Ok(None) => "abgestürzt".into(),
            Err(e) => e.clone(),
        };
        if h.probing(v, role) {
            if let Some(old) = h.failed(v, &why) {
                eprintln!("[stagectl] Version {v} startet nicht ({why}) – zurück zu {old}");
                continue;
            }
        }
        match end {
            Err(e) => return Err(e),
            Ok(Some(2)) => return Ok(2), // falsche Angaben nicht endlos wiederholen
            _ => eprintln!("[stagectl] beendet ({why}) – Neustart mit letztem Zustand"),
        }
        // nicht im Kreis rasen, wenn der Start selbst scheitert
        thread::sleep(Duration::from_millis(if t0.elapsed() < Duration::from_secs(10) { 2000 } else { 500 }));
    }
}

/// Bedienplatz starten. Bricht eine frisch installierte Version gleich ab, die alte nehmen.
pub fn app(h: &Home, args: &[String]) -> Result<u8, String> {
    loop {
        let v = h.current().ok_or("Die eingestellte Version fehlt. Bitte StageSync neu installieren.")?;
        let dir = h.path(v);
        let mut c = Command::new(if cfg!(windows) { dir.join("app").join("theatre_companion_app.exe") } else { dir.join("start-app.sh") });
        let mut child = c.args(args).spawn().map_err(|e| format!("Bedienplatz startet nicht: {e}"))?;
        let t0 = Instant::now();
        while t0.elapsed() < Duration::from_secs(10) {
            match child.try_wait().map_err(|e| e.to_string())? {
                None => thread::sleep(Duration::from_millis(100)),
                Some(s) if s.success() => return Ok(0),
                Some(s) => {
                    if h.probing(v, "app") && h.failed(v, "Bedienplatz abgebrochen").is_some() {
                        break;
                    }
                    return Ok(s.code().unwrap_or(1) as u8);
                }
            }
        }
        if h.current() == Some(v) {
            h.confirm("app");
            return Ok(0); // die App läuft allein weiter
        }
    }
}

fn install(h: &Home, args: &[String]) -> Result<u8, String> {
    let get = |k: &str| args.iter().position(|a| a == k).and_then(|i| args.get(i + 1));
    let role = get("--rolle").map(String::as_str).unwrap_or("show");
    let from = Source::parse(get("--von").map(String::as_str).unwrap_or("web"));
    if !h.writable() {
        return Err(format!("Kein Schreibrecht in {}", h.dir.display()));
    }
    // nach einem Rückweg ist stagectl selbst neuer als das, was läuft
    let own = h.current().unwrap_or(Version::own());
    let Some(r) = from.newer(own)? else {
        println!("Version {own} ist aktuell");
        return Ok(0);
    };
    println!("Lade Version {} …", r.version);
    h.install(&r, &|_| {})?;
    h.activate(r.version, role)?;
    println!("Version {} ist installiert und gilt ab dem nächsten Start", r.version);
    Ok(0)
}

fn main() -> ExitCode {
    let args: Vec<String> = env::args().skip(1).collect();
    let rest = args.get(1..).unwrap_or(&[]);
    let home = || Home::find().ok_or_else(|| "stagectl gehört nicht zu einer Installation aus einem Paket".to_string());
    let r = match args.first().map(String::as_str) {
        Some(role @ ("show" | "bild")) => home().and_then(|h| keep(&h, role, rest)),
        Some("app") => home().and_then(|h| app(&h, rest)),
        Some("check") => {
            let own = Home::find().and_then(|h| h.current()).unwrap_or(Version::own());
            Source::Web.newer(own).map(|r| {
                match r {
                    Some(r) => println!("Neue Version: {}", r.version),
                    None => println!("Version {own} ist aktuell"),
                }
                0
            })
        }
        Some("install") => home().and_then(|h| install(&h, rest)),
        Some("zurueck") => home().and_then(|h| h.back()).map(|v| {
            println!("Ab dem nächsten Start gilt Version {v}");
            0
        }),
        Some("status") => home().map(|h| {
            let t = |v: Option<Version>| v.map(|v| v.to_string()).unwrap_or_else(|| "–".into());
            println!("aktuell {}\nvorher  {}\n{}", t(h.current()), t(h.previous()), h.fallback());
            0
        }),
        Some("-V" | "--version") => {
            println!("stagectl {VERSION}");
            Ok(0)
        }
        Some("-h" | "--help") => {
            print!("{HELP}");
            Ok(0)
        }
        _ => {
            eprint!("{HELP}");
            Ok(2)
        }
    };
    r.map(ExitCode::from).unwrap_or_else(|e| {
        eprintln!("stagectl: {e}");
        ExitCode::FAILURE
    })
}
