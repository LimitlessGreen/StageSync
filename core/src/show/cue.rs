//! Was ein Cue ist: Arten, Felder, Vorgaben, Show-Datei in gültiger Form.

use super::Val;
use serde_json::{json, Map, Value};

pub type Cue = Map<String, Value>;

pub(super) const CONT: [&str; 3] = ["none", "continue", "follow"];
pub(super) const MSC_CMD: [(&str, u8); 11] = [
    ("go", 1), ("stop", 2), ("resume", 3), ("timed_go", 4), ("load", 5), ("set", 6), ("fire", 7), ("all_off", 8),
    ("restore", 9), ("reset", 10), ("go_off", 11),
];

fn common() -> Vec<(&'static str, Value)> {
    vec![
        ("number", json!("")), ("name", json!("")), ("notes", json!("")), ("pre", json!(0.0)), ("cont", json!("none")),
        ("armed", json!(true)), ("color", json!("")), ("group", json!("")), ("tc", json!("")), ("trig", json!("")),
    ]
}

fn defaults(t: &str) -> Option<Vec<(&'static str, Value)>> {
    Some(match t {
        "audio" => vec![("src", json!("")), ("x", json!(0.0)), ("y", json!(-4.0)), ("gain", json!(0.0)),
                        ("fadeIn", json!(0.05)), ("width", json!(0.0))],
        // Film, Standbild, Text, Kamera, Farbfläche – je nach `src`: file:… text cam:… url:… color:#rrggbb
        "video" => vec![("src", json!("")), ("x", json!(0.0)), ("y", json!(-4.0)), ("gain", json!(0.0)),
                        ("fadeIn", json!(0.0)), ("width", json!(0.0)), ("stage", json!(""))],
        "scene" => vec![("scene", json!("")), ("fade", json!(3.0))],
        "fade" => vec![("target", json!("")), ("obj", json!("")), ("gain", json!(-60.0)), ("time", json!(5.0)),
                       ("stop", json!(true))],
        "stop" => vec![("target", json!("")), ("time", json!(2.0))],
        "engine" => vec![("addr", json!("")), ("args", json!(""))],
        "seq" => vec![("seq", json!(""))],
        "osc" => vec![("patch", json!("")), ("addr", json!("")), ("args", json!(""))],
        "ma3" => vec![("patch", json!("")), ("cmd", json!(""))],
        "midi" => vec![("kind", json!("note_on")), ("ch", json!(1)), ("d1", json!(60)), ("d2", json!(127))],
        "msc" => vec![("dev", json!(127)), ("cmd", json!("go")), ("cue", json!("")), ("list", json!(""))],
        "wait" => vec![("time", json!(5.0))],
        "memo" => vec![],
        "group" => vec![("mode", json!("all"))],
        "start" => vec![("target", json!(""))],
        "goto" => vec![("target", json!(""))],
        "pause" | "reset" | "arm" | "disarm" => vec![("target", json!(""))],
        "load" => vec![("target", json!("")), ("at", json!(0.0))],
        // Schleife verlassen: `whole` = die Schleife um die ganze Datei statt des Abschnitts
        "devamp" => vec![("target", json!("")), ("whole", json!(false)), ("next", json!(false)), ("halt", json!(false))],
        "target" => vec![("target", json!("")), ("to", json!(""))],
        _ => return None,
    })
}

