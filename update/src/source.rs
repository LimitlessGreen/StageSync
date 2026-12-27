//! Sucht und lädt Pakete. SHA256SUMS einer Veröffentlichung ist unterschrieben und nennt jede Datei mit Version und
//! Prüfsumme. Deshalb muss man weder GitHub noch dem Netz noch dem Rechner trauen, von dem das Paket kommt.
use crate::{Result, Version};
use minisign_verify::{PublicKey, Signature};
use sha2::{Digest, Sha256};
use std::fs::{self, File};
use std::path::{Path, PathBuf};
use std::process::{Command, Stdio};

pub const URL: &str = env!("STAGESYNC_UPDATE_URL");
const KEY: &str = env!("STAGESYNC_UPDATE_KEY");
pub const SUMS: &str = "SHA256SUMS";
pub const SIG: &str = "SHA256SUMS.minisig";
const MAX: &str = "1073741824";

/// Woher das Paket kommt
#[derive(Clone, Debug, PartialEq)]
pub enum Source {
    /// Veröffentlichungen auf GitHub
    Web,
    /// anderer StageSync-Server im Netz, „host:port“: am Spielort hat oft nur ein Rechner Internet
    Peer(String),
    /// Ordner, zum Beispiel ein Stick
    Dir(PathBuf),
}

impl Source {
    pub fn parse(t: &str) -> Source {
        match t.strip_prefix("http://") {
            Some(h) => Source::Peer(h.trim_end_matches('/').to_string()),
            None if t == "web" => Source::Web,
            None => Source::Dir(t.into()),
        }
    }

    /// `version`: None = die neueste
    fn url(&self, version: Option<Version>, name: &str) -> String {
        match (self, version) {
            (Source::Peer(h), _) => format!("http://{h}/update/file?name={name}"),
            (_, Some(v)) => format!("{URL}/download/v{v}/{name}"),
            (_, None) => format!("{URL}/latest/download/{name}"),
        }
    }

    fn text(&self, version: Option<Version>, name: &str) -> Result<String> {
        if let Source::Dir(d) = self {
            return fs::read_to_string(d.join(name)).map_err(|e| format!("{}: {e}", d.join(name).display()));
        }
        let out = curl(&self.url(version, name), "1000000").output().map_err(no_curl)?;
        if !out.status.success() {
            return Err(self.failed(&out.stderr));
        }
        String::from_utf8(out.stdout).map_err(|e| e.to_string())
    }

    fn failed(&self, err: &[u8]) -> String {
        let e = String::from_utf8_lossy(err);
        let who = match self {
            Source::Peer(h) => format!("{h} gibt kein Paket aus"),
            _ if e.contains("error: 404") => "Auf GitHub gibt es dafür keine Dateien".into(),
            _ => "GitHub ist nicht erreichbar".into(),
        };
        format!("{who} ({})", e.lines().last().unwrap_or("").trim())
    }

    /// Die neueste Veröffentlichung dieser Quelle, wenn sie neuer ist als `than`
    pub fn newer(&self, than: Version) -> Result<Option<Release>> {
        let sums = self.text(None, SUMS)?;
        let version = version(&sums).ok_or("Die Veröffentlichung nennt keine Version")?;
        if version <= than {
            return Ok(None);
        }
        // aus derselben Veröffentlichung, auch wenn gerade eine neuere erscheint
        let sig = self.text(Some(version), SIG)?;
        verify(KEY, &sums, &sig)?;
        Ok(Some(Release { version, sums, sig, from: self.clone() }))
    }
}

/// Veröffentlichung mit gültiger Unterschrift
#[derive(Clone, Debug)]
pub struct Release {
    pub version: Version,
    sums: String,
    sig: String,
    from: Source,
}

fn no_curl(e: std::io::Error) -> String {
    format!("„curl“ startet nicht: {e}")
}

/// curl gehört zu Windows und zu fast jedem Linux und nimmt die Zertifikate des Systems
fn curl(url: &str, limit: &str) -> Command {
    let program = if cfg!(windows) {
        format!("{}\\System32\\curl.exe", std::env::var("SystemRoot").unwrap_or_else(|_| "C:\\Windows".into()))
    } else {
        "curl".into()
    };
    let mut c = Command::new(program);
    // http nur für Rechner im eigenen Netz (und in Testfassungen)
    let proto = if url.starts_with("https:") { "=https" } else { "=http" };
    c.args(["-q", "--fail", "--silent", "--show-error", "--location", "--proto", proto, "--proto-redir", proto]);
    c.args(["--connect-timeout", "15", "--speed-limit", "1000", "--speed-time", "30", "--retry", "2"]);
    c.args(["--max-filesize", limit, url]).stdin(Stdio::null());
    crate::home::quiet(&mut c);
    c
}

