// Graph-Editor: Knoten links, Ziele rechts (Objekte, Hall, Master, Lautsprecher diffus).
// Zwei Arten von Anschlüssen: Steuerwerte (Zahl/Position/Auslöser) und Ton (eckig, türkis).
// Jeder Knoten und jedes Objekt hat Eingänge links und Ausgänge rechts: Objekt „Ton aus“ → Effekt/Hall → „Ton ein“ eines Objekts,
// „Ton → Raumhall“ oder „Lautsprecher diffus“. Ausgang auf Eingang ziehen = verbinden. Unverbundene Eingänge zeigen ihren Wert.
import { S, $, $$, h, on, esc, select, popover, clamp, objColor, srcName } from './core.js';
import { G, node, addNode, removeNode, link, removeLink, sndCycle, linkInto, commit, setBusy, tgt } from './graphdoc.js';
import { NODES, CATS, OBJ_SOCKS, ROOM_SOCKS, MASTER_SOCKS, OUT_SOCKS, STAGE_SOCKS, OBJ_OUTS } from './nodes.js';

const viewEl = $('#graphView'), layer = $('#gnodes'), svg = $('#glinks'), NS = 'http://www.w3.org/2000/svg';
const T = {x: 40, y: 30, k: 1};
let onlyLinked = true, temp = null, pending = false;
const COL = {num: '#8cc8ff', pos: '#3ddc84', trig: '#f2cf45', snd: '#3fc8d8'};

on('graph sel', schedule);
on('objs', changed => { if (changed) schedule(); });
on('fx setup', schedule);
new ResizeObserver(() => drawLinks()).observe(viewEl);
function schedule() { if (pending) return; pending = true; requestAnimationFrame(() => { pending = false; if (!viewEl.hidden) render(); }); }
export const refresh = schedule;

// ---------- Ziele und ihre Plätze
function targets() {
  const list = [];
  for (const o of S.objs.values()) {
    if (o.kind === 'mic') list.push({id: tgt(o.id), title: o.id, sub: 'Mikroport', socks: [['gain', 'num', 'Pegel dB']], outs: OBJ_OUTS, cls: 'obj', col: objColor(o), sel: {kind: 'obj', id: o.id}});
    else list.push({id: tgt(o.id), title: o.id, sub: srcName(o.src), socks: OBJ_SOCKS.concat(fxSocks(tgt(o.id))), outs: OBJ_OUTS, cls: 'obj', col: objColor(o), sel: {kind: 'obj', id: o.id}});
  }
  list.push({id: 'stage', title: 'Bühne', sub: 'Klänge an ihrer Position', socks: STAGE_SOCKS, outs: [], cls: 'fix'});
  list.push({id: 'room', title: 'Hall', sub: S.room.name, socks: ROOM_SOCKS, outs: [], cls: 'fix'});
  list.push({id: 'out', title: 'Lautsprecher diffus', sub: 'Hall-LS', socks: OUT_SOCKS, outs: [], cls: 'fix'});
  list.push({id: 'master', title: 'Master', sub: '', socks: MASTER_SOCKS, outs: [], cls: 'fix'});
  return onlyLinked ? list.filter(t => G.links.some(l => l.to[0] === t.id || l.from[0] === t.id) || (t.sel && S.sel && S.sel.kind === 'obj' && S.sel.id === t.sel.id)) : list;
}
function fxSocks(t, fxKey = t) {   // automatisierte Plugin-Regler erscheinen als Eingänge
  return G.links.filter(l => l.to[0] === t && l.to[1].startsWith('fx.')).map(l => { const [, fid, i] = l.to[1].split('.');
    const f = (S.fx[fxKey] || []).find(x => x.fid === fid); return [l.to[1], 'num', f && f.params[+i] ? f.params[+i][0] : l.to[1]]; });
}
const auto = {};          // automatisch vergebene Plätze der Ziele (von Hand verschobene stehen in G.ui)
const tpos = id => G.ui[id] || auto[id];
function place(tl) {
  let y = 20;
  for (const t of tl) {
    const rows = (collapsed(t) ? t.socks.filter(s => s[0] === 'pos' || s[0] === 'snd' || linkInto(t.id, s[0])).length + 1 : t.socks.length) + t.outs.length;
    auto[t.id] = [560, y]; if (!G.ui[t.id]) y += 34 + rows * 20 + ((S.fx[t.id] || []).length ? 22 : 0);
  }
  let free = 20; const used = {};
  for (const n of G.nodes) {
    if (n.ux !== undefined) continue;
    const out = G.links.find(l => l.from[0] === n.id), tp = out && (tpos(out.to[0]) || (node(out.to[0]) && [node(out.to[0]).ux, node(out.to[0]).uy]));
    if (tp && tp[0] !== undefined) { const d = NODES[n.type]; n.ux = tp[0] - (d.cat === 'Ton' ? 220 : 250); n.uy = tp[1] + (used[out.to[0]] || 0); used[out.to[0]] = (used[out.to[0]] || 0) + 44 + (d.ins.length + d.outs.length + d.params.length) * 20; }
    else { n.ux = 60; n.uy = free; free += 150; }
  }
}
const collapsed = t => t.cls === 'obj' && !(S.sel && S.sel.kind === 'obj' && tgt(S.sel.id) === t.id) && !G.links.some(l => l.to[0] === t.id);