/// Zusatzfelder: stehen nur in der Show-Datei, wenn sie vom Vorgabewert abweichen. Gelesen mit `s`/`f`/`b`/`i`, die
/// Vorgabe muss also „leer“ bedeuten – Ausnahmen stehen in `EXTRA_DEF`.
pub(super) fn extras(t: &str) -> Vec<(&'static str, Value)> {
    let mut v = vec![
        ("post", json!(0.0)),      // Nachlauf: bei „nächster startet mit“ so lange warten
        ("skip", json!(false)),    // unscharf = ganz übergehen statt nur ohne Wirkung
        ("flag", json!(false)),    // Merker
        ("color2", json!("")),     // Farbe, sobald der Cue einmal gelaufen ist
        ("key", json!("")),        // Taste am Bedienplatz
        ("release", json!(false)), // Loslassen der Taste = zweites Auslösen
        ("wall", json!("")),       // Uhrzeit hh:mm[:ss]
        ("days", json!("")),       // Wochentage 1 (Mo) … 7 (So), leer = jeden Tag
        ("second", json!("")),     // zweites Auslösen: "" neu starten | none | stop | panic | devamp | next | prev
        ("over", json!("")),       // andere ausblenden: peers | list | all
        ("overTime", json!(2.0)),
        ("duck", json!(0.0)),      // andere Klänge der Liste absenken, solange dieser läuft (dB)
        ("duckTime", json!(1.0)),
        ("inlist", json!("")),     // Cue-Liste oder Cart, leer = Hauptliste
        ("cell", json!(0)),        // Platz im Cart
    ];
    if t == "video" {
        v.extend([
            ("layer", json!(0)),       // höhere liegen vorn; bei Gleichstand der später gestartete
            ("fit", json!("")),        // "" = ganz zu sehen | cover = füllt | stretch = verzerrt | orig = Bildpunkt für Bildpunkt
            ("pic", json!({})),        // Lage und Farbe, siehe `PIC`
            ("crop", json!([])),       // beschneiden: links, oben, rechts, unten (Teile des Bildes)
            ("blend", json!("")),      // "" = darüber | add | screen | multiply
            ("dur", json!(0.0)),       // Standzeit ohne Film, 0 = bis zum Stopp
            ("fadeOut", json!(0.0)),   // Ausblenden vor dem Ende
            ("hold", json!(false)),    // am Ende auf dem letzten Bild stehen bleiben
            ("text", json!("")),
            ("style", json!({})),      // Schrift: font size color align bold italic back shadow outline
        ]);
    }
    match t {
        "audio" | "video" => v.extend([
            ("start", json!(0.0)), ("end", json!(0.0)), ("loops", json!(1)), ("rate", json!(1.0)), ("keep", json!(false)),
            ("env", json!([])),    // Lautstärkekurve [[Stelle s, dB], …]
            ("slices", json!([])), // Abschnitte [[Anfang s, Anzahl], …], 0 = überspringen, -1 = endlos
            ("route", json!("")),  // "" = Ort im Raum, "direct" = Pegel je Lautsprecher
            ("levels", json!({})), // {Lautsprecher: [dB Kanal 1, dB Kanal 2]}
        ]),
        "fade" => v.extend([
            ("rel", json!(false)), ("curve", json!("")), ("rate", json!(0.0)),
            ("pic", json!({})),        // nur was hier steht, wird am Bild geblendet
            ("only", json!("")),       // "pic" = den Ton in Ruhe lassen
        ]),
        "group" => v.extend([("xfade", json!(0.0)), ("loop", json!(false)), ("shuffle", json!(false))]),
        _ => {}
    }
    v
}

pub(super) const EXTRA_DEF: [(&str, f64); 4] = [("overTime", 2.0), ("duckTime", 1.0), ("rate", 1.0), ("loops", 1.0)];

/// Zusatzfeld mit seiner Vorgabe lesen
pub(super) fn x(c: &Cue, k: &str) -> f64 {
    c.get(k).and_then(Value::as_f64)
        .unwrap_or_else(|| EXTRA_DEF.iter().find(|e| e.0 == k).map(|e| e.1).unwrap_or(0.0))
}

/// Gruppenarten: alle zugleich · der Reihe nach (Zeiger geht hinein) · nur der erste · zufällig einer · Playlist
pub(super) const GROUP_MODES: [&str; 5] = ["all", "first", "one", "random", "playlist"];

