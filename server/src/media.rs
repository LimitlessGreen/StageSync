//! Audio-Dateien der Shows: `<data>/media/` enthält die Originale (auch von Hand hineinkopierte), `.fertig/` darin die
//! auf 48 kHz umgewandelten Fassungen für die Engine, dazu Länge, Lautheit (EBU R128) und Wellenform.
//!
//! Alles Langsame macht ein eigener Thread mit ffmpeg bei niedriger Priorität; der Takt des Wirts fragt nur `rev` ab.

use serde_json::{json, Value};
use std::collections::BTreeMap;
use std::fs;
use std::io::{Read, Write};
use std::path::{Path, PathBuf};
use std::process::{Command, Stdio};
use std::sync::atomic::{AtomicU64, Ordering};
use std::sync::mpsc::{channel, Receiver, RecvTimeoutError, Sender};
use std::sync::{Arc, Mutex};
use std::thread;
use std::time::{Duration, UNIX_EPOCH};

/// Werte der Wellenform je Sekunde (je einer für Tiefst- und Höchstwert)
pub const PEAKS: usize = 200;
const SR: usize = 48000;
const TYPES: [&str; 17] = ["wav", "aif", "aiff", "flac", "mp3", "m4a", "aac", "ogg", "opus", "oga", "wma", "caf", "w64", "mp4", "mov",
                           "mkv", "webm"];

#[derive(Clone, Debug, PartialEq, Default)]
pub struct Item {
    /// Größe und Änderungszeit des Originals
    pub stamp: String,
    /// Datei in `.fertig/`, leer = noch in Arbeit
    pub file: String,
    pub seconds: f64,
    pub channels: usize,
    /// Kanäle des Originals (mehr als zwei werden zu Stereo gemischt)
    pub source: usize,
    pub lufs: Option<f64>,
    pub err: String,
    /// Tempo in Tausendsteln bei Fassungen mit gleicher Tonhöhe
    pub rate: Option<i64>,
}

type Items = BTreeMap<String, Item>;

pub struct Media {
    dir: PathBuf,
    items: Arc<Mutex<Items>>,
    rev: Arc<AtomicU64>,
    tx: Sender<Job>,
}

enum Job {
    Scan,
    Stretch(String, i64),
}

/// Dateiname, wie er im Ordner liegen darf
pub fn clean_name(n: &str) -> Option<String> {
    let n = n.rsplit(['/', '\\']).next().unwrap_or("");
    let n: String = n.chars().map(|c| if c.is_alphanumeric() || " ._-()+&,'!".contains(c) { c } else { '_' }).collect();
    let n = n.trim().trim_start_matches('.').to_string();
    let (stem, ext) = n.rsplit_once('.')?;
    let short: String = stem.trim().chars().take(100).collect();
    (!short.is_empty() && TYPES.contains(&ext.to_lowercase().as_str())).then(|| format!("{short}.{ext}"))
}

fn same_file(a: &Path, b: &Path) -> bool {
    let len = |p: &Path| fs::metadata(p).map(|m| m.len()).ok();
    if len(a) != len(b) {
        return false;
    }
    let (Ok(a), Ok(b)) = (fs::File::open(a), fs::File::open(b)) else { return false };
    let (mut a, mut b) = (std::io::BufReader::new(a).bytes(), std::io::BufReader::new(b).bytes());
    loop {
        match (a.next(), b.next()) {
            (None, None) => return true,
            (Some(Ok(x)), Some(Ok(y))) if x == y => {}
            _ => return false,
        }
    }
}

fn stamp(p: &Path) -> Option<String> {
    let m = fs::metadata(p).ok().filter(|m| m.is_file())?;
    let t = m.modified().ok()?.duration_since(UNIX_EPOCH).ok()?.as_secs();
    Some(format!("{:x}-{t:x}", m.len()))
}

