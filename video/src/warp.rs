//! Geometrie der Ausgänge: Trapezausgleich und Verzerren als Dreiecksnetz, Masken als weiches Graubild.

use serde_json::Value;

#[repr(C)]
#[derive(Clone, Copy, Debug, PartialEq, bytemuck::Pod, bytemuck::Zeroable)]
pub struct Vertex {
    /// Ort auf dem Ausgang, 0…1
    pub pos: [f32; 2],
    /// Stelle im Ausschnitt der Leinwand, 0…1
    pub uv: [f32; 2],
}

type P = (f64, f64);

/// Perspektive des Einheitsquadrats auf vier Ecken (links oben, rechts oben, links unten, rechts unten).
/// None, wenn das Viereck eingeknickt ist.
pub fn perspective(c: &[P]) -> Option<impl Fn(f64, f64) -> P> {
    let (p0, p1, p3, p2) = (c[0], c[1], c[2], c[3]);
    let cross = |a: P, b: P, c: P| (b.0 - a.0) * (c.1 - a.1) - (b.1 - a.1) * (c.0 - a.0);
    let s = [cross(p0, p1, p2), cross(p1, p2, p3), cross(p2, p3, p0), cross(p3, p0, p1)];
    if !(s.iter().all(|x| *x > 1e-9) || s.iter().all(|x| *x < -1e-9)) {
        return None;
    }
    let (dx1, dx2, dx3) = (p1.0 - p2.0, p3.0 - p2.0, p0.0 - p1.0 + p2.0 - p3.0);
    let (dy1, dy2, dy3) = (p1.1 - p2.1, p3.1 - p2.1, p0.1 - p1.1 + p2.1 - p3.1);
    let den = dx1 * dy2 - dx2 * dy1;
    let g = (dx3 * dy2 - dx2 * dy3) / den;
    let h = (dx1 * dy3 - dx3 * dy1) / den;
    let (a, b, d, e) = (p1.0 - p0.0 + g * p1.0, p3.0 - p0.0 + h * p3.0, p1.1 - p0.1 + g * p1.1, p3.1 - p0.1 + h * p3.1);
    Some(move |u: f64, v: f64| {
        let w = g * u + h * v + 1.0;
        ((a * u + b * v + p0.0) / w, (d * u + e * v + p0.1) / w)
    })
}

/// Catmull-Rom durch die Stützpunkte; an den Rändern geradlinig fortgesetzt
fn spline(p: &[P], t: f64) -> P {
    let n = p.len() as i64;
    let at = |i: i64| -> P {
        if i < 0 {
            (2.0 * p[0].0 - p[1].0, 2.0 * p[0].1 - p[1].1)
        } else if i >= n {
            let (a, b) = (p[n as usize - 1], p[n as usize - 2]);
            (2.0 * a.0 - b.0, 2.0 * a.1 - b.1)
        } else {
            p[i as usize]
        }
    };
    let x = (t * (n - 1) as f64).clamp(0.0, (n - 1) as f64);
    let i = (x.floor() as i64).min(n - 2);
    let f = x - i as f64;
    let (a, b, c, d) = (at(i - 1), at(i), at(i + 1), at(i + 2));
    let k = |a: f64, b: f64, c: f64, d: f64| {
        0.5 * (2.0 * b + (c - a) * f + (2.0 * a - 5.0 * b + 4.0 * c - d) * f * f + (3.0 * b - a - 3.0 * c + d) * f * f * f)
    };
    (k(a.0, b.0, c.0, d.0), k(a.1, b.1, c.1, d.1))
}

/// Dreiecksnetz eines Ausgangs aus seinen Angaben (`grid`, `cols`, `rows`, `turn`, `flip`)
pub fn mesh(o: &Value) -> (Vec<Vertex>, Vec<u32>) {
    let (cols, rows) = (o["cols"].as_u64().unwrap_or(2).max(2) as usize, o["rows"].as_u64().unwrap_or(2).max(2) as usize);
    let mut grid: Vec<P> = o["grid"].as_array().into_iter().flatten().filter_map(|p| Some((p[0].as_f64()?, p[1].as_f64()?))).collect();
    if grid.len() != cols * rows {
        grid = (0..cols * rows).map(|k| ((k % cols) as f64 / (cols - 1) as f64, (k / cols) as f64 / (rows - 1) as f64)).collect();
    }
    let flat = cols == 2 && rows == 2;
    let persp = if flat { perspective(&grid) } else { None };
    let at = |u: f64, v: f64| -> P {
        if let Some(p) = &persp {
            return p(u, v);
        }
        let col: Vec<P> = (0..rows).map(|r| spline(&grid[r * cols..(r + 1) * cols], u)).collect();
        spline(&col, v)
    };
    let (nx, ny) = if flat { (48, 48) } else { ((cols - 1) * 16, (rows - 1) * 16) };
    let (turn, flip) = (o["turn"].as_i64().unwrap_or(0), o["flip"] == true);
    let mut v = Vec::with_capacity((nx + 1) * (ny + 1));
    for y in 0..=ny {
        for x in 0..=nx {
            let (a, b) = (x as f64 / nx as f64, y as f64 / ny as f64);
            let p = at(a, b);
            let a = if flip { 1.0 - a } else { a };
            // Bild um `turn` Grad im Uhrzeigersinn gedreht
            let (s, t) = match turn {
                90 => (b, 1.0 - a),
                180 => (1.0 - a, 1.0 - b),
                270 => (1.0 - b, a),
                _ => (a, b),
            };
            v.push(Vertex { pos: [p.0 as f32, p.1 as f32], uv: [s as f32, t as f32] });
        }
    }
    let row = (nx + 1) as u32;
    let idx = (0..ny as u32).flat_map(|y| (0..nx as u32).flat_map(move |x| {
        let i = y * row + x;
        [i, i + 1, i + row, i + 1, i + row + 1, i + row]
    })).collect();
    (v, idx)
}