pub(super) fn pairs(v: Option<&Value>) -> Vec<(f64, f64)> {
    v.and_then(Value::as_array).map(|a| a.iter().filter_map(|p| Some((p.get(0)?.as_f64()?, p.get(1)?.as_f64()?))).collect())
        .unwrap_or_default()
}

/// "hh:mm[:ss]" → Sekunden seit Mitternacht
pub fn day_time(text: &str) -> Option<i64> {
    let p: Vec<i64> = text.trim().split(':').map(|x| x.parse::<i64>().ok().filter(|n| *n >= 0)).collect::<Option<_>>()?;
    let (h, m, s) = match p.as_slice() {
        [h, m] => (*h, *m, 0),
        [h, m, s] => (*h, *m, *s),
        _ => return None,
    };
    (h < 24 && m < 60 && s < 60).then_some(h * 3600 + m * 60 + s)
}

pub fn default_settings() -> Value {
    json!({
        "panicTime": 3.0, "patches": [], "midiOut": "", "midiIn": "", "oscIn": 53000,
        "midiMap": {"go": "", "stop": "", "panic": "", "next": "", "prev": ""},
        "mscIn": true, "mtcIn": false
    })
}

pub(super) fn truthy(v: &Value) -> bool {
    match v {
        Value::Null => false,
        Value::Bool(b) => *b,
        Value::Number(n) => n.as_f64().map(|f| f != 0.0).unwrap_or(false),
        Value::String(s) => !s.is_empty(),
        Value::Array(a) => !a.is_empty(),
        Value::Object(o) => !o.is_empty(),
    }
}

pub(super) fn to_f64(v: &Value) -> Result<f64, String> {
    if !truthy(v) {
        return Ok(0.0);
    }
    match v {
        Value::Bool(_) => Ok(1.0),
        Value::Number(n) => Ok(n.as_f64().unwrap_or(0.0)),
        Value::String(s) => s.trim().parse::<f64>().map_err(|_| format!("keine Zahl: {s}")),
        _ => Err("keine Zahl".into()),
    }
}

pub(super) fn to_text(v: &Value) -> String {
    let s = match v {
        Value::Null => String::new(),
        Value::String(s) => s.clone(),
        Value::Bool(b) => (if *b { "True" } else { "False" }).into(),
        other => other.to_string(),
    };
    s.chars().take(2000).collect()
}

/// Unbekannte Felder verwerfen, Typen richten.
pub fn clean_cue(c: &Cue) -> Result<Cue, String> {
    let t = c.get("type").and_then(Value::as_str).unwrap_or("");
    let Some(spec) = defaults(t) else { return Err(format!("Cue-Art unbekannt: {t}")) };
    let id = c.get("id").ok_or("Cue ohne id")?;
    let mut out = Cue::new();
    out.insert("id".into(), json!(to_text(id)));
    out.insert("type".into(), json!(t));
    for (k, d) in common().into_iter().chain(spec) {
        let v = c.get(k).unwrap_or(&d);
        let nv = if d.is_boolean() {
            json!(truthy(v))
        } else if d.is_i64() {
            json!(to_f64(v)?.trunc() as i64)
        } else if d.is_f64() {
            json!(to_f64(v)?)
        } else {
            json!(to_text(v))
        };
        out.insert(k.into(), nv);
    }
    for (k, d) in extras(t) {
        let Some(v) = c.get(k) else { continue };
        let nv = if d.is_boolean() {
            json!(truthy(v))
        } else if d.is_i64() {
            json!(to_f64(v)?.trunc() as i64)
        } else if d.is_f64() {
            json!(to_f64(v)?)
        } else if d.is_array() || d.is_object() {
            if std::mem::discriminant(v) == std::mem::discriminant(&d) { v.clone() } else { d.clone() }
        } else {
            json!(to_text(v))
        };
        if nv != d {
            out.insert(k.into(), nv);
        }
    }
    if t == "group" && !GROUP_MODES.contains(&s(&out, "mode")) {
        out.insert("mode".into(), json!("all"));
    }
    if !CONT.contains(&s(&out, "cont")) {
        out.insert("cont".into(), json!("none"));
    }
    let pre = f(&out, "pre").max(0.0);
    out.insert("pre".into(), json!(pre));
    Ok(out)
}