impl Item {
    fn json(&self) -> Value {
        json!({"stamp": self.stamp, "file": self.file, "seconds": self.seconds, "channels": self.channels, "source": self.source,
               "lufs": self.lufs, "err": self.err, "rate": self.rate})
    }
    fn parse(v: &Value) -> Item {
        let text = |k: &str| v[k].as_str().unwrap_or("").to_string();
        Item { stamp: text("stamp"), file: text("file"), seconds: v["seconds"].as_f64().unwrap_or(0.0),
               channels: v["channels"].as_u64().unwrap_or(1) as usize, source: v["source"].as_u64().unwrap_or(1) as usize,
               lufs: v["lufs"].as_f64(), err: text("err"), rate: v["rate"].as_i64() }
    }
}

impl Media {
    /// Ordner öffnen; was schon umgewandelt ist, steht sofort bereit
    pub fn open(data: &Path) -> Media {
        let dir = data.join("media");
        fs::create_dir_all(dir.join(".fertig")).ok();
        let mut items: Items = fs::read_to_string(dir.join(".fertig/index.json")).ok()
            .and_then(|t| serde_json::from_str::<Value>(&t).ok())
            .and_then(|v| v.as_object().map(|m| m.iter().map(|(k, v)| (k.clone(), Item::parse(v))).collect()))
            .unwrap_or_default();
        items.retain(|_, i| !i.file.is_empty() && dir.join(".fertig").join(&i.file).is_file());
        let (tx, rx) = channel();
        let m = Media { dir: dir.clone(), items: Arc::new(Mutex::new(items)), rev: Arc::new(AtomicU64::new(1)), tx };
        let mut w = Worker { dir, items: m.items.clone(), rev: m.rev.clone(), rx, wish: Vec::new() };
        w.scan();
        thread::spawn(move || w.run());
        m
    }

    /// zählt bei jeder Änderung weiter
    pub fn rev(&self) -> u64 {
        self.rev.load(Ordering::Relaxed)
    }

    pub fn items(&self) -> Items {
        self.items.lock().unwrap().clone()
    }

    pub fn ready(&self, i: &Item) -> String {
        self.dir.join(".fertig").join(&i.file).to_string_lossy().into()
    }

    /// Fassung mit anderem Tempo und gleicher Tonhöhe bestellen
    pub fn stretch(&self, name: &str, rate: f64) {
        self.tx.send(Job::Stretch(name.to_string(), (rate * 1000.0).round() as i64)).ok();
    }

    pub fn files(&self) -> MediaFiles {
        MediaFiles { dir: self.dir.clone(), items: self.items.clone(), tx: Mutex::new(self.tx.clone()) }
    }
}

/// Zugriff für die HTTP-Threads
pub struct MediaFiles {
    dir: PathBuf,
    items: Arc<Mutex<Items>>,
    tx: Mutex<Sender<Job>>,
}

impl MediaFiles {
    /// Datei annehmen: erst daneben schreiben, dann umbenennen. Gibt den Namen zurück, unter dem sie liegt.
    /// `replace`: eine vorhandene Datei gleichen Namens ersetzen. Sonst bleibt sie, und die neue heißt „Name 2“ –
    /// der Ordner gilt für alle Shows.
    pub fn put(&self, name: &str, from: &mut dyn Read, size: Option<u64>, replace: bool) -> Result<String, String> {
        let name = clean_name(name).ok_or("Dateiart geht nicht (wav, aiff, flac, mp3, m4a, ogg, opus …)")?;
        let tmp = self.dir.join(format!(".fertig/{}.{:?}.neu", name, thread::current().id()));
        let r = fs::File::create(&tmp).and_then(|mut f| {
            let n = std::io::copy(from, &mut f)?;
            f.flush()?;
            Ok(n)
        });
        let r = match r {
            Ok(0) => Err("Datei ist leer".to_string()),
            Ok(n) if size.is_some_and(|s| s != n) => Err("Übertragung abgebrochen".to_string()),
            Ok(_) => Ok(()),
            Err(e) => Err(e.to_string()),
        };
        let r = r.and_then(|_| {
            let mut to = name.clone();
            let (stem, ext) = name.rsplit_once('.').unwrap();
            let mut n = 2;
            while self.dir.join(&to).exists() {
                if same_file(&tmp, &self.dir.join(&to)) {
                    fs::remove_file(&tmp).ok();
                    return Ok(to);
                }
                if replace {
                    self.bin(&to)?;
                    break;
                }
                to = format!("{stem} {n}.{ext}");
                n += 1;
            }
            fs::rename(&tmp, self.dir.join(&to)).map_err(|e| e.to_string())?;
            Ok(to)
        });
        if r.is_err() {
            fs::remove_file(&tmp).ok();
        }
        self.rescan();
        r
    }

