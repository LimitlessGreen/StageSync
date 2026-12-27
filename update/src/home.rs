//! Ordner einer Installation: welche Version läuft, neue dazulegen, umschalten, zurück.
use crate::{Release, Result, Version};
use std::fs;
use std::path::{Path, PathBuf};
use std::process::{Command, Stdio};

pub struct Home {
    pub dir: PathBuf,
}

/// Hilfsprogramme sollen unter Windows kein Konsolenfenster aufblitzen lassen
pub fn quiet(c: &mut Command) {
    #[cfg(windows)]
    {
        use std::os::windows::process::CommandExt;
        c.creation_flags(0x0800_0000);
    }
    let _ = c;
}

fn exe(name: &str) -> String {
    if cfg!(windows) { format!("{name}.exe") } else { name.into() }
}

impl Home {
    /// Installation, zu der dieses Programm gehört; None, wenn es nicht aus einem Paket stammt
    pub fn find() -> Option<Home> {
        let me = fs::canonicalize(std::env::current_exe().ok()?).ok()?;
        // <Ordner>/stagectl oder <Ordner>/versionen/<Version>/bin/stageserver
        me.ancestors().skip(1).take(4).find(|d| d.join("aktuell").is_file() && d.join("versionen").is_dir()).map(|d| Home { dir: d.into() })
    }

    fn version(&self, file: &str) -> Option<Version> {
        Version::parse(fs::read_to_string(self.dir.join(file)).ok()?.trim()).filter(|v| self.path(*v).is_dir())
    }

    fn write(&self, file: &str, text: &str) -> Result<()> {
        let (p, tmp) = (self.dir.join(file), self.dir.join(format!("{file}.tmp")));
        fs::write(&tmp, text).and_then(|_| fs::rename(&tmp, &p)).map_err(|e| format!("{}: {e}", p.display()))
    }

    pub fn path(&self, v: Version) -> PathBuf {
        self.dir.join("versionen").join(v.to_string())
    }

    pub fn program(&self, v: Version, name: &str) -> PathBuf {
        self.path(v).join("bin").join(exe(name))
    }

    pub fn current(&self) -> Option<Version> {
        self.version("aktuell")
    }

    /// Version für den Rückweg: die davor, nach einer Installation von Hand die nächstältere
    pub fn previous(&self) -> Option<Version> {
        let cur = self.current();
        self.version("vorher").filter(|v| Some(*v) != cur).or_else(|| self.versions().into_iter().rfind(|v| Some(*v) < cur))
    }

    pub fn versions(&self) -> Vec<Version> {
        let mut v: Vec<Version> = fs::read_dir(self.dir.join("versionen")).into_iter().flatten().flatten()
            .filter_map(|f| Version::parse(f.file_name().to_str()?)).collect();
        v.sort();
        v
    }

    /// Darf dieser Benutzer hier installieren?
    pub fn writable(&self) -> bool {
        self.write("test", "").is_ok() && fs::remove_file(self.dir.join("test")).is_ok()
    }

    /// Paket laden, prüfen und neben die anderen Versionen legen. Die laufende Version bleibt unberührt.
    pub fn install(&self, r: &Release, progress: &dyn Fn(u64)) -> Result<()> {
        if self.current() == Some(r.version) {
            return Ok(());
        }
        let tmp = self.dir.join("versionen").join(format!(".neu-{}", std::process::id()));
        fs::remove_dir_all(&tmp).ok();
        let done = self.unpack(r, &tmp, progress);
        fs::remove_dir_all(&tmp).ok();
        done
    }

