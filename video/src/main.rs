//! Bildausgabe von StageSync: zeigt Filme, Bilder, Texte und Kameras der Cue-Liste auf Beamern und Bildschirmen.
//!
//!   stagevideo [--server <rechner>[:8765]]… [--name <name>] [--pin <pin>] [--media <ordner>]
//!   ohne --server sucht das Programm den StageSync-Server im Netz.
//!
//! Läuft auf dem Server selbst (dann startet er es) oder auf beliebig vielen anderen Rechnern. Welcher Ausgang was zeigt,
//! stellt man in der App ein. Zum Prüfen ohne Bildschirm: --headless <breite>x<höhe> [--dump <ordner> [--dump-fps <n>]].

mod files;
mod link;
mod player;
mod render;
mod source;
mod text;
mod warp;

use player::Player;
use render::{Gpu, OutPlan};
use serde_json::{json, Value};
use std::collections::HashMap;
use std::path::PathBuf;
use std::process::{Child, Command};
#[cfg(not(windows))]
use std::process::Stdio;
use std::sync::{Arc, Mutex};
use std::thread;
use std::time::{Duration, Instant};
use wgpu::{CurrentSurfaceTexture, PresentMode, Surface, SurfaceConfiguration, TextureFormat};
use winit::application::ApplicationHandler;
use winit::event::WindowEvent;
use winit::event_loop::{ActiveEventLoop, ControlFlow, EventLoop};
use winit::monitor::MonitorHandle;
use winit::window::{Fullscreen, Window, WindowId};

struct Opt {
    servers: Vec<String>,
    name: String,
    pin: String,
    media: Option<PathBuf>,
    headless: Option<(u32, u32)>,
    dump: Option<PathBuf>,
    dump_fps: f64,
}

fn host_name() -> String {
    let raw = std::env::var("COMPUTERNAME").ok().or_else(|| std::fs::read_to_string("/etc/hostname").ok())
        .or_else(|| Command::new("hostname").output().ok().map(|o| String::from_utf8_lossy(&o.stdout).to_string())).unwrap_or_default();
    let n: String = raw.trim().split('.').next().unwrap_or("").chars().filter(|c| c.is_ascii_alphanumeric() || *c == '-').collect();
    if n.is_empty() { "bild".into() } else { n }
}

fn options() -> Result<Opt, String> {
    let mut o = Opt { servers: vec![], name: host_name(), pin: std::env::var("PULT_PIN").unwrap_or_default(), media: None, headless: None, dump: None,
                      dump_fps: 5.0 };
    let mut it = std::env::args().skip(1);
    while let Some(a) = it.next() {
        if a == "--help" || a == "-h" {
            println!("stagevideo – Bildausgabe von StageSync\n\nAufruf: stagevideo [Optionen]\n\n  --server <rechner>[:8765]  Server; mehrfach für Haupt- und Backup-Rechner (ohne: im Netz suchen)\n  \
                      --name <name>              Name dieses Bildrechners (sonst der Rechnername)\n  --pin <pin>                PIN des Servers (Umgebung PULT_PIN)\n  \
                      --media <ordner>           Ordner mit den Dateien, wenn er auf diesem Rechner liegt\n  --headless <b>x<h>         ohne Fenster, zum Prüfen\n  \
                      --dump <ordner>            Bilder der Ausgänge ablegen (mit --headless)\n  --dump-fps <n>             so viele je Sekunde (5)\n\nUmgebung: SC80_VIDEO_SOFT=1 (ohne Grafikkarte rechnen), SC80_FFMPEG (Pfad zu ffmpeg)");
            std::process::exit(0);
        }
        if a == "--version" || a == "-V" {
            println!("stagevideo {}", stageupdate::VERSION);
            std::process::exit(0);
        }
        let v = it.next().ok_or_else(|| format!("{a} braucht einen Wert"))?;
        match a.as_str() {
            "--server" => o.servers.push(v),
            "--name" => o.name = v,
            "--pin" => o.pin = v,
            "--media" => o.media = Some(v.into()),
            "--headless" => {
                let (w, h) = v.split_once('x').ok_or("--headless <breite>x<höhe>")?;
                o.headless = Some((w.parse().map_err(|_| "Breite?")?, h.parse().map_err(|_| "Höhe?")?));
            }
            "--dump" => o.dump = Some(v.into()),
            "--dump-fps" => o.dump_fps = v.parse().map_err(|_| "--dump-fps <n>")?,
            _ => return Err(format!("unbekannte Option „{a}“ (stagevideo --help)")),
        }
    }
    Ok(o)
}

