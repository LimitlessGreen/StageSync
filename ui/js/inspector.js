// Inspektor (rechts): zeigt, was gerade gewählt ist – Objekt, Lautsprecher, Zone, Knoten – sonst Szene/Raum.
// Aufbau nur bei Strukturänderung (key), Werte werden laufend an Ort und Stelle nachgeführt.
import { S, $, $$, h, on, emit, send, esc, select, selObj, objColor, objPath, srcName, popover, toast, clean,
  PARAMS, ROOM_PARAMS, MODES, toSlider, fromSlider, sliderAttrs } from './core.js';
import { G, node, driver, linkInto, commit, setMotion, toggleCurve, unlink, removeObjLinks, removeNode, targetLabel } from './graphdoc.js';
import { NODES, MOTION } from './nodes.js';

const box = $('#insp');
let key = null;
const openFx = new Set();
const ROLES = {main: 'Front', ff: 'Frontfill', delay: 'Delay-Linie', surr: 'Surround', sub: 'Sub'};
const ZKIND = {area: 'Gelände', stage: 'Bühne', audience: 'Publikum'};

on('sel objs fx room graph setup loco bigben spk draft layout', render);

function fxKey(t) { return (S.fx[t] || []).map(f => f.fid + (f.ready ? 1 : 0) + (f.failed ? 'x' : '') + f.nparams + (openFx.has(t + f.fid) ? 'o' : '')).join(','); }
function curKey() {
  const s = S.sel;
  if (!s) return 'scene|' + S.rooms.join(',') + '|' + fxKey('room') + '|' + S.fxAvail + '|' + Object.keys(ROOM_PARAMS).map(k => linkInto('room', k) ? 1 : 0).join('');
  if (s.kind === 'obj') {
    const o = S.objs.get(s.id); if (!o) return 'gone';
    const d = driver(o.id, 'pos');
    return ['obj', o.id, o.src, o.smode, o.trig, o.kind, S.fxAvail, fxKey('obj:' + o.id), d ? d.id + d.type + JSON.stringify(Object.keys(d.p)) + G.links.filter(l => l.to[0] === d.id).length : '',
      Object.keys(PARAMS).map(k => linkInto('obj:' + o.id, k) ? 1 : 0).join(''), S.locos.has(o.id)].join('|');
  }
  if (s.kind === 'node') { const n = node(s.id); return n ? 'node|' + n.id + n.type + G.links.filter(l => l.to[0] === n.id).map(l => l.to[1]).join(',') + targetLabel(n) + (n.type === 'fxchain' ? '|' + S.fxAvail + fxKey('ag:' + n.id) : '') : 'gone'; }
  if (s.kind === 'spk') return 'spk|' + s.id + S.setup + (S.setup && S.draft ? S.draft.speakers.length : '');
  if (s.kind === 'zone') return 'zone|' + s.id + S.setup;
  return s.kind + S.setup;
}
function render() {
  if (S.sel && (S.sel.kind === 'cue' || S.sel.kind === 'showcfg')) { key = null; return; }   // gehört dem Showrunner (cues.js)
  const k = curKey();
  if (k !== key) { key = k; build(); }
  update();
}

// ---------- Bausteine
function sliderRow(spec, k, cls, auto = true) {
  return `<div class="row ${cls}" data-k="${k}" title="${esc(spec.tip || '')}"><span>${spec.name}</span><input type="range" ${sliderAttrs(spec)}><output></output>` +
    (auto ? `<button class="auto" title="In der Timeline automatisieren (Kurve)">◆</button>` : '<i></i>') + `</div>`;
}
function bindSliders(root, cls, specs, target, sendFn, getFn) {
  $$('.row.' + cls, root).forEach(row => {
    const k = row.dataset.k, spec = specs[k], inp = $('input', row);
    inp.oninput = () => { const v = +fromSlider(spec, +inp.value).toFixed(3); sendFn(k, v); $('output', row).textContent = spec.fmt(v); };
    const a = $('.auto', row);
    if (a) a.onclick = () => { if (toggleCurve(target, k, getFn(k), spec.min, spec.max)) { document.body.classList.remove('notl'); toast(`${spec.name}: Kurve in der Timeline angelegt`); } };
  });
}
function updSliders(root, cls, specs, target, getFn) {
  $$('.row.' + cls, root).forEach(row => {
    const k = row.dataset.k, spec = specs[k], inp = $('input', row), v = getFn(k), drv = !!linkInto(target, k);
    if (v === undefined) return;
    if (document.activeElement !== inp || drv) inp.value = toSlider(spec, v);
    $('output', row).textContent = spec.fmt(v);
    row.classList.toggle('driven', drv);
    const a = $('.auto', row); if (a) a.classList.toggle('on', drv);
  });
}