// ---------- Aufbau
function sockEl(owner, dir, key, type) { return `<i class="sock ${dir} ${type}" data-o="${esc(owner)}" data-d="${dir}" data-k="${esc(key)}" data-t="${type}"></i>`; }
function render() {
  const tl = targets(); place(tl);
  layer.innerHTML = '';
  for (const n of G.nodes) {
    const d = NODES[n.type]; if (!d) continue;
    const sel = S.sel && S.sel.kind === 'node' && S.sel.id === n.id;
    const el = h(`<div class="gn c-${d.cat} ${sel ? 'sel' : ''}" style="left:${n.ux}px;top:${n.uy}px" data-id="${n.id}"><div class="h" title="${esc(d.tip || '')}"><span>${esc(n.p?.name || d.name)}</span><small>${n.id}</small></div></div>`);
    for (const [k, type, name] of d.outs) el.appendChild(h(`<div class="r out"><label>${esc(name)}</label>${sockEl(n.id, 'out', k, type)}</div>`));
    if (n.type === 'fxchain') {
      const fx = (S.fx['ag:' + n.id] || []).map(f => f.name).join(' → ');
      el.appendChild(h(`<div class="info" title="Effektkette – Plugins im Inspektor">⧉ ${esc(fx || 'leer – im Inspektor Plugins hinzufügen')}</div>`));
    }
    for (const [k, type, name, def, o = {}] of d.ins.concat(n.type === 'fxchain' ? fxSocks(n.id, 'ag:' + n.id).map(s => [...s, null]) : [])) {
      const linked = !!linkInto(n.id, k);
      const row = h(`<div class="r ${linked ? 'linked' : ''}">${sockEl(n.id, 'in', k, type)}<label title="${esc(name)}">${esc(name)}</label>${type === 'num' && def !== null && !linked ? `<input type="number" value="${n.p[k] ?? def}" step="${o.step ?? 0.1}" title="${o.unit || ''}">` : ''}</div>`);
      const inp = $('input', row); if (inp) inp.onchange = () => { n.p[k] = +inp.value; commit(); };
      el.appendChild(row);
    }
    for (const [k, kind, name, def, o = {}] of d.params) {
      if (k === 'lo' || k === 'hi') continue;
      let ctl = kind === 'num' ? `<input type="number" value="${n.p[k] ?? def}" step="${o.step ?? 0.1}">` : kind === 'bool' ? `<input type="checkbox" ${(n.p[k] ?? def) ? 'checked' : ''}>`
        : kind === 'sel' ? `<select>${Object.entries(o).map(([v, t]) => `<option value="${v}" ${String(n.p[k] ?? def) === v ? 'selected' : ''}>${t}</option>`).join('')}</select>`
        : `<select><option value="">–</option>${[...S.objs.keys()].map(id => `<option ${n.p[k] === id ? 'selected' : ''}>${id}</option>`).join('')}</select>`;
      const row = h(`<div class="r"><label title="${esc(name)}">${esc(name)}</label>${ctl}</div>`), c = row.lastElementChild;
      c.onchange = () => { n.p[k] = kind === 'num' ? +c.value : kind === 'bool' ? c.checked : (kind === 'sel' && c.value !== '' && !isNaN(+c.value) ? +c.value : c.value); commit(); };
      el.appendChild(row);
    }
    if (n.type === 'curve') el.appendChild(h(`<div class="info" style="border:0">${(n.p.keys || []).length} Punkte · in der Timeline zeichnen</div>`));
    if (n.type === 'path') el.appendChild(h(`<div class="info" style="border:0">${(n.p.pts || []).length} Punkte · auf der Karte ziehen</div>`));
    layer.appendChild(el);
  }
  for (const t of tl) {
    const [x, y] = tpos(t.id), small = collapsed(t), sel = t.sel && S.sel && S.sel.kind === 'obj' && S.sel.id === t.sel.id;
    const el = h(`<div class="gn ${t.cls} ${sel ? 'sel' : ''}" style="left:${x}px;top:${y}px" data-id="${esc(t.id)}"><div class="h">${t.col ? `<i class="dot" style="background:${t.col}"></i>` : ''}<span>${esc(t.title)}</span><small>${esc(t.sub || '')}</small></div></div>`);
    const fx = (S.fx[t.id] || []).map(f => f.name).join(' → ');
    if (fx) el.appendChild(h(`<div class="info" title="Effektkette">⧉ ${esc(fx)}</div>`));
    for (const [k, type, name] of t.outs) el.appendChild(h(`<div class="r out"><label>${esc(name)}</label>${sockEl(t.id, 'out', k, type)}</div>`));
    for (const [k, type, name] of t.socks) {
      const linked = !!linkInto(t.id, k);
      if (small && !linked && k !== 'pos' && k !== 'snd') continue;
      el.appendChild(h(`<div class="r ${linked ? 'linked' : ''}">${sockEl(t.id, 'in', k, type)}<label>${esc(name)}</label></div>`));
    }
    if (small) el.appendChild(h(`<div class="info" style="border:0">anklicken: alle Eingänge</div>`));
    layer.appendChild(el);
  }
  applyT(); drawLinks();
}
function applyT() {
  layer.style.transform = `translate(${T.x}px,${T.y}px) scale(${T.k})`;
  viewEl.style.backgroundPosition = `${T.x}px ${T.y}px`; viewEl.style.backgroundSize = `${20 * T.k}px ${20 * T.k}px`;
}
function sockPos(owner, dir, key) {
  const s = layer.querySelector(`.sock[data-o="${CSS.escape(owner)}"][data-d="${dir}"][data-k="${CSS.escape(key)}"]`); if (!s) return null;
  const r = s.getBoundingClientRect(), v = viewEl.getBoundingClientRect();
  return [r.left + r.width / 2 - v.left, r.top + r.height / 2 - v.top, s.dataset.t];
}
function curve(a, b) { const dx = Math.max(40, Math.abs(b[0] - a[0]) * 0.5) * T.k ** 0.5; return `M${a[0]} ${a[1]}C${a[0] + dx} ${a[1]} ${b[0] - dx} ${b[1]} ${b[0]} ${b[1]}`; }
function drawLinks() {
  svg.innerHTML = '';
  for (const l of G.links) {
    const a = sockPos(l.from[0], 'out', l.from[1]), b = sockPos(l.to[0], 'in', l.to[1]); if (!a || !b) continue;
    const p = document.createElementNS(NS, 'path'); p.setAttribute('d', curve(a, b)); p.setAttribute('stroke', COL[a[2]] || '#888');
    const tt = document.createElementNS(NS, 'title'); tt.textContent = 'Anklicken: Verbindung lösen'; p.appendChild(tt);
    if (a[2] === 'snd') p.classList.add('snd');
    p.onclick = () => { removeLink(l); commit(); };
    svg.appendChild(p);
  }
  if (temp) { const p = document.createElementNS(NS, 'path'); p.setAttribute('d', curve(temp.a, temp.b)); p.setAttribute('stroke', COL[temp.a[2]]); p.setAttribute('stroke-dasharray', '5 4'); p.style.pointerEvents = 'none'; svg.appendChild(p); }
}

