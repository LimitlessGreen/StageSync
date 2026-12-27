//! Spielort: Layout, Verkabelung, Szenen und Klangbibliothek. Im Quellordner liegt das alles im Programmordner; beim Paket
//! liegt es in `<data>/ort`, damit ein Update nichts davon anfasst und mehrere Versionen es gemeinsam nutzen.
//!
//! `fill` legt beim Start an, was fehlt; `keep_copy` sichert alles Bearbeitbare, bevor eine andere Version damit arbeitet.

use crate::net::read_layout;
use serde_json::{json, Map, Value};
use std::fs;
use std::path::{Path, PathBuf};
use std::process::{Command, Stdio};

/// So viele Sicherungen vor einem Versionswechsel bleiben
const COPIES: usize = 8;
/// was das Paket zuletzt mitgebracht hat: Datei → Prüfsumme
const GIVEN: &str = ".geliefert.json";

fn walk(dir: &Path, rel: &str, out: &mut Vec<String>) {
    for f in fs::read_dir(dir.join(rel)).into_iter().flatten().flatten() {
        let r = format!("{rel}/{}", f.file_name().to_string_lossy());
        if f.path().is_dir() { walk(dir, &r, out) } else { out.push(r) }
    }
}

/// Aus dem Programmordner übernehmen, was am Spielort fehlt. Mitgelieferte Szenen und Klanglisten werden erneuert, solange
/// sie niemand geändert hat; `config/` nie, denn das beschreibt die Anlage vor Ort.
pub fn fill(root: &Path, venue: &Path) -> Result<(), String> {
    let given_file = venue.join(GIVEN);
    let mut given: Map<String, Value> = fs::read_to_string(&given_file).ok().and_then(|t| serde_json::from_str(&t).ok()).unwrap_or_default();
    let before = given.clone();
    let mut files = Vec::new();
    for d in ["config", "scenes/kern", "samples"] {
        fs::create_dir_all(venue.join(d)).map_err(|e| format!("{}: {e}", venue.join(d).display()))?;
        walk(root, d, &mut files);
    }
    for f in files {
        let (src, dst) = (root.join(&f), venue.join(&f));
        let err = |e: std::io::Error| format!("{}: {e}", dst.display());
        fs::create_dir_all(dst.parent().unwrap()).map_err(err)?;
        if !f.ends_with(".json") {
            // Klänge: derselbe Speicherplatz für alle Versionen, wenn das Laufwerk es kann
            if !dst.exists() && fs::hard_link(&src, &dst).is_err() {
                fs::copy(&src, &dst).map_err(err)?;
            }
            continue;
        }
        let new = fs::read(&src).map_err(|e| format!("{}: {e}", src.display()))?;
        let sum = stageupdate::sha256(&new);
        let take = match fs::read(&dst) {
            Ok(old) => !f.starts_with("config/") && given.get(&f).is_some_and(|g| *g != sum && *g == stageupdate::sha256(&old)),
            // eine gelöschte Szene bleibt gelöscht
            Err(_) => !f.starts_with("scenes/") || !given.contains_key(&f),
        };
        if take {
            fs::write(&dst, &new).map_err(err)?;
        }
        given.insert(f, json!(sum));
    }
    if given != before {
        fs::write(&given_file, Value::Object(given).to_string()).map_err(|e| format!("{}: {e}", given_file.display()))?;
    }
    Ok(())
}

fn copy_json(from: &Path, to: &Path) -> std::io::Result<()> {
    for f in fs::read_dir(from).into_iter().flatten().flatten().map(|f| f.path()).filter(|p| p.extension().is_some_and(|e| e == "json")) {
        fs::create_dir_all(to)?;
        fs::copy(&f, to.join(f.file_name().unwrap()))?;
    }
    Ok(())
}

