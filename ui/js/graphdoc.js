// Steuergraph-Dokument: lokale Fassung, Abgleich mit der Engine, Bearbeitungsschritte.
// Jede Änderung → commit(): Ereignis 'graph' (alle Ansichten zeichnen neu) und, leicht verzögert, /graph/set an die Engine.
import { S, on, emit, send } from './core.js';
import { NODES, MOTION } from './nodes.js';

export const G = {len: 60, nodes: [], links: [], ui: {}};
const clientId = 'c' + Math.random().toString(36).slice(2, 8);
let rev = 0, timer = null, busy = false, ready = false;

function adopt(doc) {
  G.len = +doc.len || 60; G.nodes = doc.nodes || []; G.links = doc.links || []; G.ui = doc.ui || {};
  for (const n of G.nodes) n.p = n.p || {};
  settle();
}

// ---------- Rückgängig
// `last` ist der Stand nach dem letzten abgeschlossenen Schritt. Der erste commit() eines Schritts legt ihn auf den
// Stapel; was dicht folgt (Ziehen, Fader, Tippen) gehört zum selben Schritt, bis 500 ms Ruhe sind und nicht gezogen
// wird. Stände anderer Bedienplätze werden übernommen, aber nicht zum eigenen Schritt.
const UNDO_MAX = 60, UNDO_GAP = 500;
const undoStack = [], redoStack = [];
let last = null, open = false, closeT = null;
const docJson = () => JSON.stringify({len: G.len, nodes: G.nodes, links: G.links, ui: G.ui});
function settle() { clearTimeout(closeT); open = false; last = docJson(); }
function closeLater() {
  clearTimeout(closeT);
  closeT = setTimeout(() => { if (busy) closeLater(); else settle(); }, UNDO_GAP);
}
function step() {
  if (!open) {
    if (last !== null && last !== docJson()) {
      undoStack.push(last); if (undoStack.length > UNDO_MAX) undoStack.shift();
      redoStack.length = 0;
    }
    open = true;
  }
  closeLater();
}
function restore(from, to) {
  if (open) settle();                       // laufenden Schritt abschließen, damit er mit zurückgeht
  if (!from.length) return false;
  to.push(docJson());
  adopt(JSON.parse(from.pop()));
  push(true);
  return true;
}
export const canUndo = () => undoStack.length > 0 || (open && last !== docJson());
export const canRedo = () => redoStack.length > 0;
export const undo = () => restore(undoStack, redoStack);
export const redo = () => restore(redoStack, undoStack);
on('graphIn', ({json, tag}) => {
  if (tag.startsWith(clientId)) { ready = true; return; }   // eigenes Echo
  if (busy) return;                                         // gerade am Ziehen
  try { adopt(JSON.parse(json)); } catch (e) { return; }
  ready = true; emit('graph');
});
export function setBusy(b) { busy = b; }
on('conn', () => { if (S.connected) { ready = false; send('/ui/sync'); } });      // Stand der Engine anfordern
export function commit(now) {
  if (ready) step();
  push(now);
}
function push(now) {
  emit('graph');
  if (!ready) return;                    // noch kein Stand von der Engine: nichts überschreiben
  clearTimeout(timer);
  const push = () => send('/graph/set', JSON.stringify({len: G.len, nodes: G.nodes, links: G.links, ui: G.ui}), clientId + ':' + (++rev));
  if (now) push(); else timer = setTimeout(push, 60);
}