/// Bildschirmschoner und Schlaf verhindern, solange das Programm läuft
fn stay_awake() -> Option<Child> {
    #[cfg(windows)]
    {
        #[link(name = "kernel32")]
        extern "system" {
            fn SetThreadExecutionState(flags: u32) -> u32;
        }
        unsafe { SetThreadExecutionState(0x8000_0000 | 0x1 | 0x2) };
        None
    }
    #[cfg(not(windows))]
    {
        let me = std::process::id().to_string();
        let mut c = if cfg!(target_os = "macos") {
            let mut c = Command::new("caffeinate");
            c.args(["-dims", "-w", &me]);
            c
        } else {
            let mut c = Command::new("systemd-inhibit");
            c.args(["--what=idle:sleep", "--who=StageSync", "--why=Bildausgabe", "tail", &format!("--pid={me}"), "-f", "/dev/null"]);
            c
        };
        c.stdin(Stdio::null()).stdout(Stdio::null()).stderr(Stdio::null()).spawn().ok()
    }
}

/// Fenster eines Ausgangs
struct Target {
    id: String,
    /// Bildschirm und Art, nach denen das Fenster gebaut wurde
    sig: String,
    window: Arc<Window>,
    surface: Surface<'static>,
    conf: SurfaceConfiguration,
    hz: f64,
}

struct App {
    opt: Opt,
    link: link::Link,
    t0: Instant,
    player: Option<Player>,
    targets: Vec<Target>,
    outs_rev: u64,
    errs: HashMap<String, String>,
    next_scan: Instant,
    next_shot: Instant,
    count: u32,
    counted: Instant,
    fps: f64,
    drawn: Instant,
    fonts: Arc<Mutex<Vec<String>>>,
    cams: Arc<Mutex<Vec<(String, String)>>>,
    shots: std::sync::mpsc::SyncSender<(String, u32, u32, Vec<u8>)>,
    /// kann sich selbst aktualisieren
    upd: bool,
}

fn screen_name(i: usize, m: &MonitorHandle) -> String {
    m.name().filter(|n| !n.is_empty()).unwrap_or_else(|| format!("Bildschirm {}", i + 1))
}

/// Bildschirm mit dem Namen aus dem Aufbau; „#2“ = der zweite
fn find_screen(list: &[MonitorHandle], want: &str) -> Option<MonitorHandle> {
    if want.is_empty() {
        return list.first().cloned();
    }
    let nr = want.strip_prefix('#').and_then(|n| n.parse::<usize>().ok()).and_then(|n| n.checked_sub(1));
    list.iter().enumerate().find(|(i, m)| screen_name(*i, m) == want || nr == Some(*i)).map(|m| m.1.clone())
}

impl App {
    fn screens(&self, el: &ActiveEventLoop) -> Vec<MonitorHandle> {
        let mut v: Vec<MonitorHandle> = el.available_monitors().collect();
        v.sort_by_key(|m| (m.position().x, m.position().y));
        v
    }

    fn hello(&self, screens: Value) {
        let gpu = self.player.as_ref().map(|p| p.gpu.name()).unwrap_or_default();
        let cams: Vec<Value> = self.cams.lock().unwrap().iter().map(|c| json!({"id": c.0, "name": c.1})).collect();
        let h = json!({"name": self.opt.name, "screens": screens, "cams": cams, "gpu": gpu, "os": std::env::consts::OS,
                       "fonts": *self.fonts.lock().unwrap(), "version": stageupdate::VERSION, "upd": self.upd});
        self.link.lock().unwrap().hello = h;
    }

