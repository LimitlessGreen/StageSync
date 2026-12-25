//! Text-Cues und Testbild als Pixelbild.

use crate::source::Rgba;
use cosmic_text::{Align, Attrs, Buffer, Color, Family, FontSystem, Metrics, Shaping, Style, SwashCache, Weight};
use serde_json::Value;
use std::sync::{Mutex, OnceLock};

fn fonts() -> &'static Mutex<(FontSystem, SwashCache)> {
    static F: OnceLock<Mutex<(FontSystem, SwashCache)>> = OnceLock::new();
    F.get_or_init(|| Mutex::new((FontSystem::new(), SwashCache::new())))
}

/// Schriften dieses Rechners, für die Auswahl in der App
pub fn families() -> Vec<String> {
    let f = fonts().lock().unwrap();
    let mut v: Vec<String> = f.0.db().faces().filter_map(|x| x.families.first().map(|n| n.0.clone())).filter(|n| !n.starts_with('.')).collect();
    v.sort();
    v.dedup();
    v
}

/// "#rrggbb" oder "#rrggbbaa"
pub fn color(t: &str, def: [u8; 4]) -> [u8; 4] {
    let h = t.trim_start_matches('#');
    let n = |i: usize| h.get(i..i + 2).and_then(|x| u8::from_str_radix(x, 16).ok());
    match (n(0), n(2), n(4)) {
        (Some(r), Some(g), Some(b)) => [r, g, b, n(6).unwrap_or(255)],
        _ => def,
    }
}

fn blend(dst: &mut [u8], c: [u8; 4], a: f32) {
    // gerade Deckkraft über gerader Deckkraft
    let a = a * c[3] as f32 / 255.0;
    let da = dst[3] as f32 / 255.0;
    let out = a + da * (1.0 - a);
    if out <= 0.0 {
        return;
    }
    for k in 0..3 {
        dst[k] = ((c[k] as f32 * a + dst[k] as f32 * da * (1.0 - a)) / out).round() as u8;
    }
    dst[3] = (out * 255.0).round() as u8;
}

/// Deckung der Buchstaben: ein Wert je Bildpunkt
fn cover(words: &str, s: &Value, px: f32, w: u32, pad: u32) -> (u32, Vec<u8>) {
    let mut f = fonts().lock().unwrap();
    let (sys, cache) = &mut *f;
    let mut b = Buffer::new(sys, Metrics::new(px, px * s["line"].as_f64().unwrap_or(1.2).clamp(0.5, 4.0) as f32));
    b.set_size(Some((w - 2 * pad) as f32), None);
    let family = s["font"].as_str().filter(|f| !f.is_empty()).map(Family::Name).unwrap_or(Family::SansSerif);
    let mut a = Attrs::new().family(family);
    if s["bold"] == true {
        a = a.weight(Weight::BOLD);
    }
    if s["italic"] == true {
        a = a.style(Style::Italic);
    }
    let align = match s["align"].as_str() {
        Some("left") => Align::Left,
        Some("right") => Align::Right,
        _ => Align::Center,
    };
    b.set_text(words, &a, Shaping::Advanced, Some(align));
    b.shape_until_scroll(sys, false);
    let bottom = b.layout_runs().map(|r| r.line_top + r.line_height).fold(px, f32::max);
    let h = (bottom.ceil() as u32 + 2 * pad).min(16384);
    let mut m = vec![0u8; (w * h) as usize];
    b.draw(sys, cache, Color::rgb(255, 255, 255), |x, y, cw, ch, c| {
        for yy in y..y + ch as i32 {
            for xx in x..x + cw as i32 {
                let (xx, yy) = (xx + pad as i32, yy + pad as i32);
                if xx >= 0 && yy >= 0 && xx < w as i32 && yy < h as i32 {
                    let p = &mut m[(yy as u32 * w + xx as u32) as usize];
                    *p = (*p).max(c.a());
                }
            }
        }
    });
    (h, m)
}

/// Mittelwert über ein Fenster, waagerecht und senkrecht (dreimal ergibt fast eine Gaußglocke)
fn blur(m: &mut Vec<u8>, w: usize, h: usize, r: usize) {
    for _ in 0..3 {
        for (len, count, step, line) in [(w, h, 1, w), (h, w, w, 1)] {
            let src = m.clone();
            for l in 0..count {
                let at = |i: usize| src[l * line + i * step] as u32;
                let mut sum: u32 = (0..r.min(len)).map(at).sum();
                for i in 0..len {
                    if i + r < len {
                        sum += at(i + r);
                    }
                    if i > r {
                        sum -= at(i - r - 1);
                    }
                    m[l * line + i * step] = (sum / (2 * r as u32 + 1)).min(255) as u8;
                }
            }
        }
    }
}

