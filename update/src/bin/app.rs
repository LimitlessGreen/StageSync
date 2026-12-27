//! StageSync.exe: der Bedienplatz in der eingestellten Version, ohne Konsolenfenster (Windows). Überall sonst `stagectl app`.
#![cfg_attr(windows, windows_subsystem = "windows")]

fn main() {
    let ctl = std::env::current_exe().unwrap_or_default().with_file_name(if cfg!(windows) { "stagectl.exe" } else { "stagectl" });
    let mut c = std::process::Command::new(ctl);
    #[cfg(windows)]
    {
        use std::os::windows::process::CommandExt;
        c.creation_flags(0x0800_0000); // stagectl ist ein Konsolenprogramm
    }
    let r = c.arg("app").args(std::env::args().skip(1)).spawn();
    if let Err(e) = r {
        eprintln!("stagectl startet nicht: {e}");
        std::process::exit(1);
    }
}
