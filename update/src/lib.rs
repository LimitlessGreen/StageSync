//! Versionen und Updates, gemeinsam für Server, Bildausgabe und `stagectl`.
//!
//! Ein installiertes StageSync liegt in einem Ordner mit allen Versionen nebeneinander:
//!   stagectl, start-show.sh …   Starter
//!   aktuell                     Version, die gestartet wird
//!   vorher                      Version davor, für den Rückweg
//!   probe                       „<Version> <Rolle>“: frisch installiert, noch nicht erfolgreich gelaufen
//!   zurueck                     warum zuletzt auf die alte Version zurückgegangen wurde
//!   versionen/<Version>/        Programm, wird nach dem Auspacken nicht mehr verändert
//!   paket/                      zuletzt geladenes Paket; der Server gibt es an Backup- und Bildrechner weiter
//! Installiert wird nur auf Wunsch. Startet die neue Version nicht, nimmt `stagectl` von selbst wieder die alte.

mod home;
mod source;

pub use home::Home;
pub use source::{Release, Source};
use sha2::{Digest, Sha256};
use std::fmt;

pub type Result<T> = std::result::Result<T, String>;

/// Version dieses Programms; ohne Tag gebaut etwa „0.2.0-5-gabc1234“
pub const VERSION: &str = env!("STAGESYNC_VERSION");
/// Rückgabewert von Server und Bildausgabe: bitte die Version aus `aktuell` starten
pub const RESTART: i32 = 42;
/// Setzt `stagectl` für die Programme, die es startet: nur dann wirkt RESTART
pub const STARTER: &str = "STAGESYNC_STARTER";

pub fn started_by_ctl() -> bool {
    std::env::var_os(STARTER).is_some()
}

#[derive(Clone, Copy, PartialEq, Eq, PartialOrd, Ord, Debug)]
pub struct Version([u32; 3]);

impl Version {
    /// genau „1.2.3“ – wird zu Datei- und Ordnernamen
    pub fn parse(text: &str) -> Option<Version> {
        let mut p = text.split('.').map(|p| p.bytes().all(|b| b.is_ascii_digit()).then(|| p.parse().ok()).flatten());
        let v = [p.next()??, p.next()??, p.next()??];
        p.next().is_none().then_some(Version(v))
    }

    /// Version dieses Programms, bei Zwischenständen die des Tags davor
    pub fn own() -> Version {
        Version::parse(VERSION.split('-').next().unwrap_or("")).unwrap_or(Version([0; 3]))
    }
}

impl fmt::Display for Version {
    fn fmt(&self, f: &mut fmt::Formatter) -> fmt::Result {
        write!(f, "{}.{}.{}", self.0[0], self.0[1], self.0[2])
    }
}

pub fn sha256(data: &[u8]) -> String {
    format!("{:x}", Sha256::digest(data))
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn versionen_zaehlen_als_zahlen() {
        let v = |t| Version::parse(t).unwrap();
        assert!(v("0.10.0") > v("0.9.9") && v("1.0.0") > v("0.10.0"));
        assert_eq!(v("0.2.0").to_string(), "0.2.0");
        for bad in ["", "1.2", "1.2.3.4", "1.2.x", "1.2.3-rc1", "../1.2.3", "+1.2.3"] {
            assert_eq!(Version::parse(bad), None, "{bad}");
        }
    }
}