// Formular für einen Graph-Knoten (auch für die „Bewegung“ eines Objekts)
export function nodeForm(n, skip = []) {
  const d = NODES[n.type], wrap = document.createElement('div');
  const set = (k, v) => { n.p[k] = v; commit(); };
  for (const [k, type, name, def, o = {}] of d.ins) {
    if (type !== 'num' || def === null || skip.includes(k)) continue;
    const linked = linkInto(n.id, k);
    const row = h(`<div class="row wide" title="${esc(name)}"><span>${esc(name)}</span>${linked ? '<span class="dim">vom Graphen</span>'
      : `<span style="display:flex;gap:4px;align-items:center"><input type="number" class="num" style="width:74px" value="${n.p[k] ?? def}" step="${o.step ?? 0.1}" ${o.min !== undefined ? `min="${o.min}"` : ''} ${o.max !== undefined ? `max="${o.max}"` : ''}><span class="dim">${o.unit || ''}</span></span>`}</div>`);
    const inp = $('input', row); if (inp) { inp.dataset.nk = k; inp.onchange = () => set(k, +inp.value); }
    wrap.appendChild(row);
  }
  for (const [k, kind, name, def, o = {}] of d.params) {
    if (skip.includes(k)) continue;
    let ctl;
    if (kind === 'num') ctl = `<span style="display:flex;gap:4px;align-items:center"><input type="number" class="num" style="width:74px" data-nk="${k}" value="${n.p[k] ?? def}" step="${o.step ?? 0.1}"><span class="dim">${o.unit || ''}</span></span>`;
    else if (kind === 'bool') ctl = `<input type="checkbox" data-nk="${k}" ${(n.p[k] ?? def) ? 'checked' : ''} style="justify-self:start">`;
    else if (kind === 'sel') ctl = `<select data-nk="${k}">${Object.entries(o).map(([v, t]) => `<option value="${v}" ${String(n.p[k] ?? def) === v ? 'selected' : ''}>${t}</option>`).join('')}</select>`;
    else ctl = `<select data-nk="${k}"><option value="">–</option>${[...S.objs.keys()].map(id => `<option ${n.p[k] === id ? 'selected' : ''}>${id}</option>`).join('')}</select>`;
    const row = h(`<div class="row wide"><span title="${esc(name)}">${esc(name)}</span>${ctl}</div>`);
    const c = $('[data-nk]', row);
    c.onchange = () => set(k, kind === 'num' ? +c.value : kind === 'bool' ? c.checked : (kind === 'sel' && !isNaN(+c.value) && c.value !== '' ? +c.value : c.value));
    wrap.appendChild(row);
  }
  return wrap;
}
function updNodeForm(root, n) {
  $$('[data-nk]', root).forEach(c => {
    if (document.activeElement === c) return;
    const v = n.p[c.dataset.nk]; if (v === undefined) return;
    if (c.type === 'checkbox') c.checked = !!v; else c.value = v;
  });
}

// ---------- Effekte (VST3)
// target: 'room' · 'obj:<id>' · 'ag:<knoten>' (Effekt-Knoten im Graphen)
const fxPath = t => t === 'room' ? '/room/fx' : t.startsWith('ag:') ? `/ag/${t.slice(3)}/fx` : `/obj/${t.slice(4)}/fx`;
const fxLinkTarget = t => t.startsWith('ag:') ? t.slice(3) : t;   // Automation geht an den Knoten selbst
function fxSection(target, title) {
  const list = S.fx[target] || [], path = fxPath(target);
  const sec = h(`<div class="sec fxsec"><h3>${title}<span class="grow"></span><button class="sm add" ${S.fxAvail ? '' : 'disabled'}>＋ Effekt</button></h3></div>`);
  if (!S.fxAvail) sec.appendChild(h(`<div class="note">VST3-Plugins brauchen einmalig die SuperCollider-Erweiterung „VSTPlugin“:<br><code>tools/install_vstplugin.sh</code><br>danach Engine neu starten (Einrichten → ⟳).</div>`));
  else if (!list.length) sec.appendChild(h(`<div class="note">${target === 'room' ? 'Hall-Plugins laufen parallel zum eingebauten Hall und bekommen den Hall-Anteil aller Objekte.'
    : target.startsWith('ag:') ? 'Plugins der Reihe nach von „Ton ein“ nach „Ton aus“.' : 'Plugins liegen zwischen Klangquelle und Verräumlichung (gilt für dieses Objekt allein). Für Effekte auf mehrere Objekte: Graph → Knoten „Effekte (VST3)“.'}</div>`));
  list.forEach((f, i) => {
    const open = openFx.has(target + f.fid);
    const el = h(`<div class="fx ${f.bypass ? 'off' : ''}" data-fid="${f.fid}"><div class="h">
        <button class="sm ghost tog" title="Regler zeigen">${open ? '▾' : '▸'}</button><b title="${esc(f.key)}">${esc(f.name)}${f.failed ? ' – lädt nicht' : f.ready ? '' : ' …'}</b>
        <button class="sm byp ${f.bypass ? '' : 'on'}" title="Ein / Aus (Bypass)">Ein</button>
        ${f.editor ? '<button class="sm ed" title="Plugin-Fenster am Engine-Rechner öffnen">Fenster</button>' : ''}
        ${i > 0 && target !== 'room' ? '<button class="sm ghost up" title="In der Kette nach vorn">↑</button>' : ''}
        <button class="sm ghost del" title="Entfernen">✕</button></div>
      ${open ? `<div class="b"><div class="row" data-fx="mix"><span>Anteil</span><input type="range" min="0" max="1" step="0.01"><output></output><i></i></div>
        ${f.params.map(([nm], j) => `<div class="row" data-fx="${j}" title="${esc(nm)}"><span>${esc(nm)}</span><input type="range" min="0" max="1" step="0.001"><output></output>` +
          (target === 'room' ? '<i></i>' : '<button class="auto" title="In der Timeline automatisieren">◆</button>') + `</div>`).join('')}
        ${f.nparams > f.params.length ? `<div class="note">${f.nparams - f.params.length} weitere Regler im Plugin-Fenster.</div>` : ''}</div>` : ''}</div>`);
    $('.tog', el).onclick = () => { openFx.has(target + f.fid) ? openFx.delete(target + f.fid) : openFx.add(target + f.fid); render(); };
    $('.byp', el).onclick = () => send(path, 'bypass', f.fid, f.bypass ? 0 : 1);
    $('.del', el).onclick = () => send(path, 'remove', f.fid);
    const ed = $('.ed', el); if (ed) ed.onclick = () => send(path, 'editor', f.fid, 1);
    const up = $('.up', el); if (up) up.onclick = () => send(path, 'up', f.fid);
    $$('[data-fx]', el).forEach(row => {
      const inp = $('input', row), k = row.dataset.fx;
      inp.oninput = () => { k === 'mix' ? send(path, 'mix', f.fid, +inp.value) : send(path, 'param', f.fid, +k, +inp.value); $('output', row).textContent = Math.round(inp.value * 100) + ' %'; };
      const a = $('.auto', row);
      if (a) a.onclick = () => { const cur = (S.fx[target] || []).find(x => x.fid === f.fid);
        if (toggleCurve(fxLinkTarget(target), `fx.${f.fid}.${k}`, cur ? cur.params[+k][1] : 0, 0, 1)) document.body.classList.remove('notl'); };
    });
    sec.appendChild(el);
  });
  $('.add', sec).onclick = e => popover(e.currentTarget, (p, close) => {
    p.innerHTML = `<div class="line"><input type="text" placeholder="Plugin suchen …"></div><div class="list"></div><hr><button class="item scan">Plugins neu suchen</button>`;
    const fill = q => {
      const l = $('.list', p); l.innerHTML = '';
      const hits = S.plugins.filter(x => (x.name + ' ' + x.vendor + ' ' + x.category).toLowerCase().includes(q.toLowerCase()));
      if (!hits.length) l.innerHTML = `<div class="note" style="padding:4px 7px">Keine VST3-Plugins gefunden. Suchorte: ~/.vst3, /usr/lib/vst3, /usr/local/lib/vst3</div>`;
      hits.slice(0, 80).forEach(x => { const b = h(`<button class="item">${esc(x.name)}<small>${esc(x.vendor || '')}</small></button>`); b.onclick = () => { send(path, 'add', x.key); openFx.add(target); close(); }; l.appendChild(b); });
    };
    fill(''); const q = $('input', p); q.oninput = () => fill(q.value); setTimeout(() => q.focus(), 0);
    $('.scan', p).onclick = () => { send('/vst/scan'); toast('Suche läuft …'); close(); };
  });
  return sec;
}
function updFx(root, target) {
  $$('.fx', root).forEach(el => {
    const f = (S.fx[target] || []).find(x => x.fid === el.dataset.fid); if (!f) return;
    el.classList.toggle('off', !!f.bypass); $('.byp', el).classList.toggle('on', !f.bypass);
    $$('[data-fx]', el).forEach(row => {
      const k = row.dataset.fx, inp = $('input', row), v = k === 'mix' ? f.mix : (f.params[+k] || [0, 0])[1];
      const drv = k !== 'mix' && !!linkInto(fxLinkTarget(target), `fx.${f.fid}.${k}`);
      if (document.activeElement !== inp || drv) inp.value = v;
      $('output', row).textContent = Math.round(v * 100) + ' %';
      row.classList.toggle('driven', drv); const a = $('.auto', row); if (a) a.classList.toggle('on', drv);
    });
  });
}