    /// gelöscht oder ersetzt heißt nicht verloren
    fn bin(&self, name: &str) -> Result<(), String> {
        let bin = self.dir.join(".geloescht");
        fs::create_dir_all(&bin).ok();
        let mut to = bin.join(name);
        if to.exists() {
            let t = std::time::SystemTime::now().duration_since(UNIX_EPOCH).map(|d| d.as_millis()).unwrap_or(0);
            to = bin.join(format!("{t} {name}"));
        }
        fs::rename(self.dir.join(name), to).map_err(|e| e.to_string())
    }

    pub fn rescan(&self) {
        self.tx.lock().unwrap().send(Job::Scan).ok();
    }

    pub fn remove(&self, name: &str) -> Result<(), String> {
        if !self.items.lock().unwrap().contains_key(name) || name.contains(['/', '\\']) {
            return Err("Datei gibt es nicht".into());
        }
        self.bin(name)?;
        self.rescan();
        Ok(())
    }

    fn known(&self, name: &str) -> Option<Item> {
        self.items.lock().unwrap().get(name).cloned()
    }

    pub fn peaks(&self, name: &str) -> Option<Vec<u8>> {
        fs::read(self.dir.join(".fertig").join(format!("{}.peaks", self.known(name)?.file))).ok()
    }

    pub fn original(&self, name: &str) -> Option<PathBuf> {
        self.known(name).filter(|i| i.rate.is_none()).map(|_| self.dir.join(name))
    }

    pub fn has(&self, name: &str, size: u64) -> bool {
        fs::metadata(self.dir.join(name)).is_ok_and(|m| m.len() == size)
    }
}

struct Worker {
    dir: PathBuf,
    items: Arc<Mutex<Items>>,
    rev: Arc<AtomicU64>,
    rx: Receiver<Job>,
    wish: Vec<(String, i64)>,
}

impl Worker {
    fn run(&mut self) {
        loop {
            match self.rx.recv_timeout(Duration::from_secs(if self.pending().is_some() { 0 } else { 3 })) {
                Ok(Job::Stretch(n, r)) if !self.wish.contains(&(n.clone(), r)) => self.wish.push((n, r)),
                Ok(_) | Err(RecvTimeoutError::Timeout) => {}
                Err(RecvTimeoutError::Disconnected) => return,
            }
            self.scan();
            if let Some(n) = self.pending() {
                self.convert(&n);
            } else if let Some((n, r)) = self.wish.pop() {
                self.stretch(&n, r);
            }
        }
    }

    fn pending(&self) -> Option<String> {
        self.items.lock().unwrap().iter().find(|(_, i)| i.file.is_empty() && i.err.is_empty()).map(|(k, _)| k.clone())
    }

    fn changed(&self) {
        let v: Value = self.items.lock().unwrap().iter().map(|(k, i)| (k.clone(), i.json())).collect::<serde_json::Map<_, _>>().into();
        let (tmp, file) = (self.dir.join(".fertig/index.tmp"), self.dir.join(".fertig/index.json"));
        fs::write(&tmp, v.to_string()).and_then(|_| fs::rename(&tmp, &file)).ok();
        self.rev.fetch_add(1, Ordering::Relaxed);
    }

