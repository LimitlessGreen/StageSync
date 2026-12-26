// Bühnenansicht: Gelände von oben. Objekte ziehen, Bewegungen (Pfad, Kreis, Fläche) direkt bearbeiten,
// im Einrichten-Modus Zonen, Lautsprecher und Hörbezugspunkt verschieben.
import { S, $, on, emit, send, select, objColor, objPath, clamp } from './core.js';
import { G, node, driver, commit, setBusy, shiftMotion, linkInto } from './graphdoc.js';

const svg = $('#map'), NS = 'http://www.w3.org/2000/svg';
export const view = {cx: 0, cy: 18, span: 70};
let dirty = true, drag = null, lastPathClick = 0;
export const redraw = () => { dirty = true; };
on('objs meters sel graph layout setup spk loco meta draft', redraw);
new ResizeObserver(redraw).observe(svg);

const geom = () => { const r = svg.getBoundingClientRect(); return {w: r.width, h: r.height, s: Math.min(r.width, r.height) / view.span, l: r.left, t: r.top}; };
const toPx = (x, y, g) => [g.w / 2 + (x - view.cx) * g.s, g.h / 2 + (y - view.cy) * g.s];
const toM = (px, py, g) => [view.cx + (px - g.w / 2) / g.s, view.cy + (py - g.h / 2) / g.s];
export const viewCenter = () => [view.cx, view.cy];
function el(tag, attrs, parent, text) {
  const e = document.createElementNS(NS, tag);
  for (const k in attrs) e.setAttribute(k, attrs[k]);
  if (text !== undefined) e.textContent = text;
  (parent || svg).appendChild(e); return e;
}
const r1 = v => +v.toFixed(1), r2 = v => +v.toFixed(2);
const layout = () => (S.setup && S.draft) || S.layout || {zones: [], speakers: [], listener: [0, 24]};

export function fit() {
  const zs = layout().zones || [], a = zs.find(z => z.kind === 'area') || zs[0];
  if (!a) { view.cx = 0; view.cy = 18; view.span = 70; }
  else { view.cx = a.x + a.w / 2; view.cy = a.y + a.h / 2; view.span = Math.max(a.w, a.h) * 1.18; }
  redraw();
}
export function zoom(span) { view.span = span; const l = layout().listener || [0, 0]; view.cx = 0; view.cy = span > 100 ? l[1] : view.cy; redraw(); }

// ---------- Ziehen (allgemein): move(x, y) in Metern, end()
function startDrag(e, d) {
  e.stopPropagation(); e.preventDefault();
  svg.setPointerCapture(e.pointerId); drag = d; drag.moved = false;
}
svg.onpointerdown = e => {
  if (e.button !== 0) return;
  svg.setPointerCapture(e.pointerId);
  drag = {pan: true, px: e.clientX, py: e.clientY, cx: view.cx, cy: view.cy};
};
svg.onpointermove = e => {
  if (!drag) return;
  const g = geom();
  if (drag.pan) {
    if (Math.abs(e.clientX - drag.px) + Math.abs(e.clientY - drag.py) > 3) drag.moved = true;
    view.cx = drag.cx - (e.clientX - drag.px) / g.s; view.cy = drag.cy - (e.clientY - drag.py) / g.s;
  } else {
    drag.moved = true;
    const [x, y] = toM(e.clientX - g.l, e.clientY - g.t, g);
    drag.move(x, y, e);
  }
  redraw();
};
svg.onpointerup = svg.onpointercancel = () => {
  if (!drag) return;
  if (drag.pan && !drag.moved && !S.setup) select(null);       // Klick ins Leere = Auswahl aufheben
  if (drag.end) drag.end();
  drag = null; redraw();
};
svg.onwheel = e => {
  e.preventDefault();
  const g = geom(), [mx, my] = toM(e.clientX - g.l, e.clientY - g.t, g), f = Math.exp(e.deltaY * 0.0015);
  const span = clamp(view.span * f, 8, 5000), k = span / view.span;
  view.cx = mx + (view.cx - mx) * k; view.cy = my + (view.cy - my) * k; view.span = span;   // auf den Mauszeiger zoomen
  redraw();
};
svg.oncontextmenu = e => e.preventDefault();