export const node = id => G.nodes.find(n => n.id === id);
export const tgt = id => 'obj:' + id;
function newId() { let i = 1; while (node('n' + i)) i++; return 'n' + i; }
export function defaults(type) {
  const d = NODES[type], p = {};
  for (const [k, , , def] of d.ins) if (def !== null && def !== undefined) p[k] = def;
  for (const [k, , , def] of d.params) p[k] = def;
  return p;
}
export function addNode(type, p = {}, at) {
  const n = {id: newId(), type, p: {...defaults(type), ...p}};
  if (at) { n.ux = Math.round(at[0]); n.uy = Math.round(at[1]); }
  G.nodes.push(n);
  return n;
}
export function removeNode(id) {
  G.nodes = G.nodes.filter(n => n.id !== id);
  G.links = G.links.filter(l => l.from[0] !== id && l.to[0] !== id);
}
export const linkInto = (target, sock) => G.links.find(l => l.to[0] === target && l.to[1] === sock);
export const linksFrom = id => G.links.filter(l => l.from[0] === id);
export function link(fromNode, fromSock, target, sock) {
  if (sock === 'snd') G.links = G.links.filter(l => !(l.to[0] === target && l.to[1] === sock && l.from[0] === fromNode && l.from[1] === fromSock));  // Ton: addiert
  else G.links = G.links.filter(l => !(l.to[0] === target && l.to[1] === sock));   // Steuerwert: je Eingang nur eine Verbindung
  G.links.push({from: [fromNode, fromSock], to: [target, sock]});
}
export function removeLink(l) { G.links = G.links.filter(x => x !== l); }
// würde fromNode → target eine Ton-Schleife über Knoten bilden? (Objekte unterbrechen: Ausgang = Quelle, Eingang = Verräumlichung)
export function sndCycle(fromNode, target) {
  if (!node(fromNode) || !node(target)) return false;
  const seen = new Set(), stack = [target];
  while (stack.length) {
    const cur = stack.pop(); if (cur === fromNode) return true; if (seen.has(cur)) continue; seen.add(cur);
    for (const l of G.links) if (l.from[0] === cur && l.to[1] === 'snd' && node(l.to[0])) stack.push(l.to[0]);
  }
  return false;
}
export function unlink(target, sock, prune = true) {
  const l = linkInto(target, sock); if (!l) return;
  G.links = G.links.filter(x => x !== l);
  const src = node(l.from[0]);
  if (prune && src && NODES[src.type]?.cat !== 'Ton' && linksFrom(l.from[0]).length === 0) removeNode(l.from[0]);    // Knoten ohne Abnehmer gleich mit entfernen
}
// Knoten, der einen Objekt-Parameter treibt (oder null)
export function driver(objId, sock) { const l = linkInto(tgt(objId), sock); return l ? node(l.from[0]) : null; }
export function removeObjLinks(objId) {
  for (const l of G.links.filter(l => l.to[0] === tgt(objId) && l.to[1] !== 'snd')) unlink(l.to[0], l.to[1]);
  G.links = G.links.filter(l => l.to[0] !== tgt(objId) && l.from[0] !== tgt(objId));   // Ton-Verbindungen
  delete G.ui[tgt(objId)];
}

// ---------- Bewegung eines Objekts (Inspektor „Bewegung“, Karte)
export function setMotion(o, kind) {
  const cur = driver(o.id, 'pos');
  if (cur && cur.type === kind) return cur;
  unlink(tgt(o.id), 'pos');
  if (linkInto(tgt(o.id), 'trigger')) unlink(tgt(o.id), 'trigger');
  if (!kind || !MOTION[kind]) { commit(); return null; }
  const x = +o.x.toFixed(1), y = +o.y.toFixed(1);
  const p = {
    path: {pts: [[x, y], [x + 10, y]], dur: 20, mode: 'pingpong'},
    orbit: {cx: x, cy: y, rx: 8, ry: 8, period: 20},
    randpos: {cx: x, cy: y, w: 20, h: 20, interval: 8, glide: 0},
    wander: {cx: x, cy: y, radius: 6, period: 6},
    follow: {target: [...S.objs.values()].find(q => q.id !== o.id)?.id || '', lag: 0.5},
  }[kind];
  const n = addNode(kind, p);
  link(n.id, 'pos', tgt(o.id), 'pos');
  if (kind === 'randpos') {
    send(`/obj/${o.id}/doppler`, 0);                       // Sprünge sollen keine Tonhöhen-Rutscher machen
    if (o.trig) { link(n.id, 'trig', tgt(o.id), 'trigger'); if (o.smode === 'scatter') send(`/obj/${o.id}/density`, 0); }
  }
  commit();
  return n;
}
// Bewegung als Ganzes verschieben (Objekt auf der Karte gezogen, während es getrieben wird)
export function shiftMotion(n, dx, dy) {
  if (n.type === 'path') n.p.pts = (n.p.pts || []).map(([x, y]) => [+(x + dx).toFixed(2), +(y + dy).toFixed(2)]);
  else if ('cx' in n.p || ['orbit', 'randpos', 'wander'].includes(n.type)) { n.p.cx = +((n.p.cx || 0) + dx).toFixed(2); n.p.cy = +((n.p.cy || 0) + dy).toFixed(2); }
  else return false;
  return true;
}

