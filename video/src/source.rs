//! Bildquellen: Filme, Kameras und Netzströme über ffmpeg als eigenen Prozess (stürzt er ab, fehlt ein Bild und nicht die
//! ganze Ausgabe), Standbilder und Texte aus einem eigenen Faden.

use crate::text;
use serde_json::Value;
use stagecore::video::{tool, Play};
use std::io::{BufRead, BufReader};
use std::path::{Path, PathBuf};
use std::process::{Child, Command, Stdio};
use std::sync::mpsc::{channel, sync_channel, Receiver, TryRecvError};
use std::sync::{Arc, Mutex};
use std::thread;
use std::time::{Duration, Instant};

/// Bilder, die jeder Dekoder vorhält
const QUEUE: usize = 8;

/// Aufbau eines Bildes aus ffmpeg: Y, U, V (halbe Auflösung), dazu A in voller
#[derive(Clone, Debug, PartialEq, Default)]
pub struct Fmt {
    pub w: usize,
    pub h: usize,
    /// Breite eines Bildpunkts im Verhältnis zur Höhe
    pub par: f64,
    pub alpha: bool,
    /// voller Wertebereich (0–255 statt 16–235)
    pub full: bool,
}

impl Fmt {
    pub fn chroma(&self) -> (usize, usize) {
        (self.w.div_ceil(2), self.h.div_ceil(2))
    }
    fn bytes(&self) -> usize {
        let (cw, ch) = self.chroma();
        self.w * self.h * if self.alpha { 2 } else { 1 } + 2 * cw * ch
    }
}

pub struct Frame {
    pub n: i64,
    pub fmt: Fmt,
    pub data: Vec<u8>,
}

pub struct Rgba {
    pub w: u32,
    pub h: u32,
    pub data: Vec<u8>,
}

pub fn ffmpeg() -> Command {
    let mut c = Command::new(tool("ffmpeg"));
    #[cfg(windows)]
    {
        use std::os::windows::process::CommandExt;
        c.creation_flags(0x0800_0000); // kein Konsolenfenster über dem Bild
    }
    c.args(["-hide_banner", "-loglevel", "error", "-nostdin"]);
    c
}

fn kill(mut c: Child) {
    c.kill().ok();
    thread::spawn(move || c.wait());
}

/// Kopf eines YUV4MPEG2-Stroms
fn y4m_head(line: &str) -> Option<Fmt> {
    let mut f = Fmt { par: 1.0, ..Fmt::default() };
    for p in line.strip_prefix("YUV4MPEG2 ")?.split_whitespace() {
        let v = p.get(1..)?;
        match p.as_bytes()[0] {
            b'W' => f.w = v.parse().ok()?,
            b'H' => f.h = v.parse().ok()?,
            b'A' => {
                let (a, b) = v.split_once(':')?;
                let r = a.parse::<f64>().ok()? / b.parse::<f64>().ok()?;
                f.par = if r.is_finite() && r > 0.0 { r } else { 1.0 };
            }
            b'X' if v == "COLORRANGE=FULL" => f.full = true,
            _ => {}
        }
    }
    (f.w > 0 && f.h > 0).then_some(f)
}

fn read_frame(r: &mut impl BufRead, f: &Fmt, y4m: bool, mut buf: Vec<u8>) -> Option<Vec<u8>> {
    if y4m {
        let mut l = Vec::new();
        r.read_until(b'\n', &mut l).ok()?;
        if !l.starts_with(b"FRAME") {
            return None;
        }
    }
    buf.resize(f.bytes(), 0);
    r.read_exact(&mut buf).ok()?;
    Some(buf)
}

/// ab `start` abspielbereiter Film
struct Decoder {
    child: Option<Child>,
    rx: Receiver<Frame>,
    back: std::sync::mpsc::Sender<Vec<u8>>,
    front: Option<Frame>,
    /// verlangte Stelle
    asked: f64,
    /// Stelle des ersten Bildes
    start: f64,
    fps: f64,
    /// Nummer des zuletzt gezeigten Bildes
    last: i64,
    born: Instant,
    ended: bool,
}

/// Was der Server über die Datei weiß
#[derive(Clone, Debug)]
pub struct Info {
    pub path: PathBuf,
    pub fps: f64,
    pub w: usize,
    pub h: usize,
    pub alpha: bool,
    pub hdr: bool,
    pub hw: bool,
}