    /// Ordner mit dem Verzeichnis abgleichen: Neues und Geändertes zur Umwandlung vormerken, Fehlendes streichen
    fn scan(&mut self) {
        let mut found: BTreeMap<String, String> = BTreeMap::new();
        for f in fs::read_dir(&self.dir).into_iter().flatten().flatten() {
            let Some(name) = f.file_name().to_str().map(String::from) else { continue };
            // „@“ trennt im Verzeichnis den Namen vom Tempo
            if clean_name(&name).as_deref() == Some(&name) {
                if let Some(s) = stamp(&f.path()) {
                    found.insert(name, s);
                }
            }
        }
        let mut old = Vec::new();
        {
            let mut it = self.items.lock().unwrap();
            let gone: Vec<String> = it
                .iter()
                .filter(|(k, i)| {
                    let base = if i.rate.is_some() { k.rsplit_once('@').map(|x| x.0).unwrap_or(k) } else { k };
                    found.get(base) != Some(&i.stamp)
                })
                .map(|(k, _)| k.clone())
                .collect();
            for k in gone {
                old.extend(it.remove(&k).map(|i| i.file).filter(|f| !f.is_empty()));
            }
            let mut new = !old.is_empty();
            for (name, stamp) in found {
                if !it.contains_key(&name) {
                    // eine Datei, die gerade hineinkopiert wird, ändert sich noch: dann passt der Stempel beim nächsten Mal nicht
                    it.insert(name, Item { stamp, ..Item::default() });
                    new = true;
                }
            }
            if !new {
                return;
            }
        }
        for f in old {
            fs::remove_file(self.dir.join(".fertig").join(&f)).ok();
            fs::remove_file(self.dir.join(format!(".fertig/{f}.peaks"))).ok();
        }
        self.changed();
    }

    fn convert(&mut self, name: &str) {
        let src = self.dir.join(name);
        let Some(it) = self.items.lock().unwrap().get(name).cloned() else { return };
        let source = probe(&src);
        let r = source.and_then(|n| {
            let file = format!("{name}.{}.wav", it.stamp);
            let lufs = self.ffmpeg(&src, &file, n.min(2), "aresample=48000:resampler=soxr,ebur128=framelog=quiet")
                .or_else(|_| self.ffmpeg(&src, &file, n.min(2), "aresample=48000,ebur128=framelog=quiet"))?;
            let seconds = self.peaks(&file)?;
            Ok(Item { file, seconds, channels: n.min(2), source: n, lufs, ..it.clone() })
        });
        self.store(name, it, r);
    }

    fn stretch(&mut self, name: &str, rate: i64) {
        let key = format!("{name}@{rate}");
        let (base, have) = {
            let it = self.items.lock().unwrap();
            (it.get(name).cloned(), it.contains_key(&key))
        };
        let Some(base) = base.filter(|b| !b.file.is_empty() && !have) else { return };
        let r = rate as f64 / 1000.0;
        let file = format!("{key}.{}.wav", base.stamp);
        // genau auf die rechnerische Länge bringen, damit Marken und Schleifen stimmen
        let end = format!("apad,atrim=end={:.6}", base.seconds / r);
        let src = self.dir.join(".fertig").join(&base.file);
        let done = self
            .ffmpeg(&src, &file, base.channels, &format!("rubberband=tempo={r},{end}"))
            .or_else(|_| self.ffmpeg(&src, &file, base.channels, &format!("atempo={},atempo={},{end}", r.sqrt(), r.sqrt())))
            .and_then(|_| self.peaks(&file))
            .map(|seconds| Item { file, seconds, rate: Some(rate), err: String::new(), ..base.clone() });
        self.store(&key, Item { rate: Some(rate), file: String::new(), ..base }, done);
    }

    fn store(&mut self, name: &str, old: Item, r: Result<Item, String>) {
        let it = r.unwrap_or_else(|e| {
            eprintln!("[warn] Audio-Datei {name}: {e}");
            Item { err: e, ..old }
        });
        self.items.lock().unwrap().insert(name.to_string(), it);
        self.changed();
    }