/// Läuft hier zum ersten Mal eine andere Version als zuletzt? Dann Shows, Abläufe, Szenen und Einstellungen beiseitelegen.
/// Rückgabe: Name der Sicherung.
pub fn keep_copy(data: &Path, venue: &Path, version: &str, stamp: &str) -> Result<Option<String>, String> {
    let mark = data.join("state/version");
    let old = fs::read_to_string(&mark).unwrap_or_default();
    let old = old.trim();
    if old == version {
        return Ok(None);
    }
    let mut made = None;
    if !old.is_empty() {
        let name = format!("{stamp}_vor-{version}");
        let dir = data.join("sicherungen").join(&name);
        for (from, to) in [(data.into(), ""), (data.join("shows"), "shows"), (data.join("seq"), "seq"), (data.join("state"), "state"),
                           (venue.join("config"), "ort/config"), (venue.join("scenes/kern"), "ort/scenes/kern"),
                           (venue.join("samples/lib"), "ort/samples/lib")] {
            copy_json(&from, &dir.join(to)).map_err(|e| format!("Sicherung vor dem Versionswechsel: {e}"))?;
        }
        let mut all: Vec<PathBuf> = fs::read_dir(data.join("sicherungen")).into_iter().flatten().flatten().map(|f| f.path()).filter(|p| p.is_dir()).collect();
        all.sort();
        for p in all.iter().take(all.len().saturating_sub(COPIES)) {
            fs::remove_dir_all(p).ok();
        }
        made = Some(name);
    }
    fs::write(&mark, version).map_err(|e| format!("{}: {e}", mark.display()))?;
    Ok(made)
}

/// Namen und Rollen der Lautsprecher: davon hängen die Klangdefinitionen ab
fn sig(root: &Path) -> Value {
    read_layout(root)["speakers"].as_array().map(|a| a.iter().map(|s| json!([s["name"], s["role"]])).collect()).unwrap_or_default()
}

/// Womit die Definitionen gebaut wurden: Lautsprecher und Bauvorschrift dieser Version
fn stand(root: &Path, venue: &Path) -> Value {
    let src: Vec<u8> = ["engine/defs/build.scd", "engine/bigben_model.scd"].iter().flat_map(|f| fs::read(root.join(f)).unwrap_or_default()).collect();
    json!({"speakers": sig(venue), "source": stageupdate::sha256(&src)})
}

/// Klangdefinitionen für das Layout am Spielort bauen (braucht sclang)
pub fn build_defs(root: &Path, venue: &Path) -> Result<PathBuf, String> {
    let own = venue != root;
    let out = if own { venue.join("defs.neu") } else { root.join("engine/defs/out") };
    if own {
        fs::remove_dir_all(&out).ok();
    }
    let abs = |p: &Path| std::path::absolute(p).unwrap_or_else(|_| p.into());
    let o = Command::new("sclang").arg(abs(&root.join("engine/defs/build.scd"))).env("QT_QPA_PLATFORM", "offscreen")
        .env("SC80_LAYOUT", abs(&venue.join("config/layout.json"))).env("SC80_DEFS", abs(&out)).current_dir(root).stdin(Stdio::null()).output()
        .map_err(|e| format!("sclang startet nicht: {e}"))?;
    if !o.status.success() || !out.join("defs.json").is_file() {
        return Err("sclang hat keine Klangdefinitionen gebaut".into());
    }
    if !own {
        return Ok(out);
    }
    let dst = venue.join("defs");
    fs::write(out.join("stand.json"), stand(root, venue).to_string()).and_then(|_| {
        fs::remove_dir_all(&dst).or_else(|e| if e.kind() == std::io::ErrorKind::NotFound { Ok(()) } else { Err(e) })
    }).and_then(|_| fs::rename(&out, &dst)).map_err(|e| format!("Klangdefinitionen: {e}"))?;
    Ok(dst)
}