/// Prüfsummen und Namen aus der Ausgabe von sha256sum
fn files(sums: &str) -> impl Iterator<Item = (&str, &str)> {
    sums.lines().filter_map(|l| l.split_once(' ')).map(|(s, n)| (s, n.trim_start_matches([' ', '*'])))
}

fn version(sums: &str) -> Option<Version> {
    files(sums).find_map(|(_, n)| Version::parse(n.strip_prefix("StageSync-")?.split('-').next()?))
}

fn verify(key: &str, sums: &str, sig: &str) -> Result<()> {
    let key = PublicKey::from_base64(key).map_err(|e| format!("Schlüssel für Updates unlesbar: {e}"))?;
    Signature::decode(sig).and_then(|s| key.verify(sums.as_bytes(), &s, false))
        .map_err(|e| format!("Die Unterschrift des Updates stimmt nicht, es wird nicht installiert ({e})"))
}

/// Paket für dieses System
pub fn package(v: Version) -> String {
    let os = if cfg!(windows) { "windows-x64" } else if cfg!(target_os = "macos") { "macos" } else { "linux-x86_64" };
    format!("StageSync-{v}-{os}.tar.gz")
}

impl Release {
    /// Paket nach `dir` holen und prüfen; `progress` bekommt die geladenen Bytes
    pub fn download(&self, dir: &Path, progress: &dyn Fn(u64)) -> Result<PathBuf> {
        let name = package(self.version);
        let sum = files(&self.sums).find(|f| f.1 == name).map(|f| f.0).ok_or("Für dieses System gibt es kein Paket")?;
        let path = dir.join(&name);
        if let Source::Dir(d) = &self.from {
            fs::copy(d.join(&name), &path).map_err(|e| format!("{}: {e}", d.join(&name).display()))?;
        } else {
            let mut c = curl(&self.from.url(Some(self.version), &name), MAX);
            let mut child = c.arg("--output").arg(&path).stdout(Stdio::null()).stderr(Stdio::piped()).spawn().map_err(no_curl)?;
            while child.try_wait().map_err(|e| e.to_string())?.is_none() {
                std::thread::sleep(std::time::Duration::from_millis(250));
                progress(fs::metadata(&path).map(|m| m.len()).unwrap_or(0));
            }
            let out = child.wait_with_output().map_err(|e| e.to_string())?;
            if !out.status.success() {
                return Err(self.from.failed(&out.stderr));
            }
        }
        let mut h = Sha256::new();
        File::open(&path).and_then(|mut f| std::io::copy(&mut f, &mut h)).map_err(|e| format!("{}: {e}", path.display()))?;
        if format!("{:x}", h.finalize()) != sum {
            return Err("Das Paket ist beschädigt, es wird nicht installiert".into());
        }
        fs::write(dir.join(SUMS), &self.sums).and_then(|_| fs::write(dir.join(SIG), &self.sig)).map_err(|e| e.to_string())?;
        Ok(path)
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    // Mit minisign und einem weggeworfenen Schlüssel erzeugt
    const TEST_KEY: &str = include_str!("../testdata/key.pub");
    const LIST: &str = include_str!("../testdata/SHA256SUMS");
    const LIST_SIG: &str = include_str!("../testdata/SHA256SUMS.minisig");

    #[test]
    fn nur_die_unterschriebene_liste_gilt() {
        let key = TEST_KEY.lines().nth(1).unwrap();
        assert_eq!(version(LIST), Version::parse("0.3.0"));
        verify(key, LIST, LIST_SIG).unwrap();
        assert!(verify(key, &LIST.replace("0.3.0", "0.3.1"), LIST_SIG).is_err());
        assert!(verify(key, LIST, "").is_err());
        assert!(verify(env!("STAGESYNC_UPDATE_KEY"), LIST, LIST_SIG).is_err(), "fremder Schlüssel");
    }

    #[test]
    fn quellen() {
        let v = Version::parse("1.2.3");
        assert_eq!(Source::parse("http://10.0.0.1:8080/").url(v, SUMS), "http://10.0.0.1:8080/update/file?name=SHA256SUMS");
        assert_eq!(Source::parse("web").url(v, SUMS), format!("{URL}/download/v1.2.3/SHA256SUMS"));
        assert_eq!(Source::parse("/media/stick"), Source::Dir("/media/stick".into()));
    }
}