// Klang aus der Bibliothek auf die Karte fallen lassen
svg.addEventListener('dragover', e => { if (e.dataTransfer.types.includes('text/sc80-src')) { e.preventDefault(); e.dataTransfer.dropEffect = 'copy'; } });
svg.addEventListener('drop', e => {
  const def = e.dataTransfer.getData('text/sc80-src'); if (!def) return;
  e.preventDefault(); e.stopPropagation();
  const g = geom(), [x, y] = toM(e.clientX - g.l, e.clientY - g.t, g);
  send('/add', def, r1(x), r1(y), 0);
});

// ---------- Objekt ziehen
let lastSend = 0;
function dragObj(e, o) {
  select({kind: 'obj', id: o.id});
  const drv = o.kind !== 'mic' ? driver(o.id, 'pos') : null;
  let px = o.x, py = o.y;
  if (drv) {                                    // getriebenes Objekt: die ganze Bewegung verschieben
    setBusy(true);
    startDrag(e, {
      move(x, y) { if (shiftMotion(drv, x - px, y - py)) { px = x; py = y; commit(); } },
      end() { setBusy(false); commit(true); }
    });
    return;
  }
  o.hold = true;
  startDrag(e, {
    ghost: null,
    move(x, y) {
      if (S.glide > 0) { this.ghost = [x, y]; return; }
      o.x = x; o.y = y;
      const now = performance.now();
      if (now - lastSend > 33) { lastSend = now; send(objPath(o) + '/pos', r2(x), r2(y)); }
    },
    end() {
      if (this.ghost) send(objPath(o) + '/move', r2(this.ghost[0]), r2(this.ghost[1]), S.glide);
      else if (this.moved) send(objPath(o) + '/pos', r2(o.x), r2(o.y));
      setTimeout(() => { o.hold = false; }, 250);
    }
  });
}