    /// Fenster an den Aufbau und die angeschlossenen Bildschirme angleichen
    fn windows(&mut self, el: &ActiveEventLoop) {
        let screens = self.screens(el);
        self.hello(screens.iter().enumerate().map(|(i, m)| {
            let (s, p) = (m.size(), m.position());
            json!({"id": screen_name(i, m), "w": s.width, "h": s.height, "x": p.x, "y": p.y, "hz": m.refresh_rate_millihertz().unwrap_or(60000) as f64 / 1000.0})
        }).collect());
        let Some(p) = &self.player else { return };
        let want: Vec<(String, Value)> = p.outs.iter().map(|o| (o.id.clone(), o.conf.clone())).collect();
        self.errs.clear();
        let mut keep = Vec::new();
        for (id, o) in want {
            let full = o["mode"] != "window";
            let screen = find_screen(&screens, o["screen"].as_str().unwrap_or(""));
            if full && screen.is_none() {
                self.errs.insert(id, format!("Bildschirm „{}“ ist nicht angeschlossen", o["screen"].as_str().unwrap_or("")));
                continue;
            }
            let place = screen.as_ref().map(|m| format!("{:?} {:?}", m.position(), m.size())).unwrap_or_default();
            let sig = format!("{} {full} {place}", o["screen"]);
            if let Some(i) = self.targets.iter().position(|t| t.id == id && (t.sig == sig || !full && t.sig.contains(" false "))) {
                let t = self.targets.remove(i);
                keep.push(t);
                continue;
            }
            match self.open(el, &id, &o, sig, screen.filter(|_| full)) {
                Ok(t) => keep.push(t),
                Err(e) => {
                    eprintln!("[bild] Ausgang {id}: {e}");
                    self.errs.insert(id, e);
                }
            }
        }
        self.targets = keep;
        self.pace();
    }

    /// Nur der schnellste Ausgang wartet auf seinen Bildschirm; sonst bremsten sich verschiedene Bildraten gegenseitig
    fn pace(&mut self) {
        let Some(p) = &self.player else { return };
        self.targets.sort_by(|a, b| b.hz.total_cmp(&a.hz));
        for (i, t) in self.targets.iter_mut().enumerate() {
            let modes = t.surface.get_capabilities(&p.gpu.adapter).present_modes;
            let mode = if i > 0 && modes.contains(&PresentMode::Mailbox) { PresentMode::Mailbox } else { PresentMode::Fifo };
            if t.conf.present_mode != mode {
                t.conf.present_mode = mode;
                t.surface.configure(&p.gpu.device, &t.conf);
            }
        }
    }

    fn open(&mut self, el: &ActiveEventLoop, id: &str, o: &Value, sig: String, screen: Option<MonitorHandle>) -> Result<Target, String> {
        let name = o["name"].as_str().filter(|n| !n.is_empty()).unwrap_or(id);
        let hz = screen.as_ref().and_then(|m| m.refresh_rate_millihertz()).unwrap_or(60000) as f64 / 1000.0;
        let full = screen.is_some();
        let mut a = Window::default_attributes().with_title(format!("StageSync Bild – {name}")).with_inner_size(winit::dpi::LogicalSize::new(960, 540));
        if let Some(m) = screen {
            // Größe auch von Hand: ohne Fensterverwaltung (reiner Zuspielrechner) wirkt „Vollbild“ nicht
            a = a.with_position(m.position()).with_inner_size(m.size()).with_decorations(false).with_fullscreen(Some(Fullscreen::Borderless(Some(m))));
        }
        let window = Arc::new(el.create_window(a).map_err(|e| e.to_string())?);
        window.set_cursor_visible(!full);
        let p = self.player.as_ref().unwrap();
        let surface = p.gpu.instance.create_surface(window.clone()).map_err(|e| e.to_string())?;
        let caps = surface.get_capabilities(&p.gpu.adapter);
        let size = window.inner_size();
        let mut conf = surface.get_default_config(&p.gpu.adapter, size.width.max(1), size.height.max(1)).ok_or("Grafikkarte kann diesen Bildschirm nicht ansteuern")?;
        conf.format = [TextureFormat::Bgra8Unorm, TextureFormat::Rgba8Unorm].into_iter().find(|f| caps.formats.contains(f)).unwrap_or(conf.format);
        conf.present_mode = PresentMode::Fifo;
        conf.desired_maximum_frame_latency = 2;
        surface.configure(&p.gpu.device, &conf);
        Ok(Target { id: id.into(), sig, window, surface, conf, hz })
    }

