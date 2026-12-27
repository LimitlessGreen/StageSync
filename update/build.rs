//! Beim Bauen festgelegt, damit niemand ändern kann, woher eine installierte Fassung ihre Updates holt:
//!   STAGESYNC_VERSION     Version ohne „v“ (sonst aus `git describe`)
//!   STAGESYNC_UPDATE_URL, STAGESYNC_UPDATE_KEY   nur zum Testen
use std::{env, fs, process::Command};

fn main() {
    let setting = |name: &str, default: &dyn Fn() -> String| {
        println!("cargo:rerun-if-env-changed={name}");
        let v = env::var(name).ok().filter(|v| !v.is_empty()).unwrap_or_else(default);
        let v = if name == "STAGESYNC_VERSION" { v.trim_start_matches('v').to_string() } else { v };
        println!("cargo:rustc-env={name}={v}");
    };
    for f in ["key.pub", "../.git/HEAD", "../.git/logs/HEAD", "../.git/packed-refs"] {
        if fs::metadata(f).is_ok() {
            println!("cargo:rerun-if-changed={f}");
        }
    }
    setting("STAGESYNC_VERSION", &|| {
        let o = Command::new("git").args(["describe", "--tags", "--match", "v[0-9]*"]).output();
        let t = o.ok().filter(|o| o.status.success()).map(|o| String::from_utf8_lossy(&o.stdout).trim().to_string());
        t.unwrap_or_else(|| "0.0.0".into())
    });
    setting("STAGESYNC_UPDATE_URL", &|| "https://github.com/LimitlessGreen/StageSync/releases".into());
    setting("STAGESYNC_UPDATE_KEY", &|| {
        let t = fs::read_to_string("key.pub").expect("update/key.pub");
        t.lines().nth(1).expect("Schlüssel in update/key.pub").trim().to_string()
    });
}