// ---------- Bewegungs-Griffe (Pfad, Kreis, Fläche) für den gewählten Knoten / das gewählte Objekt
function gizmoNode() {
  if (!S.sel) return null;
  if (S.sel.kind === 'node') return node(S.sel.id);
  if (S.sel.kind === 'obj') return driver(S.sel.id, 'pos');
  return null;
}
function handle(px, py, col, d, title, shape) {
  const a = {fill: '#101011', stroke: col, 'stroke-width': 2, style: 'cursor:move'};
  const hEl = shape === 'sq' ? el('rect', {x: px - 5, y: py - 5, width: 10, height: 10, ...a}) : el('circle', {cx: px, cy: py, r: 5.5, ...a});
  if (title) el('title', {}, hEl, title);
  hEl.onpointerdown = e => { if (e.button !== 0) return; setBusy(true); startDrag(e, {move: d, end() { setBusy(false); commit(true); }}); };
  return hEl;
}
function catmull(pts, closed) {      // Vorschau der weichen Kurve
  const n = pts.length, at = i => closed ? pts[(i + n) % n] : pts[clamp(i, 0, n - 1)], out = [];
  const segs = closed ? n : n - 1;
  for (let i = 0; i < segs; i++) {
    const [p0, p1, p2, p3] = [at(i - 1), at(i), at(i + 1), at(i + 2)];
    for (let k = 0; k < 12; k++) {
      const t = k / 12, t2 = t * t, t3 = t2 * t;
      out.push([0, 1].map(d => 0.5 * (2 * p1[d] + (p2[d] - p0[d]) * t + (2 * p0[d] - 5 * p1[d] + 4 * p2[d] - p3[d]) * t2 + (p3[d] - p0[d] + 3 * (p1[d] - p2[d])) * t3)));
    }
  }
  out.push(closed ? pts[0] : pts[n - 1]);
  return out;
}
function drawGizmo(n, g) {
  const col = '#3ddc84', p = n.p, line = {fill: 'none', stroke: col, 'stroke-width': 1.5, 'stroke-dasharray': '5 4', 'pointer-events': 'none'};
  const centerFree = !linkInto(n.id, 'center');
  if (n.type === 'path') {
    const pts = p.pts || []; if (pts.length < 1) return;
    const closed = !!p.closed, show = (p.smooth !== false && pts.length > 2) ? catmull(pts, closed) : (closed ? [...pts, pts[0]] : pts);
    const d = show.map(([x, y], i) => (i ? 'L' : 'M') + toPx(x, y, g).map(v => v.toFixed(1)).join(' ')).join('');
    el('path', {d, ...line});
    const hit = el('path', {d, fill: 'none', stroke: 'transparent', 'stroke-width': 12, style: 'cursor:copy'});   // Doppelklick: Punkt einfügen
    el('title', {}, hit, 'Doppelklick: Punkt einfügen');
    hit.onpointerdown = e => {          // Doppelklick selbst erkennen (die Karte wird laufend neu gezeichnet)
      e.stopPropagation(); const now = performance.now(); if (now - lastPathClick > 400) { lastPathClick = now; return; }
      lastPathClick = 0;
      const [x, y] = toM(e.clientX - g.l, e.clientY - g.t, g);
      let best = 0, bd = 1e9;
      const segs = closed ? pts.length : pts.length - 1;
      for (let i = 0; i < segs; i++) {
        const a = pts[i], b = pts[(i + 1) % pts.length], vx = b[0] - a[0], vy = b[1] - a[1];
        const t = clamp(((x - a[0]) * vx + (y - a[1]) * vy) / (vx * vx + vy * vy || 1), 0, 1);
        const dd = Math.hypot(x - a[0] - vx * t, y - a[1] - vy * t);
        if (dd < bd) { bd = dd; best = i + 1; }
      }
      pts.splice(best, 0, [r1(x), r1(y)]); commit();
    };
    pts.forEach((pt, i) => {
      const [px, py] = toPx(pt[0], pt[1], g);
      const hd = handle(px, py, col, (x, y) => { pt[0] = r1(x); pt[1] = r1(y); commit(); }, `Punkt ${i + 1} · Rechtsklick: löschen`, i === 0 ? 'sq' : '');
      hd.oncontextmenu = e => { e.preventDefault(); if (pts.length > 2) { pts.splice(i, 1); commit(); } };
    });
    const last = pts[pts.length - 1], [lx, ly] = toPx(last[0], last[1], g);
    const add = el('text', {x: lx + 10, y: ly - 8, fill: col, 'font-size': 15, style: 'cursor:pointer'}, null, '＋');
    el('title', {}, add, 'Punkt anhängen');
    add.onpointerdown = e => { e.stopPropagation(); const prev = pts[pts.length - 2] || [last[0] - 5, last[1]];
      pts.push([r1(last[0] + (last[0] - prev[0]) * 0.6 || 5), r1(last[1] + (last[1] - prev[1]) * 0.6)]); commit(); };
    return;
  }
  const cx = p.cx || 0, cy = p.cy || 0, [px, py] = toPx(cx, cy, g);
  const moveC = (x, y) => { p.cx = r1(x); p.cy = r1(y); commit(); };
  if (n.type === 'orbit') {
    el('ellipse', {cx: px, cy: py, rx: (p.rx || 0) * g.s, ry: (p.ry || 0) * g.s, ...line});
    handle(px + p.rx * g.s, py, col, x => { p.rx = r1(Math.abs(x - p.cx)); commit(); }, 'Radius quer');
    handle(px, py - p.ry * g.s, col, (x, y) => { p.ry = r1(Math.abs(y - p.cy)); commit(); }, 'Radius tief');
  } else if (n.type === 'randpos') {
    const w = (p.w || 0) * g.s, hh = (p.h || 0) * g.s;
    if (p.shape === 'circle') el('ellipse', {cx: px, cy: py, rx: w / 2, ry: hh / 2, ...line, fill: col, 'fill-opacity': 0.06});
    else el('rect', {x: px - w / 2, y: py - hh / 2, width: w, height: hh, ...line, fill: col, 'fill-opacity': 0.06});
    handle(px + w / 2, py + hh / 2, col, (x, y) => { p.w = r1(Math.abs(x - p.cx) * 2); p.h = r1(Math.abs(y - p.cy) * 2); commit(); }, 'Größe der Fläche');
  } else if (n.type === 'wander') {
    el('circle', {cx: px, cy: py, r: (p.radius || 0) * g.s, ...line, fill: col, 'fill-opacity': 0.06});
    handle(px + p.radius * g.s, py, col, x => { p.radius = r1(Math.abs(x - p.cx)); commit(); }, 'Radius');
  } else return;
  if (centerFree) handle(px, py, col, moveC, 'Mittelpunkt', 'sq');
}