// ---------- Bedienung
let drag = null;
viewEl.onpointerdown = e => {
  if (e.button !== 0 || e.target.closest('input,select,button,.tools') || e.target.tagName === 'path') return;
  const sock = e.target.closest('.sock'), head = e.target.closest('.gn > .h'), gn = e.target.closest('.gn');
  const v = viewEl.getBoundingClientRect();
  if (sock && sock.dataset.d === 'out') {
    const a = sockPos(sock.dataset.o, 'out', sock.dataset.k);
    drag = {link: sock}; temp = {a, b: [e.clientX - v.left, e.clientY - v.top]};
  } else if (sock && sock.dataset.d === 'in') {          // vom Eingang ziehen: bestehende Verbindung umstecken
    const l = linkInto(sock.dataset.o, sock.dataset.k); if (!l) return;
    const a = sockPos(l.from[0], 'out', l.from[1]); if (!a) return;
    removeLink(l);
    drag = {link: {dataset: {o: l.from[0], k: l.from[1], t: a[2]}}, re: true}; temp = {a, b: [e.clientX - v.left, e.clientY - v.top]};
  } else if (gn) {
    const id = gn.dataset.id, n = node(id);
    if (n) select({kind: 'node', id}); else if (id.startsWith('obj:')) select({kind: 'obj', id: id.slice(4)});
    if (!head) return;
    const p = n ? [n.ux, n.uy] : tpos(id);
    drag = {id, n, el: null, sx: e.clientX, sy: e.clientY, ox: p[0], oy: p[1]}; setBusy(true);
  } else drag = {pan: true, sx: e.clientX, sy: e.clientY, ox: T.x, oy: T.y};
  viewEl.setPointerCapture(e.pointerId);
};
viewEl.onpointermove = e => {
  if (!drag) return;
  const v = viewEl.getBoundingClientRect();
  if (drag.pan) { T.x = drag.ox + e.clientX - drag.sx; T.y = drag.oy + e.clientY - drag.sy; applyT(); drawLinks(); }
  else if (drag.link) {
    temp.b = [e.clientX - v.left, e.clientY - v.top];
    $$('.sock.hot', layer).forEach(s => s.classList.remove('hot'));
    const hit = hitSock(e); if (hit) hit.classList.add('hot');
    drawLinks();
  } else {
    const x = Math.round(drag.ox + (e.clientX - drag.sx) / T.k), y = Math.round(drag.oy + (e.clientY - drag.sy) / T.k);
    if (drag.n) { drag.n.ux = x; drag.n.uy = y; } else G.ui[drag.id] = [x, y];
    const el = layer.querySelector(`.gn[data-id="${CSS.escape(drag.id)}"]`); if (el) { el.style.left = x + 'px'; el.style.top = y + 'px'; }
    drag.moved = true; drawLinks();
  }
};
function hitSock(e) {
  const t = document.elementsFromPoint(e.clientX, e.clientY).map(x => x.closest && (x.classList.contains('sock') ? x : x.closest('.r')?.querySelector('.sock.in'))).find(Boolean);
  if (!t || t.dataset.d !== 'in' || t.dataset.t !== drag.link.dataset.t || t.dataset.o === drag.link.dataset.o) return null;
  if (t.dataset.t === 'snd' && sndCycle(drag.link.dataset.o, t.dataset.o)) return null;   // keine Ton-Schleifen
  return t;
}
viewEl.onpointerup = viewEl.onpointercancel = e => {
  if (!drag) return;
  const d = drag; drag = null;
  if (d.link) {
    const hit = (drag = d, hitSock(e)); drag = null; temp = null;
    if (hit) link(d.link.dataset.o, d.link.dataset.k, hit.dataset.o, hit.dataset.k);
    if (hit || d.re) commit(); else drawLinks();
  } else if (d.id) { setBusy(false); if (d.moved) commit(); }
};
viewEl.onwheel = e => {
  e.preventDefault();
  const v = viewEl.getBoundingClientRect(), mx = e.clientX - v.left, my = e.clientY - v.top, k = clamp(T.k * Math.exp(-e.deltaY * 0.0015), 0.3, 1.8);
  T.x = mx - (mx - T.x) * (k / T.k); T.y = my - (my - T.y) * (k / T.k); T.k = k; applyT(); drawLinks();
};
viewEl.ondblclick = e => { if (!e.target.closest('.gn,.tools')) addMenu({x: e.clientX, y: e.clientY}, e); };