impl Info {
    pub fn new(path: PathBuf, m: &Value, hw: bool) -> Info {
        let n = |k: &str| m[k].as_f64().unwrap_or(0.0);
        Info { path, fps: if n("fps") > 0.0 { n("fps") } else { 25.0 }, w: n("w") as usize, h: n("h") as usize, alpha: m["alpha"] == true,
               hdr: m["hdr"] == true, hw }
    }
}

impl Decoder {
    fn open(i: &Info, asked: f64) -> Decoder {
        // auf das Bild, das an der Stelle zu sehen ist; ffmpeg fängt sonst mit dem nächsten an
        let first = (asked.max(0.0) * i.fps + 0.001).floor();
        let start = first / i.fps;
        let mut c = ffmpeg();
        if i.hw {
            c.args(["-hwaccel", "auto"]);
        }
        // Filme mit Deckkraft: die eingebauten VP8/VP9-Dekoder lassen sie weg
        if i.alpha && i.path.extension().is_some_and(|e| e.eq_ignore_ascii_case("webm")) {
            c.args(["-c:v", "libvpx-vp9"]);
        }
        c.args(["-ss", &format!("{:.5}", ((first - 0.25) / i.fps).max(0.0)), "-i"]).arg(&i.path).args(["-an", "-sn", "-dn", "-map", "0:v:0"]);
        let mut vf = Vec::new();
        if i.hdr {
            vf.push("zscale=t=linear:npl=203,format=gbrpf32le,zscale=p=bt709,tonemap=hable:desat=0,zscale=t=bt709:m=bt709:r=tv".to_string());
        }
        let fmt = Fmt { w: i.w.next_multiple_of(2), h: i.h.next_multiple_of(2), par: 1.0, alpha: true, full: false };
        if i.alpha {
            vf.push(format!("scale={}:{}:out_range=tv", fmt.w, fmt.h));
        }
        if !vf.is_empty() {
            c.args(["-vf", &vf.join(",")]);
        }
        c.args(["-fps_mode", "cfr", "-r", &format!("{:.6}", i.fps)]);
        if i.alpha {
            c.args(["-pix_fmt", "yuva420p", "-f", "rawvideo", "-"]);
        } else {
            c.args(["-pix_fmt", "yuv420p", "-f", "yuv4mpegpipe", "-strict", "-1", "-"]);
        }
        let mut child = c.stdin(Stdio::null()).stdout(Stdio::piped()).stderr(Stdio::inherit()).spawn().ok();
        let (tx, rx) = sync_channel(QUEUE);
        let (back, free) = channel::<Vec<u8>>();
        if let Some(out) = child.as_mut().and_then(|c| c.stdout.take()) {
            let raw = i.alpha.then_some(fmt);
            thread::spawn(move || {
                let mut r = BufReader::with_capacity(1 << 20, out);
                let y4m = raw.is_none();
                let fmt = raw.or_else(|| {
                    let mut l = String::new();
                    r.read_line(&mut l).ok()?;
                    y4m_head(&l)
                });
                let Some(fmt) = fmt else { return };
                let mut n = 0;
                while let Some(data) = read_frame(&mut r, &fmt, y4m, free.try_recv().unwrap_or_default()) {
                    if tx.send(Frame { n, fmt: fmt.clone(), data }).is_err() {
                        return;
                    }
                    n += 1;
                }
            });
        }
        Decoder { child, rx, back, front: None, asked, start, fps: i.fps, last: -1, born: Instant::now(), ended: false }
    }

    fn peek(&mut self) -> Option<&Frame> {
        if self.front.is_none() && !self.ended {
            match self.rx.try_recv() {
                Ok(f) => self.front = Some(f),
                Err(TryRecvError::Disconnected) => self.ended = true,
                Err(TryRecvError::Empty) => {}
            }
        }
        self.front.as_ref()
    }

    fn last_pos(&self) -> f64 {
        self.start + self.last.max(0) as f64 / self.fps
    }