/// Umriss: Deckung um `r` Bildpunkte verbreitern, mit weichem Rand
fn grow(m: &[u8], w: usize, h: usize, r: f32) -> Vec<u8> {
    let k = r.ceil() as i32;
    // erst waagerecht den größten Wert je Abstand, dann senkrecht im Kreis – statt für jeden Punkt den ganzen Kreis
    let mut out = vec![0u8; m.len()];
    let ring: Vec<(i32, i32, f32)> = (-k..=k).flat_map(|y| (-k..=k).map(move |x| (x, y, ((x * x + y * y) as f32).sqrt())))
        .filter(|p| p.2 > r - 1.5 && p.2 < r + 1.0).map(|p| (p.0, p.1, (r + 0.5 - p.2).clamp(0.0, 1.0))).collect();
    for y in 0..h as i32 {
        for x in 0..w as i32 {
            let v = m[y as usize * w + x as usize];
            let o = &mut out[y as usize * w + x as usize];
            *o = (*o).max(v);
            // nur Ränder ziehen den Umriss
            let edge = v > 0 && [(1, 0), (-1, 0), (0, 1), (0, -1)].iter().any(|d| {
                let (a, b) = (x + d.0, y + d.1);
                a < 0 || b < 0 || a >= w as i32 || b >= h as i32 || m[b as usize * w + a as usize] < 255
            });
            if edge {
                for (dx, dy, c) in &ring {
                    let (a, b) = (x + dx, y + dy);
                    if a >= 0 && b >= 0 && a < w as i32 && b < h as i32 {
                        let p = &mut out[b as usize * w + a as usize];
                        *p = (*p).max((v as f32 * c) as u8);
                    }
                }
            }
        }
    }
    // dicke Umrisse: was zwischen Rand und Ring liegt, füllen
    if r > 2.0 {
        let inner = grow(m, w, h, r - 1.5);
        for (o, i) in out.iter_mut().zip(inner) {
            *o = (*o).max(i);
        }
    }
    out
}

/// `style`: font, size (Teil der Leinwandhöhe, 0.1), width (Teil der Breite, 0.9), color, align, bold, italic, line, back (Farbe
/// des Kastens), outline (Teil der Schriftgröße) mit outlineColor, shadow (Stärke 0…1)
pub fn draw(words: &str, s: &Value, stage: (u32, u32), max: u32) -> Rgba {
    let n = |k: &str, d: f64, lo: f64, hi: f64| s[k].as_f64().unwrap_or(d).clamp(lo, hi) as f32;
    let px = (n("size", 0.1, 0.005, 2.0) * stage.1 as f32).max(4.0);
    let line = n("outline", 0.0, 0.0, 0.3) * px;
    let shadow = n("shadow", 0.0, 0.0, 1.0);
    let pad = (line + shadow * px * 0.3 + px * 0.2).ceil() as u32;
    let w = ((n("width", 0.9, 0.02, 1.0) * stage.0 as f32) as u32 + 2 * pad).min(max);
    let (h, m) = cover(words, s, px, w, pad);
    let h = h.min(max);
    let (wu, hu) = (w as usize, h as usize);
    let m = &m[..wu * hu];
    let mut d = vec![0u8; wu * hu * 4];
    if let Some(c) = s["back"].as_str().filter(|b| !b.is_empty()) {
        let c = color(c, [0, 0, 0, 0]);
        d.chunks_exact_mut(4).for_each(|p| p.copy_from_slice(&c));
    }
    let mut put = |m: &[u8], c: [u8; 4], dx: usize, k: f32| {
        for y in dx..hu {
            for x in dx..wu {
                let v = m[(y - dx) * wu + x - dx];
                if v > 0 {
                    blend(&mut d[(y * wu + x) * 4..][..4], c, v as f32 / 255.0 * k);
                }
            }
        }
    };
    let fat = (line > 0.0).then(|| grow(m, wu, hu, line));
    if shadow > 0.0 {
        let mut b = fat.clone().unwrap_or_else(|| m.to_vec());
        blur(&mut b, wu, hu, ((px * 0.03) as usize).max(1));
        put(&b, [0, 0, 0, 255], (px * 0.05) as usize, shadow);
    }
    if let Some(f) = &fat {
        put(f, color(s["outlineColor"].as_str().unwrap_or(""), [0, 0, 0, 255]), 0, 1.0);
    }
    put(m, color(s["color"].as_str().unwrap_or(""), [255, 255, 255, 255]), 0, 1.0);
    Rgba { w, h, data: d }
}