    fn unpack(&self, r: &Release, tmp: &Path, progress: &dyn Fn(u64)) -> Result<()> {
        let io = |e: std::io::Error| format!("Installieren geht hier nicht: {e}");
        let (pack, out) = (tmp.join("paket"), tmp.join("aus"));
        fs::create_dir_all(&pack).and_then(|_| fs::create_dir_all(&out)).map_err(io)?;
        let file = r.download(&pack, progress)?;
        let mut c = Command::new(if cfg!(windows) {
            format!("{}\\System32\\tar.exe", std::env::var("SystemRoot").unwrap_or_else(|_| "C:\\Windows".into()))
        } else {
            "tar".into()
        });
        quiet(&mut c);
        let o = c.arg("-xzf").arg(&file).arg("-C").arg(&out).stdin(Stdio::null()).output().map_err(|e| format!("„tar“ startet nicht: {e}"))?;
        if !o.status.success() {
            return Err(format!("Auspacken misslungen: {}", String::from_utf8_lossy(&o.stderr).lines().last().unwrap_or("")));
        }
        let new = out.join("stagesync");
        let prog = new.join("versionen").join(r.version.to_string());
        // Läuft das Programm auf diesem Rechner überhaupt (Systembibliotheken)?
        for name in ["stageserver", "stagevideo"] {
            let mut c = Command::new(prog.join("bin").join(exe(name)));
            quiet(&mut c);
            let o = c.arg("--version").stdin(Stdio::null()).output().map_err(|e| format!("Version {} läuft auf diesem Rechner nicht: {e}", r.version))?;
            if !String::from_utf8_lossy(&o.stdout).trim().ends_with(&format!(" {}", r.version)) {
                let why = String::from_utf8_lossy(if o.stderr.is_empty() { &o.stdout } else { &o.stderr }).trim().to_string();
                let why = if why.is_empty() { o.status.to_string() } else { why };
                return Err(format!("Version {} läuft auf diesem Rechner nicht: {why}", r.version));
            }
        }
        let dst = self.path(r.version);
        if dst.exists() {
            fs::remove_dir_all(&dst).map_err(io)?; // Rest eines früheren Versuchs
        }
        fs::rename(&prog, &dst).map_err(io)?;
        self.starters(&new);
        let keep = self.dir.join("paket");
        fs::remove_dir_all(&keep).ok();
        fs::rename(&pack, &keep).ok();
        Ok(())
    }

    /// Starter erneuern. Ein laufendes Programm lässt sich unter Windows nicht überschreiben, aber umbenennen.
    fn starters(&self, new: &Path) {
        for f in fs::read_dir(new).into_iter().flatten().flatten().filter(|f| f.path().is_file() && f.file_name() != "aktuell") {
            let dst = self.dir.join(f.file_name());
            let old = self.dir.join(format!("{}.alt", f.file_name().to_string_lossy()));
            fs::remove_file(&old).ok();
            if dst.exists() && fs::rename(&dst, &old).is_err() {
                continue;
            }
            if fs::rename(f.path(), &dst).is_err() {
                fs::rename(&old, &dst).ok();
            }
            fs::remove_file(&old).ok();
        }
    }

    /// Ab dem nächsten Start gilt `v`. `role` ist das Programm, das dann beweisen muss, dass es läuft (show, bild, app).
    pub fn activate(&self, v: Version, role: &str) -> Result<()> {
        if !self.path(v).is_dir() {
            return Err(format!("Version {v} ist nicht installiert"));
        }
        if let Some(c) = self.current().filter(|c| *c != v) {
            self.write("vorher", &format!("{c}\n"))?;
        }
        self.write("probe", &format!("{v} {role}\n"))?;
        fs::remove_file(self.dir.join("zurueck")).ok();
        self.write("aktuell", &format!("{v}\n"))
    }

    /// Von Hand zurück; noch einmal führt wieder zur neueren
    pub fn back(&self) -> Result<Version> {
        let v = self.previous().ok_or("Es ist keine andere Version installiert")?;
        let cur = self.current();
        self.write("aktuell", &format!("{v}\n"))?;
        if let Some(c) = cur {
            self.write("vorher", &format!("{c}\n"))?;
        }
        fs::remove_file(self.dir.join("probe")).ok();
        Ok(v)
    }

    /// Muss `role` in Version `v` noch zeigen, dass sie läuft?
    pub fn probing(&self, v: Version, role: &str) -> bool {
        fs::read_to_string(self.dir.join("probe")).is_ok_and(|t| t.trim() == format!("{v} {role}"))
    }

