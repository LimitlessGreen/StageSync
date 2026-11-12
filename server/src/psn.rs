//! PosiStageNet (PSN v2) empfangen, portiert aus `tools/psn.py`. Läuft, wenn `config/tracking.json` "enabled": true hat:
//!   {"enabled": true, "group": "236.10.10.10", "port": 56565, "rate": 30, "trackers": {"1": 1},
//!    "origin": [0, 0], "scale": [1, 1], "rotate_deg": 0}       PSN-Tracker → Mikroport (/mic/<n>/pos)
//! Testsender: `tools/psn.py send --to 127.0.0.1`.

use crate::showio::Ev;
use serde_json::Value;
use std::collections::HashMap;
use std::net::{Ipv4Addr, UdpSocket};
use std::sync::mpsc::Sender;
use std::thread;
use std::time::Instant;

const DATA_PACKET: u32 = 0x6755;

fn chunks(buf: &[u8]) -> Vec<(u32, &[u8])> {
    let mut out = Vec::new();
    let mut off = 0;
    while off + 4 <= buf.len() {
        let hdr = u32::from_le_bytes(buf[off..off + 4].try_into().unwrap());
        let (id, len) = (hdr & 0xFFFF, ((hdr >> 16) & 0x7FFF) as usize);
        let end = (off + 4 + len).min(buf.len());
        out.push((id, &buf[off + 4..end]));
        off += 4 + len;
    }
    out
}

/// Tracker-ID → (x, y, z) aus einem PSN_DATA-Paket
pub fn parse(packet: &[u8]) -> HashMap<u32, (f32, f32, f32)> {
    let mut out = HashMap::new();
    let f = |b: &[u8], i: usize| f32::from_le_bytes(b[i * 4..i * 4 + 4].try_into().unwrap());
    for (cid, body) in chunks(packet) {
        if cid != DATA_PACKET {
            continue;
        }
        for (sub, data) in chunks(body) {
            if sub != 1 {
                continue; // nur PSN_DATA_TRACKER_LIST
            }
            for (tid, tdata) in chunks(data) {
                for (field, val) in chunks(tdata) {
                    if field == 0 && val.len() >= 12 {
                        out.insert(tid, (f(val, 0), f(val, 1), f(val, 2)));
                    }
                }
            }
        }
    }
    out
}

pub fn start(cfg: &Value, tx: Sender<Ev>) -> Result<String, String> {
    let group: Ipv4Addr = cfg["group"].as_str().unwrap_or("236.10.10.10").parse().map_err(|_| "PSN: Gruppe ungültig")?;
    let port = cfg["port"].as_u64().unwrap_or(56565) as u16;
    let sock = UdpSocket::bind(("0.0.0.0", port)).map_err(|e| format!("PSN Port {port}: {e}"))?;
    sock.join_multicast_v4(&group, &Ipv4Addr::UNSPECIFIED).map_err(|e| format!("PSN {group}: {e}"))?;
    let map: HashMap<u32, i64> = cfg["trackers"].as_object().map(|m| {
        m.iter().filter_map(|(k, v)| Some((k.parse().ok()?, v.as_i64()?))).collect()
    }).unwrap_or_default();
    let gap = 1.0 / cfg["rate"].as_f64().unwrap_or(30.0).max(1.0);
    let a = cfg["rotate_deg"].as_f64().unwrap_or(0.0).to_radians();
    let num = |v: &Value, i: usize, d: f64| v[i].as_f64().unwrap_or(d);
    let (ox, oy) = (num(&cfg["origin"], 0, 0.0), num(&cfg["origin"], 1, 0.0));
    let (sx, sy) = (num(&cfg["scale"], 0, 1.0), num(&cfg["scale"], 1, 1.0));
    let info = format!("Tracking: PSN {group}:{port}, Tracker {map:?}");
    thread::spawn(move || {
        let t0 = Instant::now();
        let mut last: HashMap<u32, (f64, f64, f64)> = HashMap::new();
        let mut buf = [0u8; 2048];
        while let Ok(n) = sock.recv(&mut buf) {
            for (tid, (x, y, _)) in parse(&buf[..n]) {
                let Some(&mic) = map.get(&tid) else { continue };
                let (x, y) = (x as f64, y as f64);
                let ex = ox + sx * (x * a.cos() - y * a.sin());
                let ey = oy + sy * (x * a.sin() + y * a.cos());
                let now = t0.elapsed().as_secs_f64();
                let (t, lx, ly) = last.get(&tid).copied().unwrap_or((-1e9, 1e9, 1e9));
                if now - t >= gap && (ex - lx).hypot(ey - ly) > 0.02 {
                    last.insert(tid, (now, ex, ey));
                    let r = |v: f64| (v * 100.0).round() / 100.0;
                    if tx.send(Ev::Psn(mic, r(ex), r(ey))).is_err() {
                        return;
                    }
                }
            }
        }
    });
    Ok(info)
}

#[cfg(test)]
mod tests {
    #[test]
    fn paket() {
        // wie psn.build({3: (1.5, -2.0, 1.6)}): Kopf + Trackerliste
        let ch = |id: u32, body: Vec<u8>, sub: bool| {
            let mut v = (id | ((body.len() as u32) << 16) | ((sub as u32) << 31)).to_le_bytes().to_vec();
            v.extend(body);
            v
        };
        let pos: Vec<u8> = [1.5f32, -2.0, 1.6].iter().flat_map(|f| f.to_le_bytes()).collect();
        let head = ch(0, vec![0; 12], false);
        let tl = ch(1, ch(3, ch(0, pos, false), true), true);
        let pk = ch(super::DATA_PACKET, [head, tl].concat(), true);
        let t = super::parse(&pk);
        assert_eq!(t[&3], (1.5, -2.0, 1.6));
    }
}