    /// Kann dieser Dekoder die Stelle `pos` zeigen, ohne zurückzugehen oder lange aufzuholen?
    fn covers(&self, pos: f64) -> bool {
        if pos < self.start - 0.5 || (self.last >= 0 && pos < self.last_pos() - 1.5 / self.fps) {
            return false;
        }
        self.ended || pos - self.last_pos() < 2.0 || (self.last < 0 && self.born.elapsed() < Duration::from_secs(10))
    }

    /// Das Bild für `pos`, wenn es ein neues ist
    fn take(&mut self, pos: f64) -> Option<Frame> {
        let x = (pos - self.start) * self.fps;
        // ±0,15 Bilder Spiel: läuft der Bildschirm fast im Takt des Films, soll Zittern der Uhr kein Bild verdoppeln
        let d = x - self.last as f64;
        let want = if self.last >= 0 && (0.85..2.15).contains(&d) { self.last + 1 } else { (x + 0.001).floor() as i64 };
        let want = want.max(0);
        let mut got: Option<Frame> = None;
        while self.peek().is_some_and(|f| f.n <= want) {
            if let Some(old) = got.take() {
                self.back.send(old.data).ok();
            }
            got = self.front.take();
        }
        if let Some(g) = &got {
            self.last = g.n;
        }
        got
    }
}

impl Drop for Decoder {
    fn drop(&mut self) {
        if let Some(c) = self.child.take() {
            kill(c);
        }
    }
}

/// Film mit Abspielstelle; hält für Schleifen und Sprünge den nächsten Abschnitt bereit
pub struct Movie {
    pub info: Info,
    cur: Decoder,
    next: Option<Decoder>,
    /// wie oft neu angesetzt werden musste, weil nichts bereit war
    pub late: u32,
}

impl Movie {
    pub fn open(info: Info, start: f64) -> Movie {
        Movie { cur: Decoder::open(&info, start), next: None, info, late: 0 }
    }

    pub fn covers(&self, pos: f64) -> bool {
        self.cur.covers(pos) && pos - self.cur.start.max(self.cur.last_pos()) < 1.0
    }

    /// erstes Bild ist da
    pub fn ready(&mut self) -> bool {
        self.cur.last >= 0 || self.cur.peek().is_some()
    }

    pub fn tick(&mut self, play: &Play, t: f64) -> Option<Frame> {
        let pos = play.at(t);
        if !self.cur.covers(pos) {
            match self.next.take().filter(|n| n.covers(pos)) {
                Some(n) => self.cur = n,
                None => {
                    self.late += 1;
                    // so weit voraus ansetzen, wie das Öffnen dauert
                    let ahead = if play.rate > 0.0 { 0.15 * play.rate } else { 0.0 };
                    self.cur = Decoder::open(&self.info, pos + ahead);
                }
            }
        }
        match play.next.filter(|_| play.rate > 0.0) {
            Some(n) if self.next.as_ref().is_none_or(|d| (d.asked - n).abs() > 1e-3) => self.next = Some(Decoder::open(&self.info, n)),
            None => self.next = None,
            _ => {}
        }
        self.cur.take(pos)
    }

    pub fn recycle(&self, f: Frame) {
        self.cur.back.send(f.data).ok();
    }
}

/// Kamera oder Netzstrom: immer das neueste Bild
pub struct Live {
    args: Vec<String>,
    child: Option<Child>,
    slot: Arc<Mutex<Option<Frame>>>,
    retry: Instant,
}

/// Kameras an diesem Rechner: (Kennung für `cam:…`, Name)
pub fn cameras() -> Vec<(String, String)> {
    if cfg!(target_os = "linux") {
        let mut v: Vec<(String, String)> = std::fs::read_dir("/sys/class/video4linux").into_iter().flatten().flatten()
            // jedes Gerät hat weitere Knoten nur für Zusatzdaten
            .filter(|d| std::fs::read_to_string(d.path().join("index")).is_ok_and(|i| i.trim() == "0"))
            .map(|d| (format!("/dev/{}", d.file_name().to_string_lossy()),
                      std::fs::read_to_string(d.path().join("name")).unwrap_or_default().trim().to_string())).collect();
        v.sort();
        return v;
    }
    let dev = if cfg!(windows) { ["dshow", "dummy"] } else { ["avfoundation", ""] };
    let mut c = ffmpeg();
    c.args(["-loglevel", "info", "-f", dev[0], "-list_devices", "true", "-i", dev[1]]).stdin(Stdio::null());
    let Ok(o) = c.output() else { return vec![] };
    camera_list(&String::from_utf8_lossy(&o.stderr))
}