    /// Umwandeln nach `.fertig/<file>`; zurück kommt die Lautheit in LUFS, falls gemessen
    fn ffmpeg(&self, src: &Path, file: &str, channels: usize, filter: &str) -> Result<Option<f64>, String> {
        let tmp = self.dir.join(".fertig/umwandeln.tmp");
        let mut c = low_prio("ffmpeg");
        c.args(["-hide_banner", "-nostdin", "-nostats", "-y", "-i"]).arg(src)
            .args(["-vn", "-map", "0:a:0", "-ac", &channels.to_string(), "-af", filter, "-ar", "48000", "-c:a", "pcm_f32le",
                   "-rf64", "auto", "-f", "wav"])
            .arg(&tmp);
        let out = c.stdin(Stdio::null()).output().map_err(|_| "ffmpeg ist nicht installiert".to_string())?;
        let text = String::from_utf8_lossy(&out.stderr);
        if !out.status.success() {
            let last = text.lines().rev().find(|l| !l.trim().is_empty()).unwrap_or("nicht lesbar").trim().to_string();
            return Err(format!("nicht lesbar: {last}"));
        }
        fs::rename(&tmp, self.dir.join(".fertig").join(file)).map_err(|e| e.to_string())?;
        let at = text.rfind("Integrated loudness:");
        Ok(at.and_then(|a| text[a..].lines().find_map(|l| l.trim().strip_prefix("I:")?.trim().strip_suffix("LUFS")?.trim().parse().ok()))
            .filter(|l: &f64| *l > -70.0))
    }

    /// Wellenform ablegen; zurück kommt die Länge in Sekunden
    fn peaks(&self, file: &str) -> Result<f64, String> {
        let p = self.dir.join(".fertig").join(file);
        let mut f = std::io::BufReader::with_capacity(1 << 20, fs::File::open(&p).map_err(|e| e.to_string())?);
        let ch = wav_data(&mut f).ok_or("umgewandelte Datei ist unbrauchbar")?;
        let step = SR / PEAKS;
        let (mut out, mut frames) = (Vec::new(), 0usize);
        let mut buf = vec![0u8; step * ch * 4];
        loop {
            let mut n = 0;
            while n < buf.len() {
                match f.read(&mut buf[n..]) {
                    Ok(0) => break,
                    Ok(k) => n += k,
                    Err(e) => return Err(e.to_string()),
                }
            }
            if n < ch * 4 {
                break;
            }
            let (mut lo, mut hi) = (0.0f32, 0.0f32);
            for b in buf[..n].chunks_exact(4) {
                let v = f32::from_le_bytes([b[0], b[1], b[2], b[3]]);
                (lo, hi) = (lo.min(v), hi.max(v));
            }
            out.push((lo.max(-1.0) * 127.0).round() as i8 as u8);
            out.push((hi.min(1.0) * 127.0).round() as i8 as u8);
            frames += n / (ch * 4);
        }
        if frames == 0 {
            return Err("kein Ton in der Datei".into());
        }
        fs::write(self.dir.join(format!(".fertig/{file}.peaks")), out).map_err(|e| e.to_string())?;
        Ok(frames as f64 / SR as f64)
    }
}

/// bis zu den Tondaten einer WAV/RF64 vorlesen; zurück kommt die Kanalzahl
fn wav_data(f: &mut impl Read) -> Option<usize> {
    let mut head = [0u8; 12];
    f.read_exact(&mut head).ok()?;
    if &head[8..12] != b"WAVE" {
        return None;
    }
    let mut ch = 0;
    loop {
        let mut h = [0u8; 8];
        f.read_exact(&mut h).ok()?;
        if &h[..4] == b"data" {
            return (ch > 0).then_some(ch);
        }
        let n = u32::from_le_bytes([h[4], h[5], h[6], h[7]]) as usize;
        let mut d = vec![0u8; n + n % 2];
        f.read_exact(&mut d).ok()?;
        if &h[..4] == b"fmt " {
            ch = u16::from_le_bytes([d[2], d[3]]) as usize;
        }
    }
}

/// Kanäle der ersten Tonspur
fn probe(p: &Path) -> Result<usize, String> {
    let out = Command::new("ffprobe")
        .args(["-v", "error", "-select_streams", "a:0", "-show_entries", "stream=channels", "-of", "csv=p=0"]).arg(p)
        .stdin(Stdio::null()).output().map_err(|_| "ffmpeg ist nicht installiert".to_string())?;
    let text = String::from_utf8_lossy(&out.stdout);
    text.trim().trim_end_matches(',').lines().next().and_then(|l| l.trim_end_matches(',').parse().ok()).filter(|n| *n > 0)
        .ok_or("keine Tonspur gefunden".to_string())
}