/// Masken eines Ausgangs: 255 = zu sehen. `keep`: nur das Innere bleibt. `soft`: Breite des Übergangs in Teilen der Höhe.
pub fn mask(o: &Value, w: usize, h: usize) -> Vec<u8> {
    let ratio = w as f64 / h as f64;
    let mut out = vec![255u8; w * h];
    for m in o["masks"].as_array().into_iter().flatten() {
        // Rechnung in Höhen, damit der Übergang rundum gleich breit ist
        let p: Vec<P> = m["pts"].as_array().into_iter().flatten().filter_map(|p| Some((p[0].as_f64()? * ratio, p[1].as_f64()?))).collect();
        if p.len() < 3 {
            continue;
        }
        let soft = m["soft"].as_f64().unwrap_or(0.0).max(1.0 / h as f64);
        let keep = m["keep"] == true;
        for y in 0..h {
            let fy = (y as f64 + 0.5) / h as f64;
            for x in 0..w {
                let fx = (x as f64 + 0.5) / h as f64;
                let (mut inside, mut dist) = (false, f64::MAX);
                for i in 0..p.len() {
                    let (a, b) = (p[i], p[(i + 1) % p.len()]);
                    if (a.1 > fy) != (b.1 > fy) && fx < (b.0 - a.0) * (fy - a.1) / (b.1 - a.1) + a.0 {
                        inside = !inside;
                    }
                    let (dx, dy) = (b.0 - a.0, b.1 - a.1);
                    let k = (((fx - a.0) * dx + (fy - a.1) * dy) / (dx * dx + dy * dy).max(1e-12)).clamp(0.0, 1.0);
                    dist = dist.min((fx - a.0 - k * dx).powi(2) + (fy - a.1 - k * dy).powi(2));
                }
                let d = dist.sqrt() * if inside { 1.0 } else { -1.0 };
                let k = (d / soft + 0.5).clamp(0.0, 1.0);
                let see = if keep { k } else { 1.0 - k };
                let o = &mut out[y * w + x];
                *o = (*o as f64 * see).round() as u8;
            }
        }
    }
    out
}

#[cfg(test)]
mod tests {
    use super::*;
    use serde_json::json;

    fn close(a: P, b: P) -> bool {
        (a.0 - b.0).abs() < 1e-9 && (a.1 - b.1).abs() < 1e-9
    }

    #[test]
    fn trapez() {
        let c = [(0.1, 0.0), (0.9, 0.1), (0.0, 1.0), (1.0, 0.9)];
        let f = perspective(&c).unwrap();
        assert!(close(f(0.0, 0.0), c[0]) && close(f(1.0, 0.0), c[1]) && close(f(0.0, 1.0), c[2]) && close(f(1.0, 1.0), c[3]));
        // Geraden bleiben gerade: die Diagonalen schneiden sich in der Bildmitte
        let m = f(0.5, 0.5);
        let on = |a: P, b: P| ((b.0 - a.0) * (m.1 - a.1) - (b.1 - a.1) * (m.0 - a.0)).abs() < 1e-9;
        assert!(on(c[0], c[3]) && on(c[1], c[2]));
        assert!(perspective(&[(0.0, 0.0), (1.0, 0.0), (0.0, 1.0), (0.2, 0.2)]).is_none(), "eingeknickt");
    }

    #[test]
    fn netz_geht_durch_die_punkte() {
        let (v, i) = mesh(&json!({}));
        assert_eq!((v.len(), i.len()), (49 * 49, 48 * 48 * 6));
        assert!(v.iter().all(|p| (p.pos[0] - p.uv[0]).abs() < 1e-6 && (p.pos[1] - p.uv[1]).abs() < 1e-6));
        let (v, _) = mesh(&json!({"cols": 3, "rows": 2, "grid": [[0, 0], [0.5, 0.2], [1, 0], [0, 1], [0.5, 0.8], [1, 1]], "turn": 90}));
        let mid = v[16];
        assert!((mid.pos[0] - 0.5).abs() < 1e-6 && (mid.pos[1] - 0.2).abs() < 1e-6);
        assert_eq!(v[0].uv, [0.0, 1.0], "im Uhrzeigersinn: links oben steht jetzt die linke untere Ecke");
    }

    #[test]
    fn masken() {
        let box_ = json!([[0.25, 0.25], [0.75, 0.25], [0.75, 0.75], [0.25, 0.75]]);
        let m = mask(&json!({"masks": [{"pts": box_, "keep": true}]}), 160, 90);
        assert_eq!((m[0], m[45 * 160 + 80]), (0, 255));
        let m = mask(&json!({"masks": [{"pts": box_, "soft": 0.2}]}), 160, 90);
        assert_eq!((m[0], m[45 * 160 + 80]), (255, 0));
        let edge = m[45 * 160 + 40] as i32;
        assert!((edge - 127).abs() < 12, "Übergang liegt auf der Linie: {edge}");
    }
}