/// Geräteliste aus der Meldung von ffmpeg (dshow: `"Name" (video)`, avfoundation: `[0] Name` unter „video devices“)
fn camera_list(text: &str) -> Vec<(String, String)> {
    let (mut out, mut video) = (Vec::new(), false);
    for l in text.lines() {
        let l = l.split_once("] ").map(|x| x.1).unwrap_or(l).trim();
        if l.contains("video devices") {
            video = true;
        } else if l.contains("audio devices") {
            video = false;
        } else if let Some(n) = l.strip_suffix("(video)").map(|n| n.trim().trim_matches('"').to_string()) {
            out.push((n.clone(), n));
        } else if let Some((_, n)) = l.strip_prefix('[').and_then(|x| x.split_once("] ")).filter(|_| video) {
            if !n.starts_with("Capture screen") {
                out.push((n.to_string(), n.to_string()));
            }
        }
    }
    out
}

fn live_args(src: &str) -> Option<Vec<String>> {
    let v = |a: &[&str]| a.iter().map(|s| s.to_string()).collect::<Vec<_>>();
    let low = ["-fflags", "nobuffer", "-flags", "low_delay"];
    if let Some(u) = src.strip_prefix("url:") {
        let ok = ["rtsp://", "rtsps://", "rtmp://", "srt://", "http://", "https://", "udp://", "rtp://", "tcp://"].iter().any(|p| u.starts_with(p));
        let mut a = v(&low);
        if u.starts_with("rtsp") {
            a.extend(v(&["-rtsp_transport", "tcp"]));
        }
        a.extend(v(&["-i", u]));
        return ok.then_some(a);
    }
    // cam:<Gerät>[?1280x720[@30]]
    let (dev, opt) = src.strip_prefix("cam:")?.split_once('?').map(|(d, o)| (d, Some(o))).unwrap_or((src.strip_prefix("cam:")?, None));
    let mut a = v(&low);
    if let Some((size, fps)) = opt.map(|o| o.split_once('@').unwrap_or((o, ""))) {
        if size.split_once('x').is_some_and(|(w, h)| w.parse::<u32>().is_ok() && h.parse::<u32>().is_ok()) {
            a.extend(v(&["-video_size", size]));
        }
        if fps.parse::<f64>().is_ok() {
            a.extend(v(&["-framerate", fps]));
        }
    }
    a.extend(if cfg!(windows) {
        v(&["-rtbufsize", "200M", "-f", "dshow", "-i", &format!("video={dev}")])
    } else if cfg!(target_os = "macos") {
        v(&["-f", "avfoundation", "-i", &format!("{dev}:none")])
    } else {
        v(&["-f", "v4l2", "-i", dev])
    });
    (!dev.is_empty()).then_some(a)
}

impl Live {
    pub fn open(src: &str) -> Option<Live> {
        Some(Live { args: live_args(src)?, child: None, slot: Arc::default(), retry: Instant::now() })
    }

    pub fn tick(&mut self) -> Option<Frame> {
        if self.child.as_mut().is_none_or(|c| !matches!(c.try_wait(), Ok(None))) && Instant::now() >= self.retry {
            // abgerissen (Stecker, WLAN): alle 2 s neu versuchen, das letzte Bild bleibt stehen
            self.retry = Instant::now() + Duration::from_secs(2);
            let mut c = ffmpeg();
            c.args(&self.args).args(["-an", "-pix_fmt", "yuv420p", "-f", "yuv4mpegpipe", "-strict", "-1", "-"]);
            self.child = c.stdin(Stdio::null()).stdout(Stdio::piped()).spawn().ok();
            if let Some(out) = self.child.as_mut().and_then(|c| c.stdout.take()) {
                let slot = self.slot.clone();
                thread::spawn(move || {
                    let mut r = BufReader::with_capacity(1 << 20, out);
                    let mut l = String::new();
                    let Some(fmt) = r.read_line(&mut l).ok().and_then(|_| y4m_head(&l)) else { return };
                    let mut spare = Vec::new();
                    while let Some(data) = read_frame(&mut r, &fmt, true, std::mem::take(&mut spare)) {
                        if let Some(old) = slot.lock().unwrap().replace(Frame { n: 0, fmt: fmt.clone(), data }) {
                            spare = old.data;
                        }
                    }
                });
            }
        }
        self.slot.lock().unwrap().take()
    }
}

