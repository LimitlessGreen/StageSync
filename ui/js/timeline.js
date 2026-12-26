// Timeline: die Szene ist eine Endlosschleife. Kurven-Spuren (Automation) werden hier gezeichnet,
// zeitgesteuerte Knoten (Pfad, Kreisen, Zufall, Takt …) erscheinen als Spuren mit ihrer Periode.
import { S, $, $$, h, on, send, esc, select, tlNow, clamp, PARAMS, ROOM_PARAMS } from './core.js';
import { G, node, commit, setBusy, curveEval, targetLabel, linksFrom, removeNode } from './graphdoc.js';
import { NODES } from './nodes.js';

const box = $('#timeline'), NS = 'http://www.w3.org/2000/svg', HEAD = 190, LH = 66, PH = 30;
box.innerHTML = `<div id="tlCorner"><span>Spuren</span><span class="grow"></span><button class="sm ghost" id="tlAdd" title="Leere Kurve anlegen (im Graph verbinden)">＋ Kurve</button></div>
  <div id="tlRuler"><svg width="100%" height="24"></svg></div><div id="tlBody"><div id="tlLanes"></div><div id="tlHead"></div></div>`;
const body = $('#tlBody'), lanes = $('#tlLanes'), ruler = $('#tlRuler'), headEl = $('#tlHead');
const PERIOD = {path: 'dur', orbit: 'period', randpos: 'interval', clock: 'interval', lfo: 'period', noise: 'period', rand: 'interval', wander: 'period'};
const INTERP = {smooth: 'weich', lin: 'gerade', hold: 'Stufe', bez: 'Bézier'};
let drag = null;

on('graph sel', render);
on('tl', () => { if (Math.abs(S.tl.len - lastLen) > 0.01) render(); });
new ResizeObserver(render).observe(box);
let lastLen = 0;
const W = () => Math.max(50, ruler.clientWidth);
const fmtT = t => `${Math.floor(t / 60)}:${(t % 60).toFixed(t % 1 ? 1 : 0).padStart(t % 1 ? 4 : 2, '0')}`;
function sv(tag, attrs, parent, text) { const e = document.createElementNS(NS, tag); for (const k in attrs) e.setAttribute(k, attrs[k]); if (text !== undefined) e.textContent = text; parent.appendChild(e); return e; }

function range(n) {       // Anzeige-Bereich einer Kurve: vom Ziel-Parameter, sonst lo/hi des Knotens
  const l = linksFrom(n.id)[0];
  if (l) { const sp = l.to[0] === 'room' ? ROOM_PARAMS[l.to[1]] : PARAMS[l.to[1]]; if (sp) return {lo: sp.min, hi: sp.max, fmt: sp.fmt, log: sp.log}; if (l.to[1].startsWith('fx.')) return {lo: 0, hi: 1, fmt: v => Math.round(v * 100) + ' %'}; }
  const lo = +n.p.lo || 0, hi = n.p.hi === undefined ? 1 : +n.p.hi;
  return {lo, hi: hi === lo ? lo + 1 : hi, fmt: v => (+v).toFixed(2)};
}
const vy = (v, r, H) => { const f = r.log ? (Math.log(Math.max(v, 1e-6) / r.lo) / Math.log(r.hi / r.lo)) : (v - r.lo) / (r.hi - r.lo); return 6 + (1 - clamp(f, 0, 1)) * (H - 12); };
const yv = (y, r, H) => { const f = clamp(1 - (y - 6) / (H - 12), 0, 1); return r.log ? r.lo * Math.pow(r.hi / r.lo, f) : r.lo + f * (r.hi - r.lo); };