// ---------- Automation eines Parameters als Kurve in der Timeline
export function toggleCurve(target, sock, value, lo, hi) {
  const l = linkInto(target, sock);
  if (l) { unlink(target, sock); commit(); return null; }
  const n = addNode('curve', {keys: [[0, +(+value).toFixed(3), 'smooth']], lo, hi});
  link(n.id, 'val', target, sock);
  commit();
  return n;
}

// Kurve auswerten – gleiche Regeln wie ~curveEval in engine/control.scd
export function curveEval(keys, tt, len, wrap = true) {
  const n = keys.length;
  if (!n) return 0; if (n === 1) return keys[0][1];
  let i = keys.findIndex(k => k[0] > tt), a, b, ta, tb, edge = false;
  if (i < 0) { a = keys[n - 1]; b = keys[0]; ta = a[0]; tb = b[0] + len; edge = true; }
  else if (i === 0) { a = keys[n - 1]; b = keys[0]; ta = a[0] - len; tb = b[0]; edge = true; }
  else { a = keys[i - 1]; b = keys[i]; ta = a[0]; tb = b[0]; }
  if (edge && !wrap) return i < 0 ? a[1] : b[1];
  const f = Math.max(0, Math.min(1, (tt - ta) / Math.max(tb - ta, 1e-6)));
  if (a[2] === 'hold') return a[1];
  if (a[2] === 'smooth') return a[1] + (b[1] - a[1]) * (0.5 - 0.5 * Math.cos(Math.PI * f));
  if (a[2] === 'bez') {
    // Griffe [dt, dv] relativ zum Punkt (a[3] aus, b[4] ein), wie bez_eval im Kern
    const th = (tb - ta) / 3, h = (k, j, d) => Array.isArray(k[j]) && k[j].length >= 2 ? k[j] : d;
    const o = h(a, 3, [th, 0]), e = h(b, 4, [-th, 0]);
    const cl = x => Math.max(ta, Math.min(tb, x));
    const x1 = cl(ta + o[0]), x2 = cl(tb + e[0]), y1 = a[1] + o[1], y2 = b[1] + e[1];
    const cub = (p0, p1, p2, p3, u) => { const m = 1 - u; return m * m * m * p0 + 3 * m * m * u * p1 + 3 * m * u * u * p2 + u * u * u * p3; };
    let lo = 0, hi = 1;
    for (let j = 0; j < 40; j++) { const mid = (lo + hi) / 2; if (cub(ta, x1, x2, tb, mid) < tt) lo = mid; else hi = mid; }
    return cub(a[1], y1, y2, b[1], (lo + hi) / 2);
  }
  return a[1] + (b[1] - a[1]) * f;
}
// Beschriftung: wohin geht der Ausgang eines Knotens?
export function targetLabel(n) {
  const out = linksFrom(n.id).map(l => {
    const [t, s0] = l.to, s = s0 === 'snd' ? 'Ton' : s0;
    if (t.startsWith('obj:')) return t.slice(4) + ' · ' + s;
    if (t === 'room') return 'Hall · ' + s;
    if (t === 'out') return 'Lautsprecher diffus';
    if (t === 'stage') return 'Bühne';
    if (t === 'master') return 'Master';
    const m = node(t); return (m ? NODES[m.type].name : t) + ' · ' + s;
  });
  return out.join(', ');
}
