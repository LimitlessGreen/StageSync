//! Kleinster OSC-Kodierer: Nachrichten und Bündel mit Zeitstempel.

#[derive(Clone, Copy)]
pub enum Arg<'a> {
    I(i32),
    F(f32),
    S(&'a str),
    B(&'a [u8]),
}

fn pad(v: &mut Vec<u8>) {
    while v.len() % 4 != 0 {
        v.push(0);
    }
}

fn put_str(v: &mut Vec<u8>, s: &str) {
    v.extend_from_slice(s.as_bytes());
    v.push(0);
    pad(v);
}

pub fn msg(addr: &str, args: &[Arg]) -> Vec<u8> {
    let mut v = Vec::with_capacity(64);
    put_str(&mut v, addr);
    let mut tags = String::from(",");
    for a in args {
        tags.push(match a {
            Arg::I(_) => 'i',
            Arg::F(_) => 'f',
            Arg::S(_) => 's',
            Arg::B(_) => 'b',
        });
    }
    put_str(&mut v, &tags);
    for a in args {
        match a {
            Arg::I(i) => v.extend_from_slice(&i.to_be_bytes()),
            Arg::F(f) => v.extend_from_slice(&f.to_be_bytes()),
            Arg::S(s) => put_str(&mut v, s),
            Arg::B(b) => {
                v.extend_from_slice(&(b.len() as i32).to_be_bytes());
                v.extend_from_slice(b);
                pad(&mut v);
            }
        }
    }
    v
}

/// Bündel mit einem Zeitstempel in Sekunden (NTP seit 1900, oder Sekunden ab Start für Offline-Rendern).
pub fn bundle(time: f64, msgs: &[&[u8]]) -> Vec<u8> {
    let mut v = Vec::with_capacity(32);
    v.extend_from_slice(b"#bundle\0");
    let secs = time.floor();
    let frac = ((time - secs) * 4294967296.0) as u32;
    v.extend_from_slice(&(secs as u32).to_be_bytes());
    v.extend_from_slice(&frac.to_be_bytes());
    for m in msgs {
        v.extend_from_slice(&(m.len() as i32).to_be_bytes());
        v.extend_from_slice(m);
    }
    v
}