    fn draw(&mut self) {
        let Some(p) = &mut self.player else { return };
        if self.targets.is_empty() {
            thread::sleep(Duration::from_millis(10));
        }
        // Bilder, die jetzt gezeichnet werden, sind etwa eineinhalb Bildwechsel später zu sehen
        let step = self.targets.first().map(|t| 1.0 / t.hz).unwrap_or(0.0);
        // Bremst der Bildschirm nicht (Fernzugriff, manche Treiber), nicht ungebremst zeichnen: das nähme dem Ton Rechenzeit weg
        if let Some(d) = Duration::from_secs_f64(step * 0.85).checked_sub(self.drawn.elapsed()) {
            thread::sleep(d);
        }
        self.drawn = Instant::now();
        let t = p.time(self.t0.elapsed().as_secs_f64(), step, 1.5 * step);
        p.update(t);
        for g in &mut self.targets {
            let tex = match g.surface.get_current_texture() {
                CurrentSurfaceTexture::Success(x) => x,
                CurrentSurfaceTexture::Suboptimal(x) => {
                    let s = g.window.inner_size();
                    if (s.width.max(1), s.height.max(1)) != (g.conf.width, g.conf.height) {
                        drop(x);
                        (g.conf.width, g.conf.height) = (s.width.max(1), s.height.max(1));
                        g.surface.configure(&p.gpu.device, &g.conf);
                        continue;
                    }
                    x
                }
                CurrentSurfaceTexture::Outdated | CurrentSurfaceTexture::Lost => {
                    let s = g.window.inner_size();
                    (g.conf.width, g.conf.height) = (s.width.max(1), s.height.max(1));
                    g.surface.configure(&p.gpu.device, &g.conf);
                    continue;
                }
                _ => continue,
            };
            let Some(o) = p.outs.iter().find(|o| o.id == g.id) else { continue };
            let mut enc = p.gpu.device.create_command_encoder(&Default::default());
            p.gpu.show(&mut enc, &tex.texture.create_view(&Default::default()), g.conf.format, &o.plan);
            p.gpu.queue.submit([enc.finish()]);
            p.gpu.queue.present(tex);
        }
        self.count += 1;
        self.report();
    }

    fn report(&mut self) {
        let Some(p) = &mut self.player else { return };
        if self.counted.elapsed().as_secs_f64() >= 1.0 {
            self.fps = self.count as f64 / self.counted.elapsed().as_secs_f64();
            (self.count, self.counted) = (0, Instant::now());
            let s = p.status(self.fps, &self.errs);
            self.link.lock().unwrap().status = s;
        }
        if p.watch && Instant::now() >= self.next_shot {
            self.next_shot = Instant::now() + Duration::from_millis(250);
            let list: Vec<(String, &OutPlan)> = p.outs.iter().map(|o| (o.id.clone(), &o.plan)).collect();
            // kleine Kontrollbilder; Packen und Schicken macht ein eigener Faden
            for (id, plan) in list {
                let d = p.gpu.shot(plan, 480, 270);
                self.shots.try_send((id, 480, 270, d)).ok();
            }
        }
    }
}

impl ApplicationHandler for App {
    fn resumed(&mut self, el: &ActiveEventLoop) {
        el.set_control_flow(ControlFlow::Poll);
        self.windows(el);
    }

    fn window_event(&mut self, _: &ActiveEventLoop, id: WindowId, e: WindowEvent) {
        match e {
            WindowEvent::Resized(s) => {
                if let (Some(t), Some(p)) = (self.targets.iter_mut().find(|t| t.window.id() == id), &self.player) {
                    (t.conf.width, t.conf.height) = (s.width.max(1), s.height.max(1));
                    t.surface.configure(&p.gpu.device, &t.conf);
                }
            }
            // geschlossen kommt es beim nächsten Abgleich wieder: abschalten geht in der App
            WindowEvent::CloseRequested => self.targets.retain(|t| t.window.id() != id),
            _ => {}
        }
    }

    fn about_to_wait(&mut self, el: &ActiveEventLoop) {
        let rev = self.player.as_ref().map(|p| p.outs_rev).unwrap_or(0);
        if rev != self.outs_rev || Instant::now() >= self.next_scan {
            self.outs_rev = rev;
            self.next_scan = Instant::now() + Duration::from_secs(2);
            self.windows(el);
        }
        self.draw();
    }
}

/// ohne Fenster: malt im Takt von 60 Hz und legt auf Wunsch Bilder ab, benannt nach Ausgang und Zeit des Servers (ms)
fn headless(mut app: App, size: (u32, u32)) {
    app.hello(json!([{"id": "headless", "w": size.0, "h": size.1, "x": 0, "y": 0, "hz": 60}]));
    let mut next_dump = 0.0;
    let mut next = Instant::now();
    if let Some(d) = &app.opt.dump {
        std::fs::create_dir_all(d).ok();
    }
    let mut tick = 0u32;
    loop {
        next += Duration::from_micros(16_667);
        if let Some(d) = next.checked_duration_since(Instant::now()) {
            thread::sleep(d);
        } else {
            next = Instant::now();
        }
        let now = app.t0.elapsed().as_secs_f64();
        let p = app.player.as_mut().unwrap();
        let t = p.time(now, 1.0 / 60.0, 0.0);
        p.update(t);
        if let Some(dir) = app.opt.dump.clone().filter(|_| now >= next_dump && !p.outs.is_empty()) {
            next_dump = now + 1.0 / app.opt.dump_fps;
            for i in 0..p.outs.len() {
                let d = p.gpu.shot(&p.outs[i].plan, size.0, size.1);
                let f = dir.join(format!("{}_{:09}.png", p.outs[i].id, (t * 1000.0).round() as i64));
                image::save_buffer(f, &d, size.0, size.1, image::ColorType::Rgba8).ok();
            }
        }
        app.count += 1;
        tick += 1;
        app.report();
        if tick % 120 == 0 {
            app.hello(json!([{"id": "headless", "w": size.0, "h": size.1, "x": 0, "y": 0, "hz": 60}]));
        }
    }
}