// ---------- Dampflok
const LOCO_SL = [['reg', 'Regler', 0, 1, 0.01], ['cutoff', 'Füllung', 0.1, 1, 0.01], ['brake', 'Bremse', 0, 1, 0.01], ['target', 'Soll km/h', 0, 90, 1], ['sampleMix', 'Sample', 0, 1, 0.01]];
const LOCO_TG = [['physics', 'Physik'], ['track', 'Strecke'], ['cocks', 'Zyl.-Hähne'], ['safety', 'Sich.-Ventil'], ['injector', 'Injektor']];
const whistling = new Set();
export function whistle(id, on_) {
  if (on_ ? whistling.has(id) : !whistling.has(id)) return;
  on_ ? whistling.add(id) : whistling.delete(id);
  send(`/obj/${id}/whistle`, on_ ? 1 : 0);
  const b = $('#insp .wh'); if (b) b.classList.toggle('on', !!on_);
}
function locoSection(id) {
  const sec = h(`<div class="sec loco"><h3>Dampflok</h3><div class="tacho"><b class="kmh">0</b> km/h <span class="dim mode"></span></div>` +
    LOCO_SL.map(([k, n, a, b, st]) => `<div class="row lr-${k}" data-lk="${k}"><span>${n}</span><input type="range" min="${a}" max="${b}" step="${st}"><output></output><i></i></div>`).join('') +
    `<div class="btns" style="margin-top:6px">${LOCO_TG.map(([k, n]) => `<button class="sm" data-t="${k}">${n}</button>`).join('')}
      <button class="sm dir" title="Fahrtrichtung auf der Strecke">→</button><button class="sm wh" title="Halten – auch Taste P">Pfeife</button></div></div>`);
  $$('[data-lk]', sec).forEach(row => { const inp = $('input', row), k = row.dataset.lk;
    inp.oninput = () => { const v = +inp.value; send(`/obj/${id}/loco`, k, k === 'target' ? v / 3.6 : v); $('output', row).textContent = k === 'target' ? v : Math.round(v * 100) + ' %'; }; });
  $$('[data-t]', sec).forEach(b => b.onclick = () => { const L = S.locos.get(id); if (L) send(`/obj/${id}/loco`, b.dataset.t, L[b.dataset.t] ? 0 : 1); });
  $('.dir', sec).onclick = () => { const L = S.locos.get(id); if (L) send(`/obj/${id}/loco`, 'dir', -L.dir); };
  const wh = $('.wh', sec);
  wh.onpointerdown = e => { e.preventDefault(); whistle(id, 1); }; wh.onpointerup = wh.onpointerleave = () => whistle(id, 0);
  return sec;
}
function updLoco(root, id) {
  const L = S.locos.get(id), sec = $('.loco', root); if (!L || !sec) return;
  $('.kmh', sec).textContent = (L.speed * 3.6).toFixed(0);
  $('.mode', sec).textContent = L.physics ? '· Regler/Bremse bestimmen das Tempo' : '· Tempo von Hand';
  for (const [k] of LOCO_SL) {
    const row = $(`[data-lk=${k}]`, sec), inp = $('input', row), v = k === 'target' ? Math.round(L.target * 3.6) : L[k];
    if (document.activeElement !== inp) { inp.value = v; $('output', row).textContent = k === 'target' ? v : Math.round(v * 100) + ' %'; }
  }
  $('.lr-sampleMix', sec).style.display = L.nbufs > 0 ? '' : 'none';
  $('.lr-target', sec).style.opacity = L.physics ? 0.45 : 1;
  for (const [k] of LOCO_TG) $(`[data-t=${k}]`, sec).classList.toggle('on', !!L[k]);
  $('.dir', sec).textContent = L.dir > 0 ? '→' : '←';
}