pub(super) fn s<'a>(c: &'a Cue, k: &str) -> &'a str {
    c.get(k).and_then(Value::as_str).unwrap_or("")
}
pub(super) fn f(c: &Cue, k: &str) -> f64 {
    c.get(k).and_then(Value::as_f64).unwrap_or(0.0)
}
pub(super) fn b(c: &Cue, k: &str) -> bool {
    c.get(k).and_then(Value::as_bool).unwrap_or(false)
}

/// "1 2.5 hallo 'zwei worte'" -> [1, 2.5, "hallo", "zwei worte"]
pub fn parse_args(text: &str) -> Vec<Val> {
    let parts = shlex(text).unwrap_or_else(|| text.split_whitespace().map(String::from).collect());
    parts
        .into_iter()
        .map(|p| {
            if let Ok(i) = p.parse::<i64>() {
                Val::I(i)
            } else if let Ok(x) = p.parse::<f64>() {
                Val::F(x)
            } else {
                Val::S(p)
            }
        })
        .collect()
}

/// Zerlegen wie eine Shell (einfache und doppelte Anführungszeichen, Rückstrich). None bei offenem Anführungszeichen.
fn shlex(text: &str) -> Option<Vec<String>> {
    let mut out = Vec::new();
    let mut cur = String::new();
    let mut has = false;
    let mut it = text.chars().peekable();
    while let Some(ch) = it.next() {
        match ch {
            '\'' => {
                has = true;
                loop {
                    match it.next()? {
                        '\'' => break,
                        c => cur.push(c),
                    }
                }
            }
            '"' => {
                has = true;
                loop {
                    match it.next()? {
                        '"' => break,
                        '\\' => match it.next()? {
                            c @ ('"' | '\\') => cur.push(c),
                            c => {
                                cur.push('\\');
                                cur.push(c)
                            }
                        },
                        c => cur.push(c),
                    }
                }
            }
            '\\' => {
                has = true;
                cur.push(it.next()?);
            }
            c if c.is_whitespace() => {
                if has {
                    out.push(std::mem::take(&mut cur));
                    has = false;
                }
            }
            c => {
                has = true;
                cur.push(c);
            }
        }
    }
    if has {
        out.push(cur);
    }
    Some(out)
}

/// "hh:mm:ss:ff" -> Bilder bei 25 je Sekunde
pub fn tc_frames(text: &str) -> Option<i64> {
    let t = text.trim();
    let parts: Vec<&str> = t.split(|c| c == ':' || c == ';' || c == '.').collect();
    if parts.len() != 4 || t.matches(':').count() < 2 {
        return None;
    }
    // die ersten beiden Trenner müssen Doppelpunkte sein
    let mut seps = t.chars().filter(|c| matches!(c, ':' | ';' | '.'));
    if seps.next() != Some(':') || seps.next() != Some(':') {
        return None;
    }
    let mut n = [0i64; 4];
    for (i, p) in parts.iter().enumerate() {
        if p.is_empty() || !p.chars().all(|c| c.is_ascii_digit()) {
            return None;
        }
        n[i] = p.parse().ok()?;
    }
    Some(((n[0] * 60 + n[1]) * 60 + n[2]) * 25 + n[3])
}

pub(super) fn is_plain_number(t: &str) -> bool {
    let mut parts = t.splitn(2, '.');
    let a = parts.next().unwrap_or("");
    let ok = |p: &str| !p.is_empty() && p.chars().all(|c| c.is_ascii_digit());
    ok(a) && parts.next().map(ok).unwrap_or(true)
}