impl Drop for Live {
    fn drop(&mut self) {
        if let Some(c) = self.child.take() {
            kill(c);
        }
    }
}

/// Standbild laden, richtig herum gedreht und höchstens `max` groß
fn load_image(p: &Path, max: u32) -> Result<Rgba, String> {
    use image::ImageDecoder;
    let direct = || -> Result<image::DynamicImage, String> {
        let r = image::ImageReader::open(p).and_then(|r| r.with_guessed_format()).map_err(|e| e.to_string())?;
        let mut d = r.into_decoder().map_err(|e| e.to_string())?;
        let turn = d.orientation().unwrap_or(image::metadata::Orientation::NoTransforms);
        let mut i = image::DynamicImage::from_decoder(d).map_err(|e| e.to_string())?;
        i.apply_orientation(turn);
        Ok(i)
    };
    let img = direct().or_else(|_| {
        // was die eigene Bibliothek nicht kennt, liest ffmpeg
        let o = ffmpeg().arg("-i").arg(p).args(["-frames:v", "1", "-c:v", "png", "-f", "image2pipe", "-"]).output().map_err(|e| e.to_string())?;
        image::load_from_memory(&o.stdout).map_err(|e| e.to_string())
    })?;
    let img = if img.width().max(img.height()) > max { img.resize(max, max, image::imageops::FilterType::Triangle) } else { img };
    let i = img.into_rgba8();
    Ok(Rgba { w: i.width(), h: i.height(), data: i.into_raw() })
}

/// Bild oder Text, im Hintergrund fertig gemacht
pub struct Still(Receiver<Result<Rgba, String>>);