// ---------- Big Ben: Glockenkarte – Anlass wählen, läuten, Glocken einzeln anschlagen
const BB_Q = [['viertel', '¼', 'Viertel nach'], ['halb', '½', 'Halb'], ['dreiviertel', '¾', 'Dreiviertel'], ['voll', 'Voll', 'Volle Stunde mit Stundenschlägen']];
const BB_MORE = [['jetzt', 'Jetzt', 'Schlägt, was die Uhr gerade zeigt'], ['abreise', 'Foggs Abreise', '2. Okt. 1872, 20:45'], ['ankunft', 'Rückkehr', '21. Dez. 1872, 20:45'],
  ['mittag', 'Mittag'], ['mitternacht', 'Mitternacht'], ['schlaege', 'Nur Stunde', 'Stundenschläge ohne Viertelfolgen'], ['uhr', 'Uhr läuft', 'Showzeit läuft mit, schlägt jede Viertelstunde'],
  ['trauer', 'Totengeläut', 'Große Glocke, gedämpft, alle 15 s'], ['einzel', 'Einzelschlag'], ['probe', 'Glockenprobe', 'alle fünf Glocken nacheinander']];
const BB_BELLS = [['G♯', '1. Viertelglocke · 1,1 t', 19], ['F♯', '2. Viertelglocke · 1,3 t', 21], ['E', '3. Viertelglocke · 1,7 t', 23], ['H', '4. Viertelglocke · 4 t', 27], ['Big Ben', 'Große Glocke · 13,7 t', 36]];
const BB_MODES = [['sampler', 'Aufnahme', 'Echte Einzelschläge mit vollem Ausklang'], ['hybrid', 'Hybrid', 'Echter Hammerschlag + Synthese der gemessenen Teiltöne'],
  ['synth', 'Synthese', 'Reine Modalsynthese aus den gemessenen Teiltönen']];
const BB_T = {folge: 3.45, pause: 8.8, schlag: 4.2};   // Sekunden bei Tempo 1, wie engine/bigben.scd
const BB_SVG = px => `<svg width="${px}" height="${px}" viewBox="0 0 24 24" aria-hidden="true"><path fill="currentColor" d="M12 2c-.8 0-1.5.7-1.5 1.5v.6C7.6 5 6 7.6 6 10.5c0 4-1.2 6-2.5 7.5h17C19.2 16.5 18 14.5 18 10.5c0-2.900-1.600-5.500-4.500-6.400v-.6C13.5 2.7 12.800 2 12 2zM10 19.500a2 2 0 0 0 4 0z"/></svg>`;
const bbSel = new Map();   // Auswahl je Objekt, übersteht den Neuaufbau des Inspektors
const pad2 = n => String(n).padStart(2, '0');

function bbInfo(st, tempo) {
  const dur = s => { s /= tempo; return '≈ ' + (s < 90 ? Math.round(s) + ' s' : Math.floor(s / 60) + ':' + pad2(Math.round(s % 60)) + ' min'); };
  const q = (n, hs) => `${n} ${n > 1 ? 'Folgen' : 'Folge'}${hs ? ` + ${hs} ${hs > 1 ? 'Stundenschläge' : 'Stundenschlag'}` : ''} · ${dur(n * BB_T.folge + (hs ? BB_T.pause + hs * BB_T.schlag : 0))}`;
  switch (st.a) {
    case 'jetzt': { const d = new Date(), k = Math.floor(d.getMinutes() / 15);
      return `${pad2(d.getHours())}:${pad2(d.getMinutes())} Uhr → ` + (k ? q(k, 0) : q(4, d.getHours() % 12 || 12)); }
    case 'viertel': return q(1, 0);
    case 'halb': return q(2, 0);
    case 'dreiviertel': return q(3, 0);
    case 'voll': return q(4, st.hr);
    case 'schlaege': return `${st.hr} ${st.hr > 1 ? 'Schläge' : 'Schlag'} der Großen Glocke · ${dur(st.hr * BB_T.schlag)}`;
    case 'abreise': return '2. Okt. 1872, 20:45 – Fogg bricht auf · ' + q(3, 0);
    case 'ankunft': return '21. Dez. 1872, 20:45 – zurück im Reform Club · ' + q(3, 0);
    case 'mittag': return '12 Uhr · ' + q(4, 12);
    case 'mitternacht': return 'Mitternacht / Neujahr · ' + q(4, 12);
    case 'uhr': return `Die Uhr läuft ab ${pad2(st.hh)}:${pad2(st.mm)} mit und schlägt jede Viertelstunde – bis Stopp`;
    case 'trauer': return (st.cnt ? `${st.cnt} gedämpfte Schläge` : 'Gedämpfte Schläge bis Stopp') + `, alle ${Math.round(15 / tempo)} s` + (st.cnt ? ' · ' + dur(st.cnt * 15) : '');
    case 'einzel': return 'Ein Schlag der Großen Glocke';
    case 'probe': return 'Alle fünf Glocken nacheinander · ' + dur(15);
  }
  return '';
}