/// Testbild einer Leinwand: Gitter, Rahmen, Kreise, Graustufen und die Namen der Ausgänge in ihrem Ausschnitt
pub fn pattern(w: u32, h: u32, name: &str, outs: &[(String, [f64; 4])]) -> Rgba {
    let (wu, hu) = (w as usize, h as usize);
    let mut d = vec![0u8; wu * hu * 4];
    let cell = h as f32 / 9.0;
    let (cx, cy) = (w as f32 / 2.0, h as f32 / 2.0);
    let thin = (h as f32 / 540.0).max(1.0);
    for y in 0..hu {
        for x in 0..wu {
            let (fx, fy) = (x as f32 + 0.5, y as f32 + 0.5);
            let near = |v: f32, c: f32| ((v - c) / cell - ((v - c) / cell).round()).abs() * cell;
            let r = ((fx - cx).powi(2) + (fy - cy).powi(2)).sqrt();
            let rim = fx.min(fy).min(w as f32 - fx).min(h as f32 - fy);
            let mut c = [16u8, 20, 28];
            if near(fx, cx) < thin * 0.6 || near(fy, cy) < thin * 0.6 {
                c = [110, 120, 135];
            }
            if (fx - cx).abs() < thin || (fy - cy).abs() < thin || (r - h as f32 * 0.45).abs() < thin {
                c = [255, 255, 255];
            }
            if fy > h as f32 * 0.86 && fy < h as f32 * 0.93 && (fx - cx).abs() < w as f32 * 0.3 {
                let k = (((fx - cx) / (w as f32 * 0.6) + 0.5) * 11.0).floor() / 10.0;
                c = [(k * 255.0).clamp(0.0, 255.0) as u8; 3];
            }
            if rim < thin * 2.0 {
                c = [255, 60, 60];
            }
            d[(y * wu + x) * 4..][..4].copy_from_slice(&[c[0], c[1], c[2], 255]);
        }
    }
    let mut stamp = |t: &str, x: f64, y: f64, size: f64| {
        let i = draw(t, &serde_json::json!({"size": size, "width": 0.4, "bold": true}), (w, h), w.min(8192));
        let (ox, oy) = ((x * w as f64) as i64 - i.w as i64 / 2, (y * h as f64) as i64 - i.h as i64 / 2);
        for yy in 0..i.h as i64 {
            for xx in 0..i.w as i64 {
                let (a, b) = (xx + ox, yy + oy);
                let p = &i.data[((yy * i.w as i64 + xx) * 4) as usize..][..4];
                if a >= 0 && b >= 0 && a < w as i64 && b < h as i64 && p[3] > 0 {
                    blend(&mut d[((b * w as i64 + a) * 4) as usize..][..4], [p[0], p[1], p[2], 255], p[3] as f32 / 255.0);
                }
            }
        }
    };
    stamp(&format!("{name}\n{w} × {h}"), 0.5, 0.2, 0.05);
    for (n, r) in outs {
        stamp(n, r[0] + r[2] / 2.0, r[1] + r[3] * 0.62, 0.08 * r[3].min(1.0));
    }
    Rgba { w, h, data: d }
}

#[cfg(test)]
mod tests {
    use super::*;
    use serde_json::json;

    #[test]
    fn text_mit_kasten_und_umriss() {
        assert_eq!((color("#ff8000", [0; 4]), color("#01020304", [0; 4]), color("rot", [9; 4])), ([255, 128, 0, 255], [1, 2, 3, 4], [9; 4]));
        let i = draw("Pause – 20 Minuten", &json!({"size": 0.1, "color": "#ff0000", "back": "#0000ff"}), (1280, 720), 8192);
        assert!(i.w > 1100 && i.h > 72 && i.h < 160, "{} × {}", i.w, i.h);
        assert_eq!(&i.data[..4], &[0, 0, 255, 255]);
        assert!(i.data.chunks(4).any(|p| p == [255, 0, 0, 255]), "Buchstaben sind da");
        let plain = draw("O", &json!({}), (640, 360), 8192);
        let fat = draw("O", &json!({"outline": 0.1, "shadow": 0.5}), (640, 360), 8192);
        let ink = |i: &Rgba| i.data.chunks(4).filter(|p| p[3] > 128).count();
        assert!(ink(&fat) > ink(&plain) * 3 / 2, "{} {}", ink(&fat), ink(&plain));
        assert!(fat.data.chunks(4).any(|p| p == [0, 0, 0, 255]) && fat.data.chunks(4).any(|p| p == [255, 255, 255, 255]));
    }

    #[test]
    fn testbild() {
        let i = pattern(960, 540, "Leinwand", &[("Links".into(), [0.0, 0.0, 0.5, 1.0])]);
        assert_eq!(&i.data[..3], &[255, 60, 60]);
        assert_eq!(i.data.len(), 960 * 540 * 4);
    }
}
