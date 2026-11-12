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

/// Nachrichten eines Pakets: ein Bündel (auch geschachtelt) wird ausgepackt, eine einzelne Nachricht bleibt, wie sie ist.
pub fn unbundle(p: &[u8]) -> Vec<&[u8]> {
    if !p.starts_with(b"#bundle\0") {
        return vec![p];
    }
    let mut out = Vec::new();
    let mut i = 16;
    while i + 4 <= p.len() {
        let n = i32::from_be_bytes(p[i..i + 4].try_into().unwrap()).max(0) as usize;
        i += 4;
        if i + n > p.len() {
            break;
        }
        out.extend(unbundle(&p[i..i + n]));
        i += n;
    }
    out
}

/// Nachricht lesen: Adresse und Argumente (Zahlen, Zeichenketten, Wahrheitswerte; Datenblöcke werden zu "").
pub fn decode(m: &[u8]) -> Option<(String, Vec<crate::show::Val>)> {
    use crate::show::Val;
    fn text(m: &[u8], at: &mut usize) -> Option<String> {
        let end = *at + m.get(*at..)?.iter().position(|b| *b == 0)?;
        let s = String::from_utf8_lossy(&m[*at..end]).to_string();
        *at = (end / 4 + 1) * 4;
        Some(s)
    }
    let mut at = 0;
    let addr = text(m, &mut at)?;
    if !addr.starts_with('/') {
        return None;
    }
    let mut args = Vec::new();
    if at >= m.len() {
        return Some((addr, args));
    }
    let tags = text(m, &mut at)?;
    for c in tags.chars().skip(1) {
        match c {
            'i' => {
                args.push(Val::I(i32::from_be_bytes(m.get(at..at + 4)?.try_into().ok()?) as i64));
                at += 4;
            }
            'f' => {
                args.push(Val::F(f32::from_be_bytes(m.get(at..at + 4)?.try_into().ok()?) as f64));
                at += 4;
            }
            'd' => {
                args.push(Val::F(f64::from_be_bytes(m.get(at..at + 8)?.try_into().ok()?)));
                at += 8;
            }
            'h' => {
                args.push(Val::I(i64::from_be_bytes(m.get(at..at + 8)?.try_into().ok()?)));
                at += 8;
            }
            's' | 'S' => args.push(Val::S(text(m, &mut at)?)),
            'b' => {
                let n = i32::from_be_bytes(m.get(at..at + 4)?.try_into().ok()?).max(0) as usize;
                at += 4 + n.div_ceil(4) * 4;
                args.push(Val::S(String::new()));
            }
            'T' => args.push(Val::I(1)),
            'F' => args.push(Val::I(0)),
            _ => {}
        }
    }
    Some((addr, args))
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::show::Val;

    #[test]
    fn hin_und_zurueck() {
        let m = msg("/obj/a/pos", &[Arg::F(1.5), Arg::I(-3), Arg::S("hafen"), Arg::B(&[1, 2, 3]), Arg::S("x")]);
        let (addr, args) = decode(&m).unwrap();
        assert_eq!(addr, "/obj/a/pos");
        assert_eq!(args, [Val::F(1.5), Val::I(-3), Val::S("hafen".into()), Val::S("".into()), Val::S("x".into())]);
        let b = bundle(1.0, &[&m, &msg("/panic", &[])]);
        let parts = unbundle(&b);
        assert_eq!(parts.len(), 2);
        assert_eq!(decode(parts[1]).unwrap(), ("/panic".to_string(), vec![]));
        assert!(decode(&m[..9]).is_none(), "abgeschnitten");
    }
}