function bigbenSection(id) {
  const L = S.bigbens.get(id);
  if (!bbSel.has(id)) {
    const st = {a: 'dreiviertel', hr: 8, cnt: 0, hh: 20, mm: 44};
    if (L) { st.a = L.anlass;
      if (L.anlass === 'trauer') st.cnt = L.h; else if (L.anlass === 'uhr') { st.hh = L.h; st.mm = L.m; } else st.hr = (L.h % 12) || 12; }
    bbSel.set(id, st);
  }
  const st = bbSel.get(id);
  const sec = h(`<div class="sec bigben" data-id="${esc(id)}"><h3>Big Ben<span class="grow"></span><span class="bb-st"></span></h3>
    <div class="bb-bells">${BB_BELLS.map(([n, t, px], i) => `<button class="bb-bell" data-b="${i}" title="${esc(t)} – anschlagen">${BB_SVG(px)}<span>${n}</span></button>`).join('')}</div>
    <div class="seg bb-q">${BB_Q.map(([k, n, t]) => `<button data-a="${k}" title="${esc(t)}">${n}</button>`).join('')}</div>
    <div class="chips bb-more">${BB_MORE.map(([k, n, t]) => `<button data-a="${k}" title="${esc(t || n)}">${n}</button>`).join('')}</div>
    <div class="bb-par">
      <span class="bb-step"><span class="dim bb-sl"></span><button class="sm bb-dn" aria-label="weniger">−</button><b class="bb-sv"></b><button class="sm bb-up" aria-label="mehr">+</button></span>
      <span class="bb-time"><span class="dim">Start</span><input class="bb-hh num" type="number" min="0" max="23" aria-label="Stunde"><b>:</b><input class="bb-mm num" type="number" min="0" max="59" aria-label="Minute"><span class="dim">Uhr</span></span>
    </div>
    <div class="note bb-info"></div>
    <div class="bb-act"><button class="bb-go">Läuten</button><button class="bb-stop" title="Schlagwerk anhalten – die Glocken klingen aus">Stopp</button><button class="bb-damp" title="Anhalten und die Glocken in einer Sekunde abdämpfen">Abdämpfen</button></div>
    <div class="row wide"><span>Klang</span><div class="seg bb-mode">${BB_MODES.map(([k, n, t]) => `<button data-m="${k}" title="${esc(t)}">${n}</button>`).join('')}</div></div>
    <div class="note bb-mhint"></div>
    <div class="bb-orb"><div class="row wide"><span>Kreisen</span><div class="seg bb-orbit"><button data-o="0">aus</button><button data-o="1" title="Die fünf Glocken kreisen um die Position des Big-Ben-Objekts (schaltet getrennte Glocken ein)">an</button></div></div>
    <div class="row"><span>Radius</span><input class="bb-or" type="range" min="1" max="40" step="0.5"><output></output></div>
    <div class="row"><span>Drehung</span><input class="bb-ov" type="range" min="-90" max="90" step="1" title="Grad pro Sekunde, negativ = gegen den Uhrzeigersinn"><output></output></div></div>
    <div class="row wide"><span>Glocken</span><div class="seg bb-split"><button data-s="0" title="Alle fünf Glocken kommen aus einem Punkt">zusammen</button><button data-s="1" title="Jede Glocke wird ein eigenes Objekt auf der Karte und lässt sich einzeln im Raum platzieren">getrennt</button></div></div>
    <div class="row"><span>Gedämpft</span><input class="bb-mf" type="range" min="0" max="1" step="0.01" title="Lederkappe auf dem Hammer"><output></output></div>
    <div class="row"><span>Tempo</span><input class="bb-t" type="range" min="0.5" max="2" step="0.05"><output></output></div></div>`);
  const hh = $('.bb-hh', sec), mm = $('.bb-mm', sec), tempo = () => +$('.bb-t', sec).value || 1;
  const show = () => {
    $$('[data-a]', sec).forEach(b => b.classList.toggle('on', b.dataset.a === st.a));
    const step = ['voll', 'schlaege'].includes(st.a) ? 'hr' : st.a === 'trauer' ? 'cnt' : null;
    $('.bb-step', sec).hidden = !step; $('.bb-time', sec).hidden = st.a !== 'uhr'; $('.bb-par', sec).hidden = !step && st.a !== 'uhr';
    if (step) { $('.bb-sl', sec).textContent = step === 'hr' ? 'Stunde' : 'Schläge';
      $('.bb-sv', sec).textContent = step === 'hr' ? st.hr + ' Uhr' : st.cnt || 'bis Stopp'; }
    $('.bb-info', sec).textContent = bbInfo(st, tempo());
  };
  sec._show = show;
  hh.value = st.hh; mm.value = st.mm;
  $$('[data-a]', sec).forEach(b => { b.onclick = () => { st.a = b.dataset.a; show(); }; b.ondblclick = () => $('.bb-go', sec).click(); });
  const stepBy = d => { if (st.a === 'trauer') st.cnt = Math.max(0, Math.min(99, st.cnt + d)); else st.hr = (st.hr - 1 + d + 12) % 12 + 1; show(); };
  $('.bb-dn', sec).onclick = () => stepBy(-1); $('.bb-up', sec).onclick = () => stepBy(1);
  hh.oninput = mm.oninput = () => { st.hh = Math.max(0, Math.min(23, +hh.value || 0)); st.mm = Math.max(0, Math.min(59, +mm.value || 0)); show(); };
  $('.bb-go', sec).onclick = () => send(`/obj/${id}/bigben`, 'play', st.a, st.a === 'trauer' ? st.cnt : st.a === 'uhr' ? st.hh : st.hr, st.a === 'uhr' ? st.mm : 0);
  $('.bb-stop', sec).onclick = () => send(`/obj/${id}/bigben`, 'stop');
  $('.bb-damp', sec).onclick = () => send(`/obj/${id}/bigben`, 'damp');
  $$('.bb-bell', sec).forEach(b => b.onclick = () => send(`/obj/${id}/bigben`, 'strike', +b.dataset.b));
  $$('[data-m]', sec).forEach(b => b.onclick = () => send(`/obj/${id}/bigben`, 'mode', b.dataset.m));
  $$('[data-s]', sec).forEach(b => b.onclick = () => send(`/obj/${id}/bigben`, 'split', +b.dataset.s));
  const orb = on => send(`/obj/${id}/bigben`, 'orbit', on, +$('.bb-or', sec).value, +$('.bb-ov', sec).value);
  $$('[data-o]', sec).forEach(b => b.onclick = () => orb(+b.dataset.o));
  $('.bb-or', sec).oninput = e => { e.target.nextElementSibling.textContent = e.target.value + ' m'; if (S.bigbens.get(id)?.orbit) orb(1); };
  $('.bb-ov', sec).oninput = e => { e.target.nextElementSibling.textContent = e.target.value + ' °/s'; if (S.bigbens.get(id)?.orbit) orb(1); };
  $('.bb-mf', sec).oninput = e => { send(`/obj/${id}/bigben`, 'muffle', +e.target.value); e.target.nextElementSibling.textContent = Math.round(e.target.value * 100) + ' %'; };
  $('.bb-t', sec).oninput = e => { send(`/obj/${id}/bigben`, 'tempo', +e.target.value); e.target.nextElementSibling.textContent = (+e.target.value).toFixed(2) + '×'; show(); };
  $('.bb-mf', sec).value = L ? L.muffle : 0; $('.bb-t', sec).value = L ? L.tempo : 1;
  show();
  return sec;
}
function updBigben(root, id) {
  const L = S.bigbens.get(id), sec = $('.bigben', root); if (!L || !sec) return;
  for (const [c, k, f] of [['.bb-mf', 'muffle', v => Math.round(v * 100) + ' %'], ['.bb-t', 'tempo', v => (+v).toFixed(2) + '×']]) {
    const inp = $(c, sec); if (document.activeElement !== inp) { inp.value = L[k]; inp.nextElementSibling.textContent = f(L[k]); } }
  const noSmp = L.has === 0, mode = BB_MODES.find(m => m[0] === L.mode) || BB_MODES[0];
  $$('[data-m]', sec).forEach(b => { b.classList.toggle('on', b.dataset.m === mode[0]); b.disabled = noSmp && b.dataset.m !== 'synth'; });
  $$('[data-o]', sec).forEach(b => b.classList.toggle('on', (+b.dataset.o) === (L.orbit ? 1 : 0)));
  for (const [c, v, u] of [['.bb-or', L.orbitR, ' m'], ['.bb-ov', L.orbitV, ' °/s']]) {
    const inp = $(c, sec); if (document.activeElement !== inp) { inp.value = v; inp.nextElementSibling.textContent = v + u; } }
  $$('[data-s]', sec).forEach(b => b.classList.toggle('on', (+b.dataset.s) === (L.split ? 1 : 0)));
  $('.bb-mhint', sec).textContent = noSmp ? 'Aufnahmen fehlen – tools/bigben_model.py ausführen, dann Engine neu starten.' : mode[2];
  $('.bb-st', sec).innerHTML = L.running ? `<i class="bb-dot"></i>${L.clock ? esc(L.clock) : 'läutet'}` : '';
  $('.bb-go', sec).classList.toggle('run', !!L.running);
  if (sec._show) sec._show();
}
on('bbstrike', ({id, bell}) => {   // Glocke leuchtet auf, wenn die Engine sie anschlägt
  const b = $(`.bigben[data-id="${CSS.escape(String(id))}"] .bb-bell[data-b="${bell}"]`, box); if (!b) return;
  b.classList.remove('hit'); void b.offsetWidth; b.classList.add('hit');
});