fn main() {
    let opt = options().unwrap_or_else(|e| {
        eprintln!("stagevideo: {e}");
        std::process::exit(2);
    });
    let t0 = Instant::now();
    let link: link::Link = Arc::default();
    let files = files::Files::start(link.clone(), opt.media.clone(), opt.pin.clone());
    let fonts: Arc<Mutex<Vec<String>>> = Arc::default();
    let cams: Arc<Mutex<Vec<(String, String)>>> = Arc::default();
    {
        let (fonts, cams) = (fonts.clone(), cams.clone());
        thread::spawn(move || {
            *fonts.lock().unwrap() = text::families();
            loop {
                let c = source::cameras();
                *cams.lock().unwrap() = c;
                thread::sleep(Duration::from_secs(if cfg!(target_os = "linux") { 5 } else { 60 }));
            }
        });
    }
    let (shots, rx) = std::sync::mpsc::sync_channel::<(String, u32, u32, Vec<u8>)>(8);
    {
        let (link, pin) = (link.clone(), opt.pin.clone());
        thread::spawn(move || {
            for (id, w, h, d) in rx {
                let rgb: Vec<u8> = d.chunks(4).flat_map(|p| [p[0], p[1], p[2]]).collect();
                let mut jpg = Vec::new();
                let ok = image::codecs::jpeg::JpegEncoder::new_with_quality(&mut jpg, 75).encode(&rgb, w, h, image::ExtendedColorType::Rgb8).is_ok();
                let host = link.lock().unwrap().http.clone();
                if ok && !host.is_empty() {
                    link::http(&host, &format!("POST /video/preview?id={}&pin={}", link::pct(&id), link::pct(&pin)), &jpg).ok();
                }
            }
        });
    }
    let event_loop = if opt.headless.is_some() { None } else {
        match EventLoop::new() {
            Ok(e) => Some(e),
            Err(e) => {
                eprintln!("stagevideo: kein Bildschirm erreichbar: {e}");
                std::process::exit(1);
            }
        }
    };
    let desc = match &event_loop {
        Some(e) => wgpu::InstanceDescriptor::new_with_display_handle_from_env(Box::new(e.owned_display_handle())),
        None => wgpu::InstanceDescriptor::new_without_display_handle_from_env(),
    };
    let gpu = Gpu::new(wgpu::Instance::new(desc), None).unwrap_or_else(|e| {
        eprintln!("stagevideo: {e}");
        std::process::exit(1);
    });
    eprintln!("[bild] „{}“ zeichnet mit {}", opt.name, gpu.name());
    link::spawn(link.clone(), opt.servers.clone(), opt.pin.clone(), t0);
    let player = Player::new(gpu, link.clone(), files, opt.name.clone());
    let home = stageupdate::Home::find();
    if home.is_some() {
        // läuft es so lange, taugt eine neue Version etwas
        thread::spawn(|| {
            thread::sleep(Duration::from_secs(8));
            if let Some(h) = stageupdate::Home::find() {
                h.confirm("bild");
            }
        });
    }
    let now = Instant::now();
    let mut app = App { link, t0, drawn: now, player: Some(player), targets: vec![], outs_rev: 0, errs: HashMap::new(), next_scan: now, next_shot: now, count: 0, counted: now,
                        fps: 0.0, fonts, cams, shots, opt, upd: stageupdate::started_by_ctl() && home.is_some_and(|h| h.writable()) };
    match event_loop {
        None => headless(app, app_size()),
        Some(e) => {
            let mut awake = stay_awake();
            e.run_app(&mut app).ok();
            if let Some(c) = &mut awake {
                c.kill().ok();
            }
        }
    }
}

fn app_size() -> (u32, u32) {
    options().ok().and_then(|o| o.headless).unwrap_or((960, 540))
}