impl Still {
    pub fn image(p: PathBuf, max: u32) -> Still {
        let (tx, rx) = channel();
        thread::spawn(move || tx.send(load_image(&p, max)));
        Still(rx)
    }
    pub fn text(words: String, style: Value, size: (u32, u32), max: u32) -> Still {
        let (tx, rx) = channel();
        thread::spawn(move || tx.send(Ok(text::draw(&words, &style, size, max))));
        Still(rx)
    }
    pub fn take(&self) -> Option<Result<Rgba, String>> {
        self.0.try_recv().ok()
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn kopf_und_kameras() {
        let f = y4m_head("YUV4MPEG2 W641 H360 F25:1 Ip A4:3 C420mpeg2 XYSCSS=420MPEG2 XCOLORRANGE=FULL\n").unwrap();
        assert_eq!((f.w, f.h, f.full, f.chroma(), f.bytes()), (641, 360, true, (321, 180), 641 * 360 + 2 * 321 * 180));
        assert!((f.par - 4.0 / 3.0).abs() < 1e-9);
        assert!(y4m_head("RIFF").is_none());
        let win = "[dshow @ 0x1] \"HD Webcam\" (video)\n[dshow @ 0x1]   Alternative name \"@device\"\n[dshow @ 0x1] \"Mikrofon\" (audio)";
        assert_eq!(camera_list(win), [("HD Webcam".to_string(), "HD Webcam".to_string())]);
        let mac = "[AVFoundation indev @ 0x7] AVFoundation video devices:\n[AVFoundation indev @ 0x7] [0] FaceTime HD\n\
                   [AVFoundation indev @ 0x7] [1] Capture screen 0\n[AVFoundation indev @ 0x7] AVFoundation audio devices:\n[AVFoundation indev @ 0x7] [0] Mikro";
        assert_eq!(camera_list(mac).len(), 1);
        assert_eq!(live_args("cam:/dev/video0?1280x720@30").unwrap()[4..8], ["-video_size", "1280x720", "-framerate", "30"]);
        assert!(live_args("url:file:///etc/passwd").is_none());
    }

    fn film(name: &str, enc: &[&str]) -> Option<PathBuf> {
        let p = std::env::temp_dir().join(format!("stagevideo-{}-{name}", std::process::id()));
        let ok = ffmpeg().args(["-y", "-f", "lavfi", "-i", "testsrc=s=320x180:r=25:d=4"]).args(enc).arg(&p).status().is_ok_and(|s| s.success());
        if !ok {
            eprintln!("übersprungen: ffmpeg fehlt");
        }
        ok.then_some(p)
    }

    /// spielt in Echtzeit und merkt sich, welches Bild wann kam
    fn run(m: &mut Movie, p: &Play, from: f64, to: f64) -> Vec<(f64, i64)> {
        let (t0, mut out) = (Instant::now(), Vec::new());
        loop {
            let t = from + t0.elapsed().as_secs_f64();
            if t > to {
                return out;
            }
            if let Some(f) = m.tick(p, t) {
                out.push((t, (m.cur.start * 25.0).round() as i64 + f.n));
                m.recycle(f);
            }
            thread::sleep(Duration::from_millis(4));
        }
    }

    #[test]
    fn film_laeuft_im_takt_und_springt_ohne_luecke() {
        let Some(p) = film("a.mp4", &["-c:v", "libx264", "-pix_fmt", "yuv420p"]) else { return };
        let info = Info { path: p.clone(), fps: 25.0, w: 320, h: 180, alpha: false, hdr: false, hw: false };
        let mut m = Movie::open(info, 1.0);
        while !m.ready() {
            thread::sleep(Duration::from_millis(5));
        }
        // Abschnitt 1,0–2,2, danach zurück auf 0,4
        let play = Play { t: 10.0, pos: 1.0, rate: 1.0, end: 2.2, next: Some(0.4) };
        let got = run(&mut m, &play, 10.0, 12.0);
        for (t, n) in &got {
            let want = play.at(*t) * 25.0;
            assert!((*n as f64 - want).abs() <= 1.3, "bei {t:.3}: Bild {n}, erwartet {want:.1}");
        }
        assert!(got.len() >= 47, "kein Bild ausgelassen: {}", got.len());
        assert_eq!(m.late, 0);
        std::fs::remove_file(p).ok();
    }

    #[test]
    fn faengt_mit_dem_richtigen_bild_an() {
        // jedes Bild ist so hell wie seine Nummer
        let Some(p) = film("c.mp4", &["-vf", "geq=lum='16+2*N':cb=128:cr=128", "-c:v", "libx264", "-qp", "0", "-g", "30", "-pix_fmt", "yuv420p"]) else { return };
        let info = Info { path: p.clone(), fps: 25.0, w: 320, h: 180, alpha: false, hdr: false, hw: false };
        for (at, want) in [(0.0, 0), (0.03, 0), (0.04, 1), (1.0, 25), (1.01, 25), (1.21, 30), (1.239, 30), (2.3617, 59), (3.99, 99)] {
            let d = Decoder::open(&info, at);
            for k in 0..3.min(100 - want) {
                let f = d.rx.recv_timeout(Duration::from_secs(10)).unwrap();
                assert_eq!((f.data[0] as i64 - 16) / 2, want + k, "ab {at}, Bild {k}");
            }
            assert!((d.start - want as f64 / 25.0).abs() < 1e-9);
        }
        std::fs::remove_file(p).ok();
    }

    #[test]
    fn deckkraft_kommt_mit() {
        let Some(p) = film("b.mov", &["-vf", "format=rgba,colorchannelmixer=aa=0.5", "-c:v", "prores_ks", "-profile:v", "4444", "-pix_fmt", "yuva444p10le"])
        else { return };
        let mut m = Movie::open(Info { path: p.clone(), fps: 25.0, w: 320, h: 180, alpha: true, hdr: false, hw: false }, 0.0);
        let play = Play { t: 0.0, pos: 0.0, rate: 0.0, end: 4.0, next: None };
        let t0 = Instant::now();
        let f = loop {
            if let Some(f) = m.tick(&play, 0.0) {
                break f;
            }
            assert!(t0.elapsed() < Duration::from_secs(10));
            thread::sleep(Duration::from_millis(5));
        };
        assert!(f.fmt.alpha && f.data.len() == 320 * 180 * 2 + 2 * 160 * 90);
        let a = f.data[f.data.len() - 320 * 90];
        assert!((120..=135).contains(&a), "{a}");
        std::fs::remove_file(p).ok();
    }
}