// ---------- Aufbau je Auswahl
function build() {
  box.innerHTML = '';
  const s = S.sel;
  if (!s || key === 'gone') return buildScene();
  if (s.kind === 'obj') return buildObj(S.objs.get(s.id));
  if (s.kind === 'node') return buildNode(node(s.id));
  if (s.kind === 'spk') return buildSpk(s.id);
  if (s.kind === 'zone') return buildZone(s.id);
  if (s.kind === 'listener') return buildListener();
}
function update() {
  const s = S.sel;
  if (!s) { updSliders(box, 'rp', ROOM_PARAMS, 'room', k => S.room.p[k]); updFx(box, 'room');
    $$('#roomSeg button').forEach(b => b.classList.toggle('on', b.dataset.n === S.room.name)); return; }
  if (s.kind === 'obj') {
    const o = S.objs.get(s.id); if (!o) return;
    updSliders(box, 'op', PARAMS, 'obj:' + o.id, k => o[k]);
    const drv = driver(o.id, 'pos');
    $$('.xy input', box).forEach(inp => { if (document.activeElement !== inp) inp.value = (+o[inp.dataset.a]).toFixed(1); inp.disabled = !!drv; });
    const m = $('.mute', box); if (m) m.classList.toggle('on', o.mute);
    if (drv) updNodeForm($('.motion', box), drv);
    updFx(box, 'obj:' + o.id); updLoco(box, o.id); updBigben(box, o.id);
  }
  if (s.kind === 'node') { const n = node(s.id); if (n) { updNodeForm(box, n); if (n.type === 'fxchain') updFx(box, 'ag:' + n.id); } }
  if (s.kind === 'spk' && !S.setup) {
    const i = S.speakers.findIndex(sp => sp.n === s.id); if (i < 0) return;
    $('.t', box)?.classList.toggle('on', !!S.spk.test[i]); $('.m', box)?.classList.toggle('on', !!S.spk.mute[i]);
    const tr = $('.tr', box); if (tr) { if (document.activeElement !== tr) tr.value = S.spk.trim[i] || 0; tr.nextElementSibling.textContent = (+(S.spk.trim[i] || 0)).toFixed(1) + ' dB'; }
  }
  if (S.setup && S.draft) $$('[data-d]', box).forEach(inp => { if (document.activeElement !== inp) { const v = inp._get(); if (v !== undefined) inp.value = v; } });
}

function buildScene() {
  box.appendChild(h(`<div class="phead"><h2>Szene <span class="sub">${esc(S.meta.scene && S.meta.scene !== 'none' ? S.meta.scene : 'ohne Namen')}</span></h2></div>`));
  const sec = h(`<div class="sec"><h3>Raum / Hall</h3><div class="btns" id="roomSeg" style="margin-bottom:8px">${S.rooms.map(r => `<button class="sm" data-n="${esc(r)}">${esc(r)}</button>`).join('')}</div>
    ${Object.entries(ROOM_PARAMS).map(([k, sp]) => sliderRow(sp, k, 'rp')).join('')}
    <div class="row wide" style="margin-top:6px"><span>Als Raum</span><span style="display:flex;gap:4px"><input type="text" class="rname" placeholder="Name" style="flex:1"><button class="sm rsave" title="Aktuelle Werte als Raum-Preset speichern">Speichern</button></span></div></div>`);
  $$('#roomSeg button', sec).forEach(b => b.onclick = () => send('/room/preset', b.dataset.n));
  bindSliders(sec, 'rp', ROOM_PARAMS, 'room', (k, v) => send('/room/set', k, v), k => S.room.p[k]);
  $('.rsave', sec).onclick = () => { const n = clean($('.rname', sec).value); if (!n) return $('.rname', sec).focus(); send('/room/save', n); toast(`Raum „${n}“ gespeichert`); };
  box.appendChild(sec);
  box.appendChild(fxSection('room', 'Hall-Plugins (VST3)'));
  box.appendChild(h(`<div class="sec"><h3>Kurz erklärt</h3><div class="note">Ein Objekt wählen (Karte oder Liste), um Pegel, Klang, Bewegung und Effekte einzustellen.<br><br>
    <b>◆</b> neben einem Regler legt eine Kurve in der Timeline an. <b>Bewegung</b> lässt ein Objekt einen Pfad abfahren, kreisen oder zufällig springen – alles läuft als Endlosschleife und erscheint auch im Graph.</div></div>`));
}

