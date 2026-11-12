//! Nativer Wirt der Probe.
//!   probe-native hash  <szene.json> <sek>
//!   probe-native score <szene.json> <samples> <defs> <sek> <aus.osc> [<t> <id> <param> <wert>]...
//!   probe-native play  <szene.json> <samples> <defs> <sek> [port] [<t> <id> <param> <wert>]...
use stagecore::osc::{self, Arg};
use stagecore::{Core, Event};
use std::net::UdpSocket;
use std::time::{Duration, Instant, SystemTime, UNIX_EPOCH};
use std::{env, fs, path::Path, thread};

const DEFS: [&str; 3] = ["pr_loop", "pr_shot", "pr_room"];

fn setup(core: &Core, samples: &str, defs: &str) -> Vec<Vec<u8>> {
    let mut v = Vec::new();
    for d in DEFS {
        let bytes = fs::read(Path::new(defs).join(format!("{d}.scsyndef"))).expect("Klangdefinition fehlt");
        v.push(osc::msg("/d_recv", &[Arg::B(&bytes)]));
    }
    for s in core.samples() {
        let p = fs::canonicalize(Path::new(samples).join(&s.src).join(format!("{:02}.wav", s.index)))
            .expect("Klangdatei fehlt");
        v.push(osc::msg("/b_allocRead", &[Arg::I(s.buf), Arg::S(p.to_str().unwrap())]));
    }
    v
}

struct Change {
    t: f64,
    id: String,
    param: String,
    value: f64,
}

fn changes(args: &[String]) -> Vec<Change> {
    args.chunks(4)
        .filter(|c| c.len() == 4)
        .map(|c| Change { t: c[0].parse().unwrap(), id: c[1].clone(), param: c[2].clone(), value: c[3].parse().unwrap() })
        .collect()
}

/// Szene in Schritten durchrechnen; Regleränderungen zum jeweiligen Zeitpunkt einstreuen.
fn run(core: &mut Core, secs: f64, ch: &[Change], mut out: impl FnMut(Event)) {
    for e in core.start() {
        out(e);
    }
    let step = 0.25;
    let mut t = 0.0;
    let mut done = vec![false; ch.len()];
    while t < secs {
        for (i, c) in ch.iter().enumerate() {
            if !done[i] && c.t <= t {
                done[i] = true;
                for e in core.set(&c.id, &c.param, c.value, t) {
                    out(e);
                }
            }
        }
        t += step;
        for e in core.advance(t) {
            out(e);
        }
    }
}

fn main() {
    let a: Vec<String> = env::args().collect();
    let json = fs::read_to_string(&a[2]).expect("Szene fehlt");
    match a[1].as_str() {
        "hash" => println!("{}", stagecore::fingerprint(&json, a[3].parse().unwrap()).unwrap()),
        "score" => {
            let secs: f64 = a[5].parse().unwrap();
            let mut core = Core::new(&json).unwrap();
            let mut file = Vec::new();
            let mut put = |t: f64, m: &[u8]| {
                let b = osc::bundle(t, &[m]);
                file.extend_from_slice(&(b.len() as i32).to_be_bytes());
                file.extend_from_slice(&b);
            };
            for m in setup(&core, &a[3], &a[4]) {
                put(0.0, &m);
            }
            let mut n = 0;
            run(&mut core, secs, &changes(&a[7..]), |e| {
                n += 1;
                put(e.t + 0.1, &e.msg)
            });
            put(secs + 0.1, &osc::msg("/c_set", &[Arg::I(0), Arg::I(0)]));
            fs::write(&a[6], file).unwrap();
            println!("{n} Ereignisse → {}", a[6]);
        }
        "play" => {
            let secs: f64 = a[5].parse().unwrap();
            let port = a.get(6).map(|s| s.as_str()).unwrap_or("57110");
            let rest = if a.len() > 7 { &a[7..] } else { &[] };
            let ch = changes(rest);
            let sock = UdpSocket::bind("127.0.0.1:0").unwrap();
            sock.connect(format!("127.0.0.1:{port}")).unwrap();
            sock.set_read_timeout(Some(Duration::from_millis(500))).unwrap();
            let mut core = Core::new(&json).unwrap();
            for m in setup(&core, &a[3], &a[4]) {
                sock.send(&m).unwrap();
            }
            thread::sleep(Duration::from_millis(1500));
            let ntp0 = SystemTime::now().duration_since(UNIX_EPOCH).unwrap().as_secs_f64() + 2208988800.0 + 0.2;
            let t0 = Instant::now();
            let send = |e: Event| {
                sock.send(&osc::bundle(ntp0 + e.t, &[&e.msg])).unwrap();
            };
            for e in core.start() {
                send(e);
            }
            let mut done = vec![false; ch.len()];
            let mut last_status = 0.0;
            loop {
                let now = t0.elapsed().as_secs_f64();
                if now >= secs {
                    break;
                }
                for (i, c) in ch.iter().enumerate() {
                    if !done[i] && c.t <= now {
                        done[i] = true;
                        for e in core.set(&c.id, &c.param, c.value, now) {
                            send(e);
                        }
                    }
                }
                for e in core.advance(now + 0.3) {
                    send(e);
                }
                if now - last_status >= 2.0 {
                    last_status = now;
                    sock.send(&osc::msg("/status", &[])).unwrap();
                    let mut buf = [0u8; 256];
                    if let Ok(n) = sock.recv(&mut buf) {
                        // /status.reply ,iiiiiffdd → ugens, synths an Position 2 und 3
                        let args = &buf[32.min(n)..n];
                        if args.len() >= 12 {
                            let synths = i32::from_be_bytes(args[8..12].try_into().unwrap());
                            println!("t={now:5.1}s  laufende Synths: {synths}");
                        }
                    }
                }
                thread::sleep(Duration::from_millis(50));
            }
            sock.send(&osc::msg("/g_freeAll", &[Arg::I(0)])).unwrap();
        }
        _ => eprintln!("unbekannter Befehl"),
    }
}