function render() {
  const len = S.tl.len || G.len || 60, w = W(); lastLen = len;
  // Lineal
  const rs = $('svg', ruler); rs.innerHTML = '';
  const step = [0.5, 1, 2, 5, 10, 15, 30, 60, 120, 300, 600].find(s => s / len * w > 44) || 600;
  for (let t = 0; t <= len + 1e-6; t += step) { const x = t / len * w; sv('line', {x1: x, y1: 14, x2: x, y2: 24, stroke: '#444446'}, rs); sv('text', {x: x + 3, y: 12, fill: '#a3a3a1', 'font-size': 10}, rs, fmtT(t)); }
  // Spuren
  lanes.innerHTML = '';
  const list = G.nodes.filter(n => n.type === 'curve' || PERIOD[n.type]).sort((a, b) => (targetLabel(a) || 'zz').localeCompare(targetLabel(b) || 'zz'));
  if (!list.length) { lanes.innerHTML = `<div class="tlEmpty">Noch keine Spuren. <b>◆</b> neben einem Regler im Inspektor legt eine Automationskurve an; eine <b>Bewegung</b> (Pfad, Kreisen, Zufallsposition) erscheint hier mit ihrer Dauer. Alles wiederholt sich über die Schleifenlänge oben (${fmtT(len)}).</div>`; return; }
  for (const n of list) {
    const d = NODES[n.type], sel = S.sel && S.sel.kind === 'node' && S.sel.id === n.id, isCurve = n.type === 'curve', H = isCurve ? LH : PH;
    const lane = h(`<div class="lane ${sel ? 'sel' : ''}" data-id="${n.id}"><div class="lh"><b>${esc(targetLabel(n) || 'nicht verbunden')}</b><small>${esc(d.name)}${isCurve ? '' : ' · ' + (+n.p[PERIOD[n.type]]).toFixed(1) + ' s'}</small></div><svg height="${H}"></svg></div>`);
    $('.lh', lane).onclick = () => select({kind: 'node', id: n.id});
    const s = $('svg', lane);
    if (isCurve) drawCurve(s, n, len, w, H); else drawPeriod(s, n, len, w, H);
    lanes.appendChild(lane);
  }
}
function drawCurve(s, n, len, w, H) {
  const keys = n.p.keys = (n.p.keys || []).sort((a, b) => a[0] - b[0]), r = range(n), wrap = n.p.wrap !== false;
  sv('text', {x: 4, y: 12}, s, r.fmt(r.hi)); sv('text', {x: 4, y: H - 4}, s, r.fmt(r.lo));
  let dpath = '';
  const N = Math.max(40, Math.round(w / 3));
  for (let i = 0; i <= N; i++) { const t = i / N * len; dpath += (i ? 'L' : 'M') + (t / len * w).toFixed(1) + ' ' + vy(curveEval(keys, Math.min(t, len - 1e-4), len, wrap), r, H).toFixed(1); }
  sv('path', {d: dpath, fill: 'none', stroke: '#8cc8ff', 'stroke-width': 1.6, 'pointer-events': 'none'}, s);
  keys.forEach((k, i) => {
    const c = sv('circle', {cx: k[0] / len * w, cy: vy(k[1], r, H), r: 5, fill: k[2] === 'hold' ? '#101011' : k[2] === 'lin' ? '#8cc8ff' : '#f1f1ef', stroke: '#8cc8ff', 'stroke-width': 2, style: 'cursor:move'}, s);
    sv('title', {}, c, `${fmtT(+k[0].toFixed(1))} · ${r.fmt(k[1])} · ${INTERP[k[2]] || 'gerade'}\nKlick: Übergang wechseln · Rechtsklick: löschen`);
    c.onpointerdown = e => { if (e.button !== 0) return; e.stopPropagation(); select({kind: 'node', id: n.id});
      const b = s.getBoundingClientRect(); drag = {n, k, r, H, w, len, left: b.left, top: b.top, sx: e.clientX, sy: e.clientY}; setBusy(true); body.setPointerCapture(e.pointerId); };
    c.oncontextmenu = e => { e.preventDefault(); if (keys.length > 1) { keys.splice(i, 1); commit(); } };
  });
  s.ondblclick = e => { const b = s.getBoundingClientRect(); keys.push([+clamp((e.clientX - b.left) / w * len, 0, len).toFixed(2), +yv(e.clientY - b.top, r, H).toFixed(3), 'smooth']); select({kind: 'node', id: n.id}); commit(); };
}
function drawPeriod(s, n, len, w, H) {
  const key = PERIOD[n.type], per = Math.max(0.05, +n.p[key] || 1), bw = per / len * w, col = NODES[n.type].cat === 'Bewegung' ? '#3ddc84' : '#f2cf45';
  const count = Math.min(400, Math.ceil(len / per));
  if (bw >= 3) for (let i = 0; i < count; i++) sv('rect', {x: i * bw + 1, y: 6, width: Math.max(1, Math.min(bw, w - i * bw) - 2), height: H - 12, rx: 3, fill: col, 'fill-opacity': i ? 0.12 : 0.3, stroke: col, 'stroke-opacity': 0.5}, s);
  else sv('rect', {x: 0, y: 6, width: w, height: H - 12, fill: col, 'fill-opacity': 0.15}, s);
  const grip = sv('rect', {x: clamp(bw - 4, 0, w - 8), y: 3, width: 8, height: H - 6, rx: 2, fill: col, style: 'cursor:ew-resize'}, s);
  sv('title', {}, grip, 'Ziehen: Dauer ändern');
  grip.onpointerdown = e => { e.stopPropagation(); const b = s.getBoundingClientRect(); drag = {n, per: key, w, len, left: b.left}; setBusy(true); body.setPointerCapture(e.pointerId); select({kind: 'node', id: n.id}); };
}
body.onpointermove = e => {
  if (!drag) return;
  if (drag.per) { drag.n.p[drag.per] = +clamp((e.clientX - drag.left) / drag.w * drag.len, 0.2, 3600).toFixed(1); commit(); return; }
  if (Math.abs(e.clientX - drag.sx) + Math.abs(e.clientY - drag.sy) < 3 && !drag.moved) return;
  drag.moved = true;
  drag.k[0] = +clamp((e.clientX - drag.left) / drag.w * drag.len, 0, drag.len).toFixed(2);
  drag.k[1] = +yv(e.clientY - drag.top, drag.r, drag.H).toFixed(3);
  commit();
};
body.onpointerup = body.onpointercancel = () => {
  if (!drag) return;
  if (drag.k && !drag.moved) drag.k[2] = {smooth: 'lin', lin: 'hold', hold: 'bez', bez: 'smooth'}[drag.k[2]] || 'smooth';   // Klick: Übergang wechseln
  drag = null; setBusy(false); commit(true);
};

// Lineal: klicken/ziehen = springen
let seeking = false;
const seek = e => { const b = ruler.getBoundingClientRect(); send('/tl/seek', +clamp((e.clientX - b.left) / b.width * S.tl.len, 0, S.tl.len - 0.01).toFixed(2)); };
ruler.onpointerdown = e => { seeking = true; ruler.setPointerCapture(e.pointerId); seek(e); };
ruler.onpointermove = e => { if (seeking) seek(e); };
ruler.onpointerup = () => { seeking = false; };

$('#tlAdd').onclick = async () => { const { addNode } = await import('./graphdoc.js'); const n = addNode('curve', {keys: [[0, 0, 'smooth'], [G.len / 2, 1, 'smooth']]}); commit(); select({kind: 'node', id: n.id}); };

function tick() {
  const t = tlNow(), len = S.tl.len || 60;
  headEl.style.left = (HEAD + t / len * W()) + 'px';
  const el = $('#tlTime'); if (el) el.textContent = `${Math.floor(t / 60)}:${(t % 60).toFixed(1).padStart(4, '0')}`;
  requestAnimationFrame(tick);
}
requestAnimationFrame(tick);