function buildObj(o) {
  if (!o) return buildScene();
  const mic = o.kind === 'mic', tg = 'obj:' + o.id, drv = mic ? null : driver(o.id, 'pos');
  const head = h(`<div class="phead"><i class="dot" style="background:${objColor(o)}"></i><h2>${esc(o.id)} <span class="sub">${mic ? 'Mikroport' : esc(srcName(o.src))}${MODES[o.smode] && !mic ? ' · ' + MODES[o.smode] : ''}</span></h2>
    ${o.trig ? '<button class="sm trig" title="Jetzt auslösen">▶</button>' : ''}<button class="sm mute" title="Stumm">M</button><button class="sm ghost del" title="Entfernen (blendet 2 s aus)">✕</button></div>`);
  const t = $('.trig', head); if (t) t.onclick = () => send(`/obj/${o.id}/trigger`);
  $('.mute', head).onclick = () => send(`/obj/${o.id}/mute`, S.objs.get(o.id).mute ? 0 : 1);
  $('.del', head).onclick = () => { removeObjLinks(o.id); commit(); send(`/obj/${o.id}/remove`, 2); select(null); };
  box.appendChild(head);

  const pos = h(`<div class="sec"><h3>Position</h3><div class="row wide xy"><span>x / y</span><span style="display:flex;gap:4px;align-items:center">
      <input type="number" class="num" data-a="x" step="0.5" style="width:64px" title="quer: 0 = Mitte, + = rechts"><input type="number" class="num" data-a="y" step="0.5" style="width:64px" title="Tiefe: 0 = Bühnenkante, + = ins Publikum"><span class="dim">m</span></span></div>
    ${mic ? '' : `<div class="row wide"><span>Bewegung</span><select class="mot"><option value="">fest (von Hand)</option>${Object.entries(MOTION).map(([k, n]) => `<option value="${k}" ${drv && drv.type === k ? 'selected' : ''}>${n}</option>`).join('')}
      ${drv && !MOTION[drv.type] ? `<option selected value="${drv.type}">vom Graphen (${NODES[drv.type].name})</option>` : ''}</select></div><div class="motion"></div>`}</div>`);
  $$('.xy input', pos).forEach(inp => inp.onchange = () => { const q = S.objs.get(o.id); send(objPath(q) + '/pos', inp.dataset.a === 'x' ? +inp.value : q.x, inp.dataset.a === 'y' ? +inp.value : q.y); });
  if (!mic) {
    $('.mot', pos).onchange = e => { setMotion(S.objs.get(o.id), e.target.value); };
    if (drv) {
      const m = $('.motion', pos);
      m.appendChild(nodeForm(drv));
      const tip = {path: 'Punkte auf der Karte ziehen · Doppelklick auf die Linie = neuer Punkt · Rechtsklick = Punkt löschen', randpos: o.trig ? 'Bei jedem Sprung wird der Klang ausgelöst.' : '',
        orbit: 'Mittelpunkt und Radien auf der Karte ziehen.', wander: 'Mittelpunkt und Radius auf der Karte ziehen.'}[drv.type];
      if (tip) m.appendChild(h(`<div class="note">${tip}</div>`));
    }
  }
  box.appendChild(pos);

  const hide = k => (k === 'density' && (mic || o.src === 'src_loco' || ['loop', 'oneshot', 'input'].includes(o.smode) || (o.smode === 'synth' && o.trig)))
    || (k === 'pitch' && ['synth', 'input'].includes(o.smode)) || (mic && k !== 'gain');
  const snd = h(`<div class="sec"><h3>Pegel &amp; Klang</h3>${Object.entries(PARAMS).filter(([k]) => !hide(k)).map(([k, sp]) => sliderRow(sp, k, 'op', !mic)).join('')}</div>`);
  bindSliders(snd, 'op', PARAMS, tg, (k, v) => k === 'gain' ? send(objPath(o) + '/gain', v, 0.1) : send(`/obj/${o.id}/${k}`, v), k => S.objs.get(o.id)?.[k]);
  box.appendChild(snd);
  if (!mic) box.appendChild(fxSection(tg, 'Effekte (VST3)'));
  if (o.src === 'src_loco') box.appendChild(locoSection(o.id));
  if (o.src === 'src_bigben') box.appendChild(bigbenSection(o.id));
}

function buildNode(n) {
  if (!n) return buildScene();
  const d = NODES[n.type], to = targetLabel(n);
  const head = h(`<div class="phead"><h2>${esc(d.name)} <span class="sub">${esc(to ? '→ ' + to : 'nicht verbunden')}</span></h2><button class="sm ghost del" title="Knoten löschen">✕</button></div>`);
  $('.del', head).onclick = () => { removeNode(n.id); commit(); select(null); };
  box.appendChild(head);
  const sec = h(`<div class="sec"><h3>Einstellungen</h3></div>`);
  sec.appendChild(nodeForm(n));
  if (d.tip) sec.appendChild(h(`<div class="note">${esc(d.tip)}</div>`));
  if (d.cat === 'Ton') {
    const from = G.links.filter(l => l.to[0] === n.id && l.to[1] === 'snd').map(l => l.from[0].replace(/^obj:/, '')).map(id => node(id) ? NODES[node(id).type].name : id);
    sec.appendChild(h(`<div class="note">Ton ein: ${esc(from.join(' + ') || '– (im Graph einen „Ton aus“ hierher ziehen)')}</div>`));
  }
  if (n.type === 'curve') sec.appendChild(h(`<div class="note">${(n.p.keys || []).length} Stützpunkte – in der Timeline: Doppelklick = neuer Punkt, ziehen = verschieben, Rechtsklick = löschen, Klick auf einen Punkt = Übergang (weich / gerade / Stufe).</div>`));
  box.appendChild(sec);
  if (n.type === 'fxchain') box.appendChild(fxSection('ag:' + n.id, 'Plugins (VST3)'));
}

