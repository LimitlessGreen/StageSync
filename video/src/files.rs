//! Filme und Bilder auf diesem Rechner: aus dem Ordner des Servers, wenn er hier liegt, sonst vorab geladen in den
//! Zwischenspeicher.

use crate::link::{http, pct, Link};
use serde_json::Value;
use std::collections::HashMap;
use std::fs;
use std::io::Read;
use std::path::{Path, PathBuf};
use std::sync::{Arc, Mutex};
use std::thread;
use std::time::{Duration, UNIX_EPOCH};

#[derive(Default)]
struct State {
    ready: HashMap<String, (String, PathBuf)>,
    err: HashMap<String, String>,
    /// noch zu holen
    left: usize,
}

#[derive(Clone)]
pub struct Files(Arc<Mutex<State>>);

fn cache_dir() -> PathBuf {
    let env = |k: &str| std::env::var_os(k).filter(|v| !v.is_empty()).map(PathBuf::from);
    let base = if cfg!(windows) {
        env("LOCALAPPDATA")
    } else if cfg!(target_os = "macos") {
        env("HOME").map(|h| h.join("Library/Caches"))
    } else {
        env("XDG_CACHE_HOME").or(env("HOME").map(|h| h.join(".cache")))
    };
    base.unwrap_or_else(std::env::temp_dir).join("stagesync-bild")
}

/// wie im Server: Größe und Änderungszeit
fn stamp(p: &Path) -> Option<String> {
    let m = fs::metadata(p).ok().filter(|m| m.is_file())?;
    Some(format!("{:x}-{:x}", m.len(), m.modified().ok()?.duration_since(UNIX_EPOCH).ok()?.as_secs()))
}

/// Zwischenspeicher: was 90 Tage keine Show gebraucht hat, kommt weg
fn clean(dir: &Path) {
    for d in fs::read_dir(dir).into_iter().flatten().flatten() {
        let used = fs::metadata(d.path().join(".benutzt")).and_then(|m| m.modified()).ok();
        if used.and_then(|u| u.elapsed().ok()).is_some_and(|e| e > Duration::from_secs(90 * 86400)) {
            fs::remove_dir_all(d.path()).ok();
        }
    }
}

impl Files {
    pub fn start(link: Link, local: Option<PathBuf>, pin: String) -> Files {
        let me = Files(Arc::new(Mutex::new(State::default())));
        let f = me.clone();
        thread::spawn(move || {
            let dir = cache_dir();
            clean(&dir);
            let mut seen = u64::MAX;
            loop {
                let (rev, media, host) = {
                    let l = link.lock().unwrap();
                    (l.media_rev, l.media.clone(), l.http.clone())
                };
                if rev != seen || f.0.lock().unwrap().left > 0 {
                    seen = rev;
                    f.sync(&media, &host, local.as_deref(), &dir, &pin, &|| link.lock().unwrap().media_rev != rev);
                }
                thread::sleep(Duration::from_millis(250));
            }
        });
        me
    }

    fn sync(&self, media: &Value, host: &str, local: Option<&Path>, dir: &Path, pin: &str, stop: &dyn Fn() -> bool) {
        let mut miss = Vec::new();
        for (name, m) in media.as_object().into_iter().flatten() {
            let want = m["stamp"].as_str().unwrap_or("").to_string();
            let here = local.map(|d| d.join(name)).filter(|p| stamp(p).as_deref() == Some(&want));
            let cached = dir.join(&want).join(name);
            if let Some(p) = here.or_else(|| cached.is_file().then(|| {
                fs::write(cached.with_file_name(".benutzt"), b"").ok();
                cached.clone()
            })) {
                self.0.lock().unwrap().ready.insert(name.clone(), (want, p));
            } else {
                miss.push((name.clone(), want));
            }
        }
        self.0.lock().unwrap().left = miss.len();
        for (name, want) in miss {
            if stop() || host.is_empty() {
                return;
            }
            let r = fetch(host, pin, &name, &dir.join(&want));
            let mut s = self.0.lock().unwrap();
            match r {
                Ok(p) => {
                    s.ready.insert(name.clone(), (want, p));
                    s.err.remove(&name);
                    s.left -= 1;
                }
                Err(e) => {
                    s.err.insert(name, e);
                    drop(s);
                    thread::sleep(Duration::from_secs(1));
                }
            }
        }
    }

    pub fn get(&self, name: &str) -> Option<PathBuf> {
        self.0.lock().unwrap().ready.get(name).map(|r| r.1.clone())
    }

    /// (noch zu holen, Fehler)
    pub fn state(&self) -> (usize, Option<String>) {
        let s = self.0.lock().unwrap();
        (s.left, s.err.iter().next().map(|(n, e)| format!("{n}: {e}")))
    }
}

fn fetch(host: &str, pin: &str, name: &str, dir: &Path) -> Result<PathBuf, String> {
    // Namen kommen vom Server: nichts, was aus dem Ordner führt
    if name.contains(['/', '\\']) || name.starts_with('.') || dir.file_name().is_none() {
        return Err("Name geht nicht".into());
    }
    fs::create_dir_all(dir).map_err(|e| e.to_string())?;
    let (r, size) = http(host, &format!("GET /media/file?name={}&pin={}", pct(name), pct(pin)), &[])?;
    let tmp = dir.join(".laedt");
    let mut f = fs::File::create(&tmp).map_err(|e| e.to_string())?;
    let n = std::io::copy(&mut r.take(size.unwrap_or(u64::MAX)), &mut f).map_err(|e| e.to_string())?;
    if size.is_some_and(|s| s != n) {
        return Err("Übertragung abgebrochen".into());
    }
    let to = dir.join(name);
    fs::rename(&tmp, &to).map_err(|e| e.to_string())?;
    fs::write(dir.join(".benutzt"), b"").ok();
    Ok(to)
}