// ---------- Zeichnen
const ZONE = {area: ['#141d17', '#2d4a33', ''], stage: ['#2a2418', '#6b5830', ''], audience: ['none', '#3b6a47', '5 4']};
function draw() {
  const g = geom(), L = layout(); svg.innerHTML = '';
  if (g.w < 10) return;
  // Raster
  const step = [1, 2, 5, 10, 25, 50, 100, 250, 500, 1000].find(st => st * g.s > 46) || 1000;
  const [x0, y0] = toM(0, 0, g), [x1, y1] = toM(g.w, g.h, g);
  for (let x = Math.ceil(x0 / step) * step; x < x1; x += step) { const [px] = toPx(x, 0, g); el('line', {x1: px, y1: 0, x2: px, y2: g.h, stroke: x === 0 ? '#39393b' : '#222223'}); }
  for (let y = Math.ceil(y0 / step) * step; y < y1; y += step) { const [, py] = toPx(0, y, g); el('line', {x1: 0, y1: py, x2: g.w, y2: py, stroke: y === 0 ? '#39393b' : '#222223'}); }
  el('text', {x: g.w - 10, y: 16, 'text-anchor': 'end', fill: '#8a8a88', 'font-size': 10.5}, null, `Raster ${step} m`);

  // Zonen: Gelände, Bühne, Publikum
  const order = {area: 0, audience: 1, stage: 2};
  [...(L.zones || [])].sort((a, b) => order[a.kind] - order[b.kind]).forEach(z => {
    const [a, b] = toPx(z.x, z.y, g), st = ZONE[z.kind], sel = S.setup && S.sel && S.sel.kind === 'zone' && S.sel.id === z.id;
    const r = el('rect', {x: a, y: b, width: z.w * g.s, height: z.h * g.s, fill: st[0], stroke: sel ? '#5cb0ff' : st[1], 'stroke-width': sel ? 2 : 1, 'stroke-dasharray': st[2],
      'pointer-events': S.setup ? 'all' : 'none', style: S.setup ? 'cursor:move' : ''});
    el('text', {x: a + 5, y: b + 14, fill: st[1], 'font-size': 11, 'pointer-events': 'none'}, null, z.name || z.kind);
    if (!S.setup) return;
    r.onpointerdown = e => {
      if (e.button !== 0) return;
      select({kind: 'zone', id: z.id});
      let ox = null, oy;
      startDrag(e, {move(x, y) { if (ox === null) { ox = x - z.x; oy = y - z.y; } z.x = r1(x - ox); z.y = r1(y - oy); emit('draft'); }});
    };
    if (sel) {   // Eck-Griffe
      [[0, 0], [1, 0], [0, 1], [1, 1]].forEach(([i, j]) => {
        const hx = a + i * z.w * g.s, hy = b + j * z.h * g.s;
        const hd = el('rect', {x: hx - 5, y: hy - 5, width: 10, height: 10, fill: '#101011', stroke: '#5cb0ff', 'stroke-width': 2, style: 'cursor:nwse-resize'});
        hd.onpointerdown = e => startDrag(e, {move(x, y) {
          const fx = i ? z.x : z.x + z.w, fy = j ? z.y : z.y + z.h;       // gegenüberliegende Ecke bleibt stehen
          z.x = r1(Math.min(fx, x)); z.y = r1(Math.min(fy, y)); z.w = r1(Math.max(0.5, Math.abs(x - fx))); z.h = r1(Math.max(0.5, Math.abs(y - fy)));
          emit('draft');
        }});
      });
      el('text', {x: a + z.w * g.s / 2, y: b + z.h * g.s + 14, fill: '#5cb0ff', 'font-size': 10.5, 'text-anchor': 'middle'}, null, `${z.w} × ${z.h} m`);
    }
  });

  // Lautsprecher mit Pegel
  const spks = S.setup && S.draft ? S.draft.speakers.map(sp => ({n: sp.name, x: sp.x, y: sp.y, r: sp.role, ref: sp})) : S.speakers;
  spks.forEach((sp, i) => {
    const [px, py] = toPx(sp.x, sp.y, g);
    const lv = S.meters[i] || 0, db = lv > 0 ? 20 * Math.log10(lv) : -99, t = clamp((db + 50) / 50, 0, 1);
    const sel = S.sel && S.sel.kind === 'spk' && S.sel.id === sp.n;
    if (!S.setup) el('circle', {cx: px, cy: py, r: 5 + t * 10, fill: db > -3 ? '#ff6a61' : '#f2cf45', opacity: t * 0.5, 'pointer-events': 'none'});
    const box = el('rect', {x: px - 5.5, y: py - 5.5, width: 11, height: 11, rx: 2, style: 'cursor:' + (S.setup ? 'move' : 'pointer'),
      fill: S.spk.mute[i] ? '#5a2a2a' : S.spk.test[i] ? '#f2cf45' : sp.r === 'sub' ? '#6d7fa8' : '#b0b0ae', stroke: sel ? '#5cb0ff' : '#101011', 'stroke-width': sel ? 2 : 1});
    el('text', {x: px + 9, y: py - 7, fill: sel ? '#5cb0ff' : '#8a8a88', 'font-size': 10, 'pointer-events': 'none'}, null, sp.n + (S.spk.mute[i] ? ' (stumm)' : ''));
    box.onpointerdown = e => {
      if (e.button !== 0) return;
      select({kind: 'spk', id: sp.n});
      if (S.setup && sp.ref) startDrag(e, {move(x, y) { sp.ref.x = r1(x); sp.ref.y = r1(y); emit('draft'); }});
      else e.stopPropagation();
    };
  });

  // Hörbezugspunkt (nur beim Einrichten) und Abhörplatz
  if (S.setup && L.listener) {
    const [px, py] = toPx(L.listener[0], L.listener[1], g), sel = S.sel && S.sel.kind === 'listener';
    const c = el('g', {style: 'cursor:move'});
    el('circle', {cx: px, cy: py, r: 8, fill: 'none', stroke: sel ? '#5cb0ff' : '#f2cf45', 'stroke-width': 2}, c);
    el('path', {d: `M${px - 12} ${py}H${px + 12}M${px} ${py - 12}V${py + 12}`, stroke: sel ? '#5cb0ff' : '#f2cf45'}, c);
    el('text', {x: px + 13, y: py + 4, fill: '#f2cf45', 'font-size': 10.5}, c, 'Hörbezug');
    c.onpointerdown = e => { select({kind: 'listener', id: 0}); startDrag(e, {move(x, y) { L.listener = [r1(x), r1(y)]; emit('draft'); }}); };
  }
  if (S.meta.mx !== undefined) {
    const at = drag && drag.mon ? drag.mon : [S.meta.mx, S.meta.my], [px, py] = toPx(at[0], at[1], g);
    const m = el('text', {x: px, y: py + 6, 'text-anchor': 'middle', 'font-size': 18, style: 'cursor:grab', opacity: S.setup ? 0.4 : 1}, null, '🎧');
    el('title', {}, m, 'Abhörplatz für das Vorhören über Kopfhörer');
    m.onpointerdown = e => startDrag(e, {mon: at, move(x, y) { this.mon = [x, y]; }, end() { if (this.moved) send('/monitor/pos', r2(this.mon[0]), r2(this.mon[1])); }});
  }

  // Gleise der Loks
  for (const [id, lc] of S.locos) { const o = S.objs.get(id); if (o && lc.track) { const [, py] = toPx(0, o.y, g); el('line', {x1: 0, y1: py, x2: g.w, y2: py, stroke: '#6b4a35', 'stroke-width': 3, 'stroke-dasharray': '2 6', 'pointer-events': 'none'}); } }

  // Bewegungs-Griffe unter den Objekten
  const gz = !S.setup && gizmoNode();
  if (gz) drawGizmo(gz, g);

  // Objekte
  const pad = 14;
  for (const o of S.objs.values()) {
    let [px, py] = toPx(o.x, o.y, g), off = false;
    if (px < pad || py < pad || px > g.w - pad || py > g.h - pad) { off = true; px = clamp(px, pad, g.w - pad); py = clamp(py, pad + 46, g.h - pad - 22); }
    const c = objColor(o), sel = S.sel && S.sel.kind === 'obj' && S.sel.id === o.id, drv = o.kind !== 'mic' && linkInto('obj:' + o.id, 'pos');
    if (o.width > 0 && !off) el('circle', {cx: px, cy: py, r: o.width * g.s, fill: c, 'fill-opacity': 0.06, stroke: c, 'stroke-opacity': 0.3, 'stroke-dasharray': '3 4', 'pointer-events': 'none'});
    const grp = el('g', {style: 'cursor:grab', opacity: (o.mute ? 0.35 : 1) * (S.setup ? 0.35 : 1)});
    if (sel) el('circle', {cx: px, cy: py, r: 14, fill: 'none', stroke: '#5cb0ff', 'stroke-width': 1.5}, grp);
    el('circle', {cx: px, cy: py, r: 8, fill: off ? 'none' : c, stroke: c, 'stroke-width': 2, 'stroke-dasharray': off ? '3 2' : ''}, grp);
    if (drv) el('circle', {cx: px, cy: py, r: 3, fill: '#101011', 'pointer-events': 'none'}, grp);     // Punkt = wird bewegt
    const L0 = L.listener || [0, 24];
    const flip = px > g.w - 150;
    el('text', {x: flip ? px - 13 : px + 13, y: py + 4, 'text-anchor': flip ? 'end' : 'start', fill: sel ? '#fff' : '#dadad8', 'font-size': 11, 'paint-order': 'stroke', stroke: '#101011', 'stroke-width': 3}, grp,
      o.id + (off ? ` (${Math.round(Math.hypot(o.x - L0[0], o.y - L0[1]))} m)` : ''));
    if (!S.setup) grp.onpointerdown = e => { if (e.button === 0) dragObj(e, o); };
  }
  if (drag && drag.ghost) { const [a, b] = toPx(drag.ghost[0], drag.ghost[1], g); el('circle', {cx: a, cy: b, r: 9, fill: 'none', stroke: '#5cb0ff', 'stroke-dasharray': '2 2'}); }
}
function frame() { if (dirty && !$('#stageView').hidden) { dirty = false; draw(); } requestAnimationFrame(frame); }
requestAnimationFrame(frame);

export function hint() {
  $('#mapHint').textContent = S.setup
    ? 'Einrichten: Zonen und Lautsprecher ziehen, Ecken einer gewählten Zone ziehen = Größe · Änderungen links unten übernehmen'
    : 'Objekt ziehen = Position · Klang aus der Liste hierher ziehen = neues Objekt · Lautsprecher anklicken = Test/Trim · Mausrad = Zoom · 🎧 = Abhörplatz';
}