function draftField(label, get, set, attrs = 'type="number" step="0.1"') {
  const row = h(`<div class="row wide"><span>${label}</span><input data-d ${attrs}></div>`), inp = $('input', row);
  inp._get = get; inp.value = get() ?? ''; inp.onchange = () => { set(inp.type === 'number' ? +inp.value : inp.value); emit('draft'); };
  return row;
}
function buildSpk(name) {
  if (S.setup && S.draft) {
    const sp = S.draft.speakers.find(x => x.name === name); if (!sp) return buildScene();
    const i = S.draft.speakers.indexOf(sp);
    const head = h(`<div class="phead"><h2>Lautsprecher <span class="sub">Ausgang ${i + 1}</span></h2><button class="sm ghost del" title="Lautsprecher entfernen">✕</button></div>`);
    $('.del', head).onclick = () => { S.draft.speakers.splice(i, 1); select(null); emit('draft'); };
    const sec = h(`<div class="sec"></div>`);
    sec.appendChild(draftField('Name', () => sp.name, v => { sp.name = v.replace(/[^A-Za-z0-9_]/g, '').slice(0, 8) || sp.name; S.sel = {kind: 'spk', id: sp.name}; }, 'type="text" maxlength="8"'));
    const role = h(`<div class="row wide"><span>Rolle</span><select>${Object.entries(ROLES).map(([k, v]) => `<option value="${k}" ${k === sp.role ? 'selected' : ''}>${v}</option>`).join('')}</select></div>`);
    $('select', role).onchange = e => { sp.role = e.target.value; emit('draft'); };
    sec.appendChild(role);
    sec.appendChild(draftField('x quer (m)', () => sp.x, v => sp.x = v)); sec.appendChild(draftField('y tief (m)', () => sp.y, v => sp.y = v));
    sec.appendChild(h(`<div class="note">Front/Delay/Surround tragen die Klangobjekte, Frontfills nur die Mikroports, Sub den Tiefbass. Name, Rolle oder Anzahl ändern → Engine startet neu (~10 s).</div>`));
    box.append(head, sec); return;
  }
  const i = S.speakers.findIndex(sp => sp.n === name); if (i < 0) return buildScene();
  const sp = S.speakers[i];
  box.appendChild(h(`<div class="phead"><h2>Lautsprecher ${esc(sp.n)} <span class="sub">Ausgang ${i + 1} · ${ROLES[sp.r] || sp.r}</span></h2></div>`));
  const sec = h(`<div class="sec"><h3>Einmessen</h3><div class="btns"><button class="t" title="Rosa Rauschen (gepulst) nur auf diesem Lautsprecher">Testrauschen</button><button class="m">Stumm</button></div>
    <div class="row" style="margin-top:8px"><span>Trim</span><input class="tr" type="range" min="-24" max="12" step="0.5"><output></output><i></i></div>
    <div class="note">Position ${sp.x} / ${sp.y} m – verschieben unter „Einrichten“.</div></div>`);
  $('.t', sec).onclick = () => send(`/spk/${sp.n}/test`, S.spk.test[i] ? 0 : 1);
  $('.m', sec).onclick = () => send(`/spk/${sp.n}/mute`, S.spk.mute[i] ? 0 : 1);
  $('.tr', sec).oninput = e => send(`/spk/${sp.n}/trim`, +e.target.value);
  box.appendChild(sec);
}
function buildZone(id) {
  const z = S.setup && S.draft && S.draft.zones.find(x => x.id === id); if (!z) return buildScene();
  const head = h(`<div class="phead"><h2>Zone <span class="sub">${ZKIND[z.kind]}</span></h2><button class="sm ghost del" title="Zone entfernen">✕</button></div>`);
  $('.del', head).onclick = () => { S.draft.zones = S.draft.zones.filter(x => x !== z); select(null); emit('draft'); };
  const sec = h(`<div class="sec"></div>`);
  sec.appendChild(draftField('Name', () => z.name, v => z.name = v, 'type="text" maxlength="30"'));
  const kind = h(`<div class="row wide"><span>Art</span><select>${Object.entries(ZKIND).map(([k, v]) => `<option value="${k}" ${k === z.kind ? 'selected' : ''}>${v}</option>`).join('')}</select></div>`);
  $('select', kind).onchange = e => { z.kind = e.target.value; emit('draft'); };
  sec.appendChild(kind);
  [['x', 'links (m)'], ['y', 'vorn (m)'], ['w', 'Breite (m)'], ['h', 'Tiefe (m)']].forEach(([k, n]) => sec.appendChild(draftField(n, () => z[k], v => z[k] = (k === 'w' || k === 'h') ? Math.max(0.5, v) : v)));
  sec.appendChild(h(`<div class="note">Die Mitte der (ersten) Bühne ist der Zeitbezug für Atmos und Hall. Publikum und Gelände dienen der Orientierung.</div>`));
  box.append(head, sec);
}
function buildListener() {
  if (!(S.setup && S.draft)) return buildScene();
  box.appendChild(h(`<div class="phead"><h2>Hörbezugspunkt</h2></div>`));
  const sec = h(`<div class="sec"></div>`), L = S.draft;
  sec.appendChild(draftField('x quer (m)', () => L.listener[0], v => L.listener = [v, L.listener[1]]));
  sec.appendChild(draftField('y tief (m)', () => L.listener[1], v => L.listener = [L.listener[0], v]));
  sec.appendChild(h(`<div class="note">Von hier aus rechnet die Engine Entfernung, Pegel und Luftdämpfung der Objekte – üblich ist die Mitte des Publikums. Wird beim nächsten Engine-Start wirksam.</div>`));
  box.appendChild(sec);
}
render();
