// Eine Ebene auf die Leinwand zeichnen. Gerechnet wird mit den Helligkeitswerten des Films (nicht linear), wie es
// Mischpulte und Schnittprogramme tun. Ergebnis: Farbe mal Deckkraft.
struct U {
    // Rechteck −½…½ → Bildschirm: x' = dot(mx.xy, p) + mx.z
    mx: vec4f,
    my: vec4f,
    // Ausschnitt der Quelle: links, oben, rechts, unten
    crop: vec4f,
    // Deckkraft, Helligkeit, Kontrast, Sättigung
    col: vec4f,
    // Farbdrehung (rad), Art 0 = RGBA | 1 = YUV | 2 = YUV + A | 3 = Farbe, Matrix 601/709/2020, voller Wertebereich
    kind: vec4f,
    fill: vec4f,
}
@group(0) @binding(0) var<uniform> u: U;
@group(0) @binding(1) var smp: sampler;
@group(0) @binding(2) var t0: texture_2d<f32>;
@group(0) @binding(3) var t1: texture_2d<f32>;
@group(0) @binding(4) var t2: texture_2d<f32>;
@group(0) @binding(5) var t3: texture_2d<f32>;

struct V {
    @builtin(position) pos: vec4f,
    @location(0) uv: vec2f,
}

@vertex fn vs(@builtin(vertex_index) i: u32) -> V {
    let q = array(vec2f(0., 0.), vec2f(1., 0.), vec2f(0., 1.), vec2f(1., 0.), vec2f(1., 1.), vec2f(0., 1.))[i];
    let p = vec3f(q - .5, 1.);
    return V(vec4f(dot(u.mx.xyz, p), dot(u.my.xyz, p), 0., 1.), q);
}

fn yuv(y: f32, cb: f32, cr: f32) -> vec3f {
    var kr = .299; var kb = .114;
    if u.kind.z > 2000. { kr = .2627; kb = .0593; } else if u.kind.z > 700. { kr = .2126; kb = .0722; }
    var l = y; var b = cb - 128. / 255.; var r = cr - 128. / 255.;
    if u.kind.w < .5 {
        l = (y - 16. / 255.) * 255. / 219.;
        b *= 255. / 224.;
        r *= 255. / 224.;
    }
    let red = l + 2. * (1. - kr) * r;
    let blue = l + 2. * (1. - kb) * b;
    return vec3f(red, (l - kr * red - kb * blue) / (1. - kr - kb), blue);
}

@fragment fn fs(v: V) -> @location(0) vec4f {
    let d = fwidth(v.uv);
    let at = mix(u.crop.xy, u.crop.zw, v.uv);
    let s0 = textureSample(t0, smp, at);
    let s1 = textureSample(t1, smp, at).r;
    let s2 = textureSample(t2, smp, at).r;
    let s3 = textureSample(t3, smp, at).r;
    var c = s0;
    if u.kind.y > 2.5 {
        c = u.fill;
    } else if u.kind.y > .5 {
        c = vec4f(yuv(s0.r, s1, s2), select(1., s3, u.kind.y > 1.5));
    }
    var rgb = clamp(c.rgb, vec3f(0.), vec3f(1.));
    rgb = (rgb - .5) * u.col.z + .5;
    rgb *= u.col.y;
    let luma = dot(rgb, vec3f(.2126, .7152, .0722));
    rgb = mix(vec3f(luma), rgb, u.col.w);
    if u.kind.x != 0. {
        // Drehung um die Grauachse
        let k = vec3f(.57735);
        rgb = rgb * cos(u.kind.x) + cross(k, rgb) * sin(u.kind.x) + k * dot(k, rgb) * (1. - cos(u.kind.x));
    }
    // weiche Kante von einem Bildpunkt, damit gedrehte Bilder keine Treppen haben
    let e = min(v.uv, 1. - v.uv) / max(d, vec2f(1e-6)) + .5;
    let a = c.a * u.col.x * clamp(min(e.x, e.y), 0., 1.);
    return vec4f(clamp(rgb, vec3f(0.), vec3f(1.)) * a, a);
}