    /// Die neue Version startet nicht: zurück zur alten. Gibt es keine, bleibt alles, wie es ist.
    pub fn failed(&self, v: Version, why: &str) -> Option<Version> {
        let old = self.previous()?;
        fs::remove_file(self.dir.join("probe")).ok();
        self.write("aktuell", &format!("{old}\n")).ok()?;
        fs::remove_file(self.dir.join("vorher")).ok();
        self.write("zurueck", &format!("Version {v} startete nicht ({why}), deshalb läuft wieder {old}.")).ok();
        Some(old)
    }

    /// Hinweis nach einem Rückfall auf die alte Version, bis zum nächsten Update
    pub fn fallback(&self) -> String {
        fs::read_to_string(self.dir.join("zurueck")).unwrap_or_default()
    }

    /// Diese Version läuft. Danach bleiben nur sie und die davor auf der Platte.
    pub fn confirm(&self, role: &str) {
        let Some(cur) = self.current().filter(|c| self.probing(*c, role)) else { return };
        fs::remove_file(self.dir.join("probe")).ok();
        let keep = [Some(cur), self.previous()];
        for v in self.versions().into_iter().filter(|v| !keep.contains(&Some(*v))) {
            fs::remove_dir_all(self.path(v)).ok(); // läuft daraus noch etwas (Windows), räumt es das nächste Update weg
        }
    }

    /// Datei des zuletzt geladenen Pakets für andere Rechner im Netz
    pub fn package_file(&self, name: &str) -> Option<PathBuf> {
        let ok = !name.starts_with('.') && name.bytes().all(|b| b.is_ascii_alphanumeric() || b"._-".contains(&b));
        Some(self.dir.join("paket").join(name)).filter(|p| ok && p.is_file())
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn home(name: &str, versions: &[&str]) -> Home {
        let dir = std::env::temp_dir().join(format!("stageupdate-{}-{name}", std::process::id()));
        fs::remove_dir_all(&dir).ok();
        for v in versions {
            fs::create_dir_all(dir.join("versionen").join(v)).unwrap();
        }
        fs::write(dir.join("aktuell"), format!("{}\n", versions[0])).unwrap();
        Home { dir }
    }
    fn v(t: &str) -> Version {
        Version::parse(t).unwrap()
    }

    #[test]
    fn hin_und_zurueck() {
        let h = home("hin", &["0.2.0", "0.1.0", "0.3.0"]);
        assert_eq!(h.previous(), Some(v("0.1.0")), "ohne Vermerk die nächstältere");
        h.activate(v("0.3.0"), "show").unwrap();
        assert_eq!((h.current(), h.previous()), (Some(v("0.3.0")), Some(v("0.2.0"))));
        h.confirm("bild"); // ein anderes Programm sagt nichts über den Server
        assert!(h.probing(v("0.3.0"), "show"));
        h.confirm("show");
        assert!(!h.probing(v("0.3.0"), "show"));
        assert_eq!(h.versions(), [v("0.2.0"), v("0.3.0")], "ältere sind weg");
        assert_eq!(h.back(), Ok(v("0.2.0")));
        assert_eq!(h.back(), Ok(v("0.3.0")), "der Rückweg geht in beide Richtungen");
        assert!(h.activate(v("9.9.9"), "show").is_err());
        fs::remove_dir_all(h.dir).ok();
    }

    #[test]
    fn startet_nicht() {
        let h = home("kaputt", &["0.2.0", "0.3.0"]);
        h.activate(v("0.3.0"), "show").unwrap();
        assert_eq!(h.failed(v("0.3.0"), "Rückgabewert 1"), Some(v("0.2.0")));
        assert_eq!(h.current(), Some(v("0.2.0")));
        assert_eq!(h.previous(), None, "die kaputte ist kein Rückweg");
        assert!(h.fallback().contains("0.3.0 startete nicht"));
        fs::remove_dir_all(h.dir).ok();
    }

    #[test]
    fn nur_paketdateien() {
        let h = home("paket", &["0.2.0"]);
        fs::create_dir_all(h.dir.join("paket")).unwrap();
        fs::write(h.dir.join("paket/SHA256SUMS"), "x").unwrap();
        assert!(h.package_file("SHA256SUMS").is_some());
        for bad in ["../aktuell", "", "..", ".neu", "a/b", "fehlt"] {
            assert!(h.package_file(bad).is_none(), "{bad}");
        }
        fs::remove_dir_all(h.dir).ok();
    }
}