/// MSC-SysEx ohne F0/F7: 7F <Gerät> 02 <Format 01 = Licht> <Befehl> <Cue> 00 <Liste>
pub fn msc_bytes(dev: i64, cmd: &str, cue: &str, list: &str) -> Option<Vec<u8>> {
    let code = MSC_CMD.iter().find(|(n, _)| *n == cmd)?.1;
    let mut d = vec![0x7F, (dev & 0x7F) as u8, 0x02, 0x01, code];
    if !cue.is_empty() {
        d.extend(cue.bytes().filter(u8::is_ascii));
        if !list.is_empty() {
            d.push(0);
            d.extend(list.bytes().filter(u8::is_ascii));
        }
    }
    Some(d)
}

/// Show-Datei in die gültige Form bringen: Einstellungen ergänzen, kaputte und doppelte Cues verwerfen.
pub fn normalize(d: &Value, name: &str) -> Value {
    let mut st = default_settings().as_object().cloned().unwrap();
    if let Some(given) = d.get("settings").and_then(Value::as_object) {
        for (k, v) in given {
            st.insert(k.clone(), v.clone());
        }
    }
    let mut mm = default_settings()["midiMap"].as_object().cloned().unwrap();
    if let Some(given) = st.get("midiMap").and_then(Value::as_object) {
        for (k, v) in given {
            mm.insert(k.clone(), v.clone());
        }
    }
    st.insert("midiMap".into(), Value::Object(mm));
    let mut cues: Vec<Value> = Vec::new();
    let mut seen: Vec<String> = Vec::new();
    for c in d.get("cues").and_then(Value::as_array).cloned().unwrap_or_default() {
        let Some(c) = c.as_object().and_then(|c| clean_cue(c).ok()) else { continue };
        let id = s(&c, "id").to_string();
        if !seen.contains(&id) {
            seen.push(id);
            cues.push(Value::Object(c));
        }
    }
    break_cycles(&mut cues);
    let next = d.get("next").and_then(|n| n.as_f64()).map(|n| n as i64).unwrap_or(cues.len() as i64 + 1);
    let mut out = json!({"name": name, "next": next, "settings": st, "cues": cues});
    // weitere Listen stehen nur in der Datei, wenn es welche gibt
    let lists: Vec<Value> = d.get("lists").and_then(Value::as_array).into_iter().flatten().filter_map(clean_list).collect();
    if !lists.is_empty() {
        out["lists"] = Value::Array(lists);
    }
    out
}

/// Cue-Liste oder Cart: {"id", "name", "kind": list|cart, "rows", "cols"}
pub(super) fn clean_list(l: &Value) -> Option<Value> {
    let id = l.get("id").map(to_text).filter(|i| !i.is_empty())?;
    let name: String = l.get("name").map(to_text).unwrap_or_default().chars().take(60).collect();
    let size = |k: &str, d: i64| l.get(k).and_then(Value::as_f64).map(|n| n as i64).unwrap_or(d).clamp(1, 15);
    Some(if l.get("kind").and_then(Value::as_str) == Some("cart") {
        json!({"id": id, "name": name, "kind": "cart", "rows": size("rows", 4), "cols": size("cols", 4)})
    } else {
        json!({"id": id, "name": name, "kind": "list"})
    })
}

/// Gruppen, die sich gegenseitig enthalten, auflösen – sonst liefe jede Suche nach oben endlos
pub(super) fn break_cycles(cues: &mut [Value]) {
    let up: std::collections::HashMap<String, String> = cues
        .iter()
        .map(|c| (c["id"].as_str().unwrap_or("").to_string(), c["group"].as_str().unwrap_or("").to_string()))
        .collect();
    for c in cues.iter_mut() {
        let id = c["id"].as_str().unwrap_or("").to_string();
        let (mut g, mut n) = (up[&id].as_str(), 0);
        while !g.is_empty() && g != id && n <= up.len() {
            g = up.get(g).map(String::as_str).unwrap_or("");
            n += 1;
        }
        if !g.is_empty() {
            c["group"] = json!("");
        }
    }
}
