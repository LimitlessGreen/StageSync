//! Im Netz auffindbar: mDNS-Dienst `_stagesync._tcp` (die App listet die Show-Rechner auf der Verbinden-Seite) und die
//! eigenen Netz-Adressen für `/cfg` (daraus baut die App den QR-Code „Handy verbinden“).
//! Angekündigt wird nur, wenn der Server im Netz freigegeben ist (`PULT_HOST` nicht 127.0.0.1).

use mdns_sd::{ServiceDaemon, ServiceInfo};
use std::process::Command;

pub const SERVICE: &str = "_stagesync._tcp.local.";

/// Name dieses Rechners (nur Zeichen, die in einem mDNS-Namen gehen)
pub fn host_name() -> String {
    let raw = std::env::var("COMPUTERNAME").ok()
        .or_else(|| std::fs::read_to_string("/etc/hostname").ok())
        .or_else(|| Command::new("hostname").output().ok().map(|o| String::from_utf8_lossy(&o.stdout).to_string()))
        .unwrap_or_default();
    let n: String = raw.trim().split('.').next().unwrap_or("").chars()
        .filter(|c| c.is_ascii_alphanumeric() || *c == '-').collect();
    if n.is_empty() { "stagesync".into() } else { n }
}

/// IPv4-Adressen im Netz, ohne Loopback und ohne die Brücken von Docker und virtuellen Maschinen
pub fn lan_addrs() -> Vec<String> {
    let skip = ["docker", "br-", "veth", "virbr", "vmnet", "vboxnet", "lxc"];
    let mut v: Vec<String> = if_addrs::get_if_addrs().unwrap_or_default().into_iter()
        .filter(|i| !i.is_loopback() && !skip.iter().any(|s| i.name.starts_with(s)))
        .filter_map(|i| match i.ip() {
            std::net::IpAddr::V4(a) if !a.is_link_local() => Some(a.to_string()),
            _ => None,
        }).collect();
    v.sort();
    v.dedup();
    v
}

/// Dienst ankündigen. Der Rückgabewert muss leben, solange der Server läuft.
pub fn announce(http_port: u16, ws_port: u16, pin: bool, backup: bool) -> Result<ServiceDaemon, String> {
    let name = host_name();
    let daemon = ServiceDaemon::new().map_err(|e| e.to_string())?;
    let props = [("ws", ws_port.to_string()), ("pin", (pin as u8).to_string()),
                 ("role", if backup { "backup" } else { "main" }.to_string())];
    // mit Port im Namen: Haupt- und Backup-Server dürfen zum Testen auf einem Rechner laufen
    let inst = if http_port == 8080 { name.clone() } else { format!("{name}-{http_port}") };
    let info = ServiceInfo::new(SERVICE, &inst, &format!("{name}.local."), "", http_port, &props[..])
        .map_err(|e| e.to_string())?.enable_addr_auto();
    daemon.register(info).map_err(|e| e.to_string())?;
    Ok(daemon)
}