/// Hintergrundarbeit soll dem Ton keine Rechenzeit wegnehmen
fn low_prio(prog: &str) -> Command {
    if cfg!(unix) {
        let mut c = Command::new("nice");
        c.args(["-n", "15", prog]);
        c
    } else {
        Command::new(prog)
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn namen() {
        assert_eq!(clean_name("../../Böser Wolf (1).MP3").as_deref(), Some("Böser Wolf (1).MP3"));
        assert_eq!(clean_name("C:\\x\\a@b:c.wav").as_deref(), Some("a_b_c.wav"));
        for n in ["", "wav", ".wav", "a.exe", "../..", "notiz.txt"] {
            assert_eq!(clean_name(n), None, "{n}");
        }
    }

    #[test]
    fn umwandeln_messen_loeschen() {
        let run = |a: &[&str]| Command::new("ffmpeg").args(a).stdin(Stdio::null()).output().is_ok_and(|o| o.status.success());
        let data = std::env::temp_dir().join(format!("stagesync-media-{}", std::process::id()));
        fs::create_dir_all(data.join("media")).unwrap();
        let mp3 = data.join("ton.flac");
        if !run(&["-v", "error", "-y", "-f", "lavfi", "-i", "sine=frequency=1000:sample_rate=44100:duration=3", "-ac", "2", mp3.to_str().unwrap()]) {
            eprintln!("übersprungen: ffmpeg fehlt");
            return;
        }
        let m = Media::open(&data);
        let f = m.files();
        let name = f.put("Ton 1.flac", &mut fs::File::open(&mp3).unwrap(), None, false).unwrap();
        // gleiche Datei noch einmal: keine Kopie; andere gleichen Namens: neuer Name, oder ersetzt und aufgehoben
        assert_eq!(f.put("Ton 1.flac", &mut fs::File::open(&mp3).unwrap(), None, false).unwrap(), "Ton 1.flac");
        assert_eq!(f.put("Doppelt.wav", &mut &b"eins"[..], None, false).unwrap(), "Doppelt.wav");
        assert_eq!(f.put("Doppelt.wav", &mut &b"zwei"[..], None, false).unwrap(), "Doppelt 2.wav");
        assert_eq!(f.put("Doppelt.wav", &mut &b"drei"[..], None, true).unwrap(), "Doppelt.wav");
        assert_eq!(fs::read(data.join("media/Doppelt.wav")).unwrap(), b"drei");
        assert_eq!(fs::read(data.join("media/.geloescht/Doppelt.wav")).unwrap(), b"eins");
        for n in ["Doppelt.wav", "Doppelt 2.wav"] {
            fs::remove_file(data.join("media").join(n)).unwrap();
        }
        fs::write(data.join("media/kaputt.wav"), b"nix").unwrap();
        let wait = |ok: &dyn Fn(&Items) -> bool| {
            for _ in 0..200 {
                if ok(&m.items()) {
                    return;
                }
                thread::sleep(Duration::from_millis(50));
            }
            panic!("dauert zu lange: {:?}", m.items());
        };
        wait(&|i| i.get("Ton 1.flac").is_some_and(|x| !x.file.is_empty()) && i.get("kaputt.wav").is_some_and(|x| !x.err.is_empty()));
        let it = m.items()[&name].clone();
        assert!((it.seconds - 3.0).abs() < 0.001 && it.channels == 2, "{it:?}");
        assert!(it.lufs.is_some_and(|l| (-30.0..-10.0).contains(&l)), "{it:?}");
        let p = f.peaks(&name).unwrap();
        assert_eq!(p.len(), 3 * PEAKS * 2);
        assert!((p[201] as i8) > 10 && (p[200] as i8) < -10);
        m.stretch(&name, 1.25);
        wait(&|i| i.get("Ton 1.flac@1250").is_some_and(|x| !x.file.is_empty()));
        assert!((m.items()["Ton 1.flac@1250"].seconds - 2.4).abs() < 0.001);
        // Neustart: sofort wieder da, ohne neu zu rechnen
        assert_eq!(Media::open(&data).items().len(), 3);
        f.remove(&name).unwrap();
        wait(&|i| i.len() == 1);
        assert!(data.join("media/.geloescht/Ton 1.flac").is_file());
        assert!(f.remove("../x").is_err());
        fs::remove_dir_all(&data).ok();
    }
}
