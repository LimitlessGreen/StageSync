// Die Leinwand auf einen Ausgang bringen: Ausschnitt, Verzerren, Überlappung, Masken, Helligkeit.
struct U {
    // Ausschnitt der Leinwand: x, y, Breite, Höhe
    src: vec4f,
    // Überlappung links, oben, rechts, unten (Teile des Ausschnitts)
    edge: vec4f,
    // Gamma der Überlappung, Helligkeit, Gamma, Ausgabe erwartet lineare Werte
    adj: vec4f,
}
@group(0) @binding(0) var<uniform> u: U;
@group(0) @binding(1) var smp: sampler;
@group(0) @binding(2) var stage: texture_2d<f32>;
@group(0) @binding(3) var mask: texture_2d<f32>;

struct V {
    @builtin(position) pos: vec4f,
    @location(0) uv: vec2f,
    @location(1) at: vec2f,
}

@vertex fn vs(@location(0) pos: vec2f, @location(1) uv: vec2f) -> V {
    return V(vec4f(pos.x * 2. - 1., 1. - pos.y * 2., 0., 1.), uv, pos);
}

// Anteil am Licht 0…1; zwei gegenläufige Rampen ergeben zusammen immer 1
fn ramp(x: f32, w: f32) -> f32 {
    if w <= 0. { return 1.; }
    let t = clamp(x / w, 0., 1.);
    return select(1. - 2. * (1. - t) * (1. - t), 2. * t * t, t < .5);
}

@fragment fn fs(v: V) -> @location(0) vec4f {
    var c = textureSample(stage, smp, u.src.xy + v.uv * u.src.zw).rgb;
    let light = ramp(v.uv.x, u.edge.x) * ramp(v.uv.y, u.edge.y) * ramp(1. - v.uv.x, u.edge.z) * ramp(1. - v.uv.y, u.edge.w);
    c *= pow(light, 1. / u.adj.x) * u.adj.y * textureSample(mask, smp, v.at).r;
    c = pow(clamp(c, vec3f(0.), vec3f(1.)), vec3f(1. / u.adj.z));
    if u.adj.w > .5 {
        c = select(pow((c + .055) / 1.055, vec3f(2.4)), c / 12.92, c <= vec3f(.04045));
    } else {
        // feines Rauschen gegen Stufen in dunklen Blenden
        let n = fract(52.9829189 * fract(dot(v.pos.xy, vec2f(.06711056, .00583715)))) - .5;
        c += n / 255. * step(vec3f(.0005), c) * step(c, vec3f(.9995));
    }
    return vec4f(c, 1.);
}