export function addMenu(anchor, at) {
  popover(anchor, (p, close) => {
    for (const c of CATS) {
      p.appendChild(h(`<h4>${c}</h4>`));
      for (const [type, d] of Object.entries(NODES)) if (d.cat === c) {
        const b = h(`<button class="item" title="${esc(d.tip || '')}">${esc(d.name)}</button>`);
        b.onclick = () => {
          const v = viewEl.getBoundingClientRect(), px = at ? at.clientX - v.left : 24, py = at ? at.clientY - v.top : 56;
          const extra = type === 'curve' ? {keys: [[0, 0, 'smooth'], [G.len / 2, 1, 'smooth']]} : type === 'path' ? {pts: [[-5, 10], [5, 10]]} : {};
          const n = addNode(type, extra, [(px - T.x) / T.k, (py - T.y) / T.k]);
          commit(); select({kind: 'node', id: n.id}); close();
        };
        p.appendChild(b);
      }
    }
  });
}
export function fitView() {
  const els = $$('.gn', layer); if (!els.length) return;
  const v = viewEl.getBoundingClientRect();
  let x0 = 1e9, y0 = 1e9, x1 = -1e9, y1 = -1e9;
  for (const el of els) { const x = parseFloat(el.style.left), y = parseFloat(el.style.top); x0 = Math.min(x0, x); y0 = Math.min(y0, y); x1 = Math.max(x1, x + el.offsetWidth); y1 = Math.max(y1, y + el.offsetHeight); }
  T.k = clamp(Math.min((v.width - 40) / (x1 - x0), (v.height - 92) / (y1 - y0)), 0.3, 1.2);
  T.x = 20 - x0 * T.k; T.y = 52 - y0 * T.k; applyT(); drawLinks();
}
export function toggleLinkedOnly() { onlyLinked = !onlyLinked; schedule(); return onlyLinked; }
export function deleteSelected() { if (S.sel && S.sel.kind === 'node') { removeNode(S.sel.id); commit(); select(null); } }