/// Ordner mit den Klangdefinitionen, die zum Layout passen, und was dabei zu melden ist. Nach einem Update baut der Server
/// sie bei eigenem Layout einmal neu.
pub fn defs(root: &Path, venue: &Path) -> (PathBuf, Option<(&'static str, String)>) {
    let given = root.join("engine/defs/out");
    if venue == root || sig(root) == sig(venue) {
        return (given, None);
    }
    let own = venue.join("defs");
    let have: Value = fs::read_to_string(own.join("stand.json")).ok().and_then(|t| serde_json::from_str(&t).ok()).unwrap_or(Value::Null);
    let want = stand(root, venue);
    if have == want {
        return (own, None);
    }
    match build_defs(root, venue) {
        Ok(d) => (d, Some(("info", "Klangdefinitionen für das eigene Layout neu gebaut".into()))),
        Err(e) if have["speakers"] == want["speakers"] => (own, Some(("warn", format!("Klangdefinitionen sind noch von der vorigen Version: {e}")))),
        Err(e) => (given, Some(("err", format!("Klangdefinitionen passen nicht zum Layout: {e}")))),
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn dirs(name: &str) -> (PathBuf, PathBuf) {
        let d = std::env::temp_dir().join(format!("venue-{}-{name}", std::process::id()));
        fs::remove_dir_all(&d).ok();
        (d.join("root"), d.join("ort"))
    }
    fn put(p: PathBuf, t: &str) {
        fs::create_dir_all(p.parent().unwrap()).unwrap();
        fs::write(p, t).unwrap();
    }

    #[test]
    fn update_laesst_eigenes_stehen() {
        let (root, venue) = dirs("fill");
        for (f, t) in [("config/layout.json", "L1"), ("scenes/kern/a.json", "A1"), ("scenes/kern/b.json", "B1"), ("scenes/kern/c.json", "C1"),
                       ("samples/lib/index.json", "I1"), ("samples/lib/x/01.wav", "W")] {
            put(root.join(f), t);
        }
        fill(&root, &venue).unwrap();
        let get = |f: &str| fs::read_to_string(venue.join(f)).ok();
        assert_eq!(get("samples/lib/x/01.wav").as_deref(), Some("W"));
        put(venue.join("scenes/kern/a.json"), "meins");
        put(venue.join("scenes/kern/neu.json"), "N");
        fs::remove_file(venue.join("scenes/kern/c.json")).unwrap();
        // neue Version bringt überall anderes mit
        for (f, t) in [("config/layout.json", "L2"), ("scenes/kern/a.json", "A2"), ("scenes/kern/b.json", "B2"), ("scenes/kern/c.json", "C2")] {
            put(root.join(f), t);
        }
        fill(&root, &venue).unwrap();
        assert_eq!(get("config/layout.json").as_deref(), Some("L1"), "die Anlage vor Ort bleibt");
        assert_eq!(get("scenes/kern/a.json").as_deref(), Some("meins"));
        assert_eq!(get("scenes/kern/neu.json").as_deref(), Some("N"));
        assert_eq!(get("scenes/kern/b.json").as_deref(), Some("B2"), "unverändert: neue Fassung");
        assert_eq!(get("scenes/kern/c.json"), None, "gelöscht bleibt gelöscht");
        // auch nach dem zweiten Update gilt die eigene Fassung
        put(root.join("scenes/kern/a.json"), "A3");
        fill(&root, &venue).unwrap();
        assert_eq!(get("scenes/kern/a.json").as_deref(), Some("meins"));
        fs::remove_dir_all(root.parent().unwrap()).ok();
    }

    #[test]
    fn sicherung_vor_versionswechsel() {
        let (data, venue) = dirs("copy");
        put(data.join("shows/probe.json"), "S");
        put(data.join("state/x.json"), "Z");
        put(venue.join("config/layout.json"), "L");
        assert_eq!(keep_copy(&data, &venue, "0.2.0", "2026-01-01_10-00-00").unwrap(), None, "erster Start: nichts zu sichern");
        assert_eq!(keep_copy(&data, &venue, "0.2.0", "2026-01-02_10-00-00").unwrap(), None);
        let n = keep_copy(&data, &venue, "0.3.0", "2026-01-03_10-00-00").unwrap().unwrap();
        let d = data.join("sicherungen").join(n);
        assert_eq!(fs::read_to_string(d.join("shows/probe.json")).unwrap(), "S");
        assert_eq!(fs::read_to_string(d.join("ort/config/layout.json")).unwrap(), "L");
        for k in 0..12 {
            keep_copy(&data, &venue, &format!("1.0.{k}"), &format!("2026-02-{:02}_10-00-00", k + 1)).unwrap();
        }
        assert_eq!(fs::read_dir(data.join("sicherungen")).unwrap().count(), COPIES);
        fs::remove_dir_all(data.parent().unwrap()).ok();
    }
}
