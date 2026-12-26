// Linke Seitenleiste: Objekte (Mischer) · Klänge · Abläufe · Einrichten (Zonen, Lautsprecher, Geräte)
import { S, $, $$, h, on, emit, send, esc, select, objColor, objPath, srcName, api, toast, clean, MODES, loadLayout } from './core.js';
import { G, linkInto, removeObjLinks, commit } from './graphdoc.js';
import { viewCenter, view, fit, hint } from './map.js';

const box = $('#side');
let built = '', libFilter = '', libQuery = '', preAudio = null, preId = null;

export function setTab(tab) {
  if (S.sideTab === tab && !document.body.classList.contains('noside')) { document.body.classList.add('noside'); tab = S.sideTab; }
  else document.body.classList.remove('noside');
  const wasSetup = S.setup;
  S.sideTab = tab; S.setup = tab === 'setup' && !document.body.classList.contains('noside');
  if (S.setup && !wasSetup) { S.draft = JSON.parse(JSON.stringify(S.layout || {zones: [], speakers: [], listener: [0, 24]})); S.draftDirty = false; loadAudio(); }
  if (!S.setup && wasSetup) { S.draft = null; if (S.sel && ['zone', 'listener'].includes(S.sel.kind)) select(null); }
  $$('#rail button').forEach(b => b.classList.toggle('on', b.dataset.tab === tab && !document.body.classList.contains('noside')));
  built = ''; render(); hint(); emit('setup');
}
$$('#rail button').forEach(b => b.onclick = () => setTab(b.dataset.tab));

on('objs sel setup show graph', render);
on('draft', () => { S.draftDirty = true; if (S.sideTab === 'setup') { built = ''; render(); } });
on('audio', () => { if (S.sideTab === 'setup') { built = ''; render(); } });

function render() {
  if (document.body.classList.contains('noside')) return;
  ({objs: renderObjs, lib: renderLib, seq: renderSeq, setup: renderSetup})[S.sideTab]();
}
const frame = (k, title, extra = '') => { if (built === k) return false; built = k;
  box.innerHTML = `<div class="phead"><h2>${title}</h2>${extra}</div><div class="pbody"></div>`; return true; };

// ---------- Objekte
function renderObjs() {
  const ids = [...S.objs.keys()];
  const groups = G.nodes.filter(n => n.type === 'filter');
  const gkey = groups.map(n => n.id + ':' + (n.p?.name || '') + ':' + members(n.id).join('+')).join(',');
  if (frame('objs|' + ids.join(',') + '|' + ids.map(i => S.objs.get(i).trig).join('') + '|' + gkey, `Objekte <span class="sub">${ids.length}</span>`, '<button class="sm addb">＋ Klang</button>')) {
    $('.addb', box).onclick = () => setTab('lib');
    const body = $('.pbody', box);
    if (!ids.length) body.innerHTML = `<div class="empty">Die Szene ist leer.<br><br>Unter <b>Klänge</b> einen Klang wählen und auf die Karte ziehen – oder oben eine Szene laden.</div>`;
    for (const n of groups) body.appendChild(groupRow(n));
    for (const id of ids) {
      const o = S.objs.get(id), mic = o.kind === 'mic';
      const row = h(`<div class="orow" data-id="${esc(id)}"><i class="dot" style="background:${objColor(o)}"></i>
        <div class="nm">${esc(id)} <span class="mv"></span><small>${mic ? 'Mikroport' : esc(srcName(o.src))}</small></div>
        <input type="range" min="-60" max="24" step="0.5" title="Pegel">
        <div class="acts">${o.trig ? '<button class="sm t" title="Auslösen">▶</button>' : ''}<button class="sm m" title="Stumm">M</button></div></div>`);
      row.onclick = e => { if (!e.target.closest('input,button')) select({kind: 'obj', id}); };
      $('input', row).oninput = e => send(objPath(o) + '/gain', +e.target.value, 0.1);
      $('.m', row).onclick = () => send(`/obj/${id}/mute`, S.objs.get(id).mute ? 0 : 1);
      const t = $('.t', row); if (t) t.onclick = () => send(`/obj/${id}/trigger`);
      body.appendChild(row);
    }
  }
  $$('.orow.grp', box).forEach(row => {
    const n = G.nodes.find(x => x.id === row.dataset.g); if (!n) return;
    const p = n.p || {}, key = linkInto(n.id, 'gain') ? 'trim' : 'gain', inp = $('input', row);
    row.classList.toggle('muted', !!p.mute); $('.m', row).classList.toggle('on', !!p.mute);
    if (document.activeElement !== inp) inp.value = p[key] ?? 0;
    inp.title = `${key === 'trim' ? 'Trim zum Graphen' : 'Pegel'} ${(+(p[key] ?? 0)).toFixed(1)} dB`;
  });
  $$('.orow:not(.grp)', box).forEach(row => {
    const o = S.objs.get(row.dataset.id); if (!o) return;
    row.classList.toggle('sel', !!S.sel && S.sel.kind === 'obj' && S.sel.id === o.id);
    row.classList.toggle('muted', o.mute); $('.m', row).classList.toggle('on', o.mute);
    const inp = $('input', row); if (document.activeElement !== inp) inp.value = o.gain;
    inp.title = `Pegel ${(+o.gain).toFixed(1)} dB`;
    $('.mv', row).textContent = linkInto('obj:' + o.id, 'pos') ? '↝' : '';
  });
}

// Gruppen = Knoten „Filter / Pegel“: Fader stellt den Pegel (verbunden: Trim dazu), M stumm, Doppelklick benennt.
// Alles im Graph-Dokument (wie in der App).
function members(id) {
  return G.links.filter(l => l.to[0] === id && l.to[1] === 'snd').map(l => String(l.from[0]).replace(/^obj:/, ''));
}
function groupRow(n) {
  const name = n.p?.name || 'Gruppe ' + n.id, m = members(n.id);
  const row = h(`<div class="orow grp" data-g="${esc(n.id)}" title="Doppelklick: umbenennen"><i class="dot" style="background:#8a8a88;border-radius:2px"></i>
    <div class="nm"><b>${esc(name)}</b><small>${m.length ? esc(m.join(', ')) : 'leer'}</small></div>
    <input type="range" min="-60" max="24" step="0.5">
    <div class="acts"><button class="sm m" title="Gruppe stumm">M</button></div></div>`);
  const p = () => (n.p ||= {});
  $('input', row).oninput = e => { p()[linkInto(n.id, 'gain') ? 'trim' : 'gain'] = +e.target.value; commit(); };
  $('.m', row).onclick = () => { p().mute = !p().mute; if (!p().mute) Reflect.deleteProperty(p(), 'mute'); commit(true); };
  $('.nm', row).ondblclick = () => {
    const r = prompt('Name der Gruppe', n.p?.name || ''); if (r === null) return;
    if (r.trim()) p().name = r.trim(); else Reflect.deleteProperty(p(), 'name');
    commit(true);
  };
  return row;
}

// ---------- Klänge
function addSrc(def) {
  const [cx, cy] = viewCenter(), j = () => (Math.random() - 0.5) * view.span * 0.12;
  send('/add', def, +(cx + j()).toFixed(1), +(cy + j()).toFixed(1), 0);
  toast('Objekt angelegt – auf der Karte an seinen Platz ziehen');
}
function preview(id, btn) {
  if (preAudio) { preAudio.pause(); preAudio = null; $$('.pre.on').forEach(b => b.classList.remove('on')); if (preId === id) { preId = null; return; } }
  preId = id; preAudio = new Audio(`/lib/${id}/01.wav`); preAudio.volume = 0.6; btn.classList.add('on');
  preAudio.onended = () => { btn.classList.remove('on'); preAudio = null; preId = null; };
  preAudio.play().catch(() => btn.classList.remove('on'));
}
function renderLib() {
  if (!frame('lib|' + S.sources.length + '|' + S.inputs, 'Klänge')) return;
  const body = $('.pbody', box);
  body.innerHTML = `<div class="sec"><input class="search" type="text" placeholder="Suchen …" value="${esc(libQuery)}">
    <div class="chips">${[['', 'Alle'], ...Object.entries(MODES).filter(([k]) => k !== 'input')].map(([k, n]) => `<button data-f="${k}" class="${libFilter === k ? 'on' : ''}">${n}</button>`).join('')}</div></div>
    <div class="list"></div>
    <div class="sec"><h3>Externer Eingang <span class="grow"></span></h3>
      <div class="row wide"><span>Kanal</span><span style="display:flex;gap:4px"><select class="inch">${Array.from({length: S.inputs}, (_, i) => `<option>${i + 1}</option>`).join('')}</select>
      <select class="inst"><option value="0">mono</option><option value="1">stereo (+ nächster)</option></select><button class="sm inadd">＋</button></span></div>
      <div class="note">Live-Ton von einem Gerät, Programm oder JACK-Client als Objekt im Raum. Zuordnung der Eingänge: Einrichten → Geräte.</div></div>
    <div id="drop"><b>Aufnahme importieren</b> – Datei hierher ziehen oder <input id="upfile" type="file" accept="audio/*,video/*" multiple style="width:100%;margin-top:4px">
      <div class="frm"><input id="upname" type="text" placeholder="Name (sonst Dateiname)">
        <select id="upmode" title="Wie die Aufnahme gespielt wird"><option value="loop">Schleife (Atmo)</option><option value="textur">Textur (Granular-Teppich)</option><option value="scatter">Streuung (Einzelereignisse)</option><option value="oneshot">Einzelton (auf Auslösen)</option></select>
        <label title="Lange Aufnahme automatisch in Einzelereignisse zerlegen"><input id="upslice" type="checkbox"> zerlegen</label><input id="uplic" type="text" placeholder="Lizenz / Urheber"></div>
      <div id="upmsg"></div></div>`;
  const fill = () => {
    const l = $('.list', body); l.innerHTML = '';
    const hits = S.sources.filter(s => (!libFilter || s.mode === libFilter) && s.name.toLowerCase().includes(libQuery.toLowerCase()));
    if (!hits.length) l.innerHTML = '<div class="empty">Nichts gefunden.</div>';
    for (const s of hits) {
      const lib = s.def.startsWith('lib:'), id = s.def.slice(4);
      const row = h(`<div class="lrow"><span class="nm" draggable="true" title="Auf die Karte ziehen">${esc(s.name)}</span><span class="badge">${MODES[s.mode] || s.mode}</span>
        ${lib ? '<button class="sm ghost pre" title="Vorhören (über den Browser)">♪</button>' : '<i></i>'}<button class="sm add" title="In die Szene (Mitte der Ansicht)">＋</button></div>`);
      $('.nm', row).ondragstart = e => { e.dataTransfer.setData('text/sc80-src', s.def); e.dataTransfer.effectAllowed = 'copy'; };
      $('.add', row).onclick = () => addSrc(s.def);
      if (lib) { $('.pre', row).onclick = e => preview(id, e.currentTarget);
        row.oncontextmenu = async e => { e.preventDefault(); if (confirm(`„${s.name}“ aus der Bibliothek löschen?`)) await api('/libdel?id=' + encodeURIComponent(id), '').catch(er => toast(er.message, 1)); }; row.title = 'Rechtsklick: aus der Bibliothek löschen'; }
      l.appendChild(row);
    }
  };
  fill();
  $('.search', body).oninput = e => { libQuery = e.target.value; fill(); };
  $$('.chips button', body).forEach(b => b.onclick = () => { libFilter = b.dataset.f; $$('.chips button', body).forEach(x => x.classList.toggle('on', x === b)); fill(); });
  $('.inadd', body).onclick = () => { const ch = +$('.inch', body).value; addSrc('in:' + ch + ($('.inst', body).value === '1' ? '+' + (ch + 1) : '')); };
  $('#upfile').onchange = e => { if (e.target.files.length) upload([...e.target.files]); };
}
export async function upload(files) {
  if (S.sideTab !== 'lib' || document.body.classList.contains('noside')) setTab('lib');
  const msg = $('#upmsg'); let n = 0;
  for (const f of files) {
    msg.className = ''; msg.textContent = `Importiere ${f.name} …`;
    const q = new URLSearchParams({file: f.name, name: files.length === 1 ? $('#upname').value.trim() : '', mode: $('#upmode').value, slice: $('#upslice').checked ? '1' : '0', license: $('#uplic').value.trim()});
    try { const j = await api('/upload?' + q, f); n++; msg.className = 'ok'; msg.textContent = `„${j.name}“ importiert: ${j.files.length} Datei(en), ${j.seconds} s`; }
    catch (e) { msg.className = 'err'; msg.textContent = `${f.name}: ${e.message}`; return; }
  }
  if (n > 1) msg.textContent = `${n} Aufnahmen importiert`;
}

// ---------- Abläufe
function renderSeq() {
  if (!frame('seq|' + S.seqs.join(',') + '|' + S.show.seqRec + '|' + S.show.running.join(','), 'Abläufe')) return;
  const body = $('.pbody', box);
  body.innerHTML = `<div class="sec"><div class="note">Ein Ablauf zeichnet Bewegungen, Regler und Szenenwechsel mit ihrer Zeit auf. Abspielen per Klick oder aus der Cue-Software: <code>/seq/run NAME</code></div>
    <div style="display:flex;gap:5px;margin-top:6px"><input class="qn" type="text" placeholder="Name" style="flex:1"><button class="rec qrec ${S.show.seqRec ? 'on' : ''}">${S.show.seqRec ? '■ Stopp (' + esc(S.show.seqRec) + ')' : '● Aufnehmen'}</button></div></div><div class="list"></div>`;
  $('.qrec', body).onclick = () => {
    if (S.show.seqRec) return send('/seq/rec', 'stop');
    const n = clean($('.qn', body).value); if (!n) return $('.qn', body).focus();
    if (S.seqs.includes(n) && !confirm(`Ablauf „${n}“ überschreiben?`)) return;
    send('/seq/rec', n);
  };
  const l = $('.list', body);
  if (!S.seqs.length) l.innerHTML = '<div class="empty">Noch keine Abläufe.</div>';
  for (const n of S.seqs) {
    const run = S.show.running.includes(n);
    const row = h(`<div class="lrow"><span class="nm" style="cursor:default">${esc(n)}</span><i></i><button class="sm ${run ? 'on' : ''}">${run ? '■' : '▶'}</button><button class="sm ghost" title="Löschen">✕</button></div>`);
    const [b, d] = $$('button', row);
    b.onclick = () => send(run ? '/seq/stop' : '/seq/run', n);
    d.onclick = () => { if (confirm(`Ablauf „${n}“ löschen?`)) send('/seq/delete', n); };
    l.appendChild(row);
  }
}

// ---------- Einrichten
export async function loadAudio() { try { S.audio = await api('/audio'); } catch (e) { S.audio = null; } emit('audio'); }
async function saveAudio(cfg) { try { S.audio = await api('/audio', cfg); toast('Verkabelung übernommen'); } catch (e) { toast(e.message, 1); } emit('audio'); }
function renderSetup() {
  const D = S.draft; if (!D) return;
  if (!frame('setup|' + JSON.stringify(D).length + '|' + D.speakers.map(s => s.name + s.role).join() + D.zones.map(z => z.id + z.name).join() + S.draftDirty + (S.sel ? S.sel.kind + S.sel.id : '') + (S.audio ? 1 : 0), 'Einrichten')) return;
  const body = $('.pbody', box), ZK = {area: 'Gelände', stage: 'Bühne', audience: 'Publikum'};
  const isSel = (k, id) => S.sel && S.sel.kind === k && S.sel.id === id ? 'sel' : '';
  body.innerHTML = `
    <div class="sec"><h3>Bühne, Publikum, Gelände <span class="grow"></span><button class="sm zadd">＋ Zone</button></h3>
      <table class="t">${D.zones.map(z => `<tr class="${isSel('zone', z.id)}" data-z="${z.id}" style="cursor:pointer"><td></td><td>${esc(z.name || ZK[z.kind])}</td><td class="dim">${ZK[z.kind]}</td><td class="dim" style="text-align:right">${z.w} × ${z.h} m</td></tr>`).join('')}</table>
      <div class="note">Auf der Karte ziehen; Ecken einer gewählten Zone ändern die Größe. Maße genau: rechts im Inspektor.</div></div>
    <div class="sec"><h3>Lautsprecher <span class="sub dim">${D.speakers.length}</span><span class="grow"></span><button class="sm sadd">＋</button></h3>
      <table class="t">${D.speakers.map((sp, i) => `<tr class="${isSel('spk', sp.name)}" data-s="${esc(sp.name)}" style="cursor:pointer"><td>${i + 1}</td><td>${esc(sp.name)}</td><td class="dim">${sp.role}</td><td class="dim" style="text-align:right">${sp.x} / ${sp.y}</td></tr>`).join('')}</table>
      <div class="note">Reihenfolge = Ausgangskanal. <a href="#" class="lsel" style="color:var(--acc)">Hörbezugspunkt</a>: ${D.listener[0]} / ${D.listener[1]} m</div></div>
    <div class="sec" id="audiosec"></div>
    <div class="sec"><h3>Engine</h3><div class="btns"><button class="restart" title="Engine neu starten, Zustand bleibt erhalten (~10 s Tonpause)">⟳ Neustart</button><button class="vscan" ${S.fxAvail ? '' : 'disabled'}>VST3 neu suchen</button><a href="classic.html" target="_blank"><button>Altes Pult</button></a></div></div>
    ${S.draftDirty ? `<div class="applybar"><span>Layout geändert</span><button class="ok on">Übernehmen</button><button class="no">Verwerfen</button></div>` : ''}`;
  $$('[data-z]', body).forEach(r => r.onclick = () => select({kind: 'zone', id: r.dataset.z}));
  $$('[data-s]', body).forEach(r => r.onclick = () => select({kind: 'spk', id: r.dataset.s}));
  $('.lsel', body).onclick = e => { e.preventDefault(); select({kind: 'listener', id: 0}); };
  $('.zadd', body).onclick = () => { const [cx, cy] = viewCenter(); let i = 1; while (D.zones.some(z => z.id === 'z' + i)) i++;
    D.zones.push({id: 'z' + i, kind: 'audience', name: 'Publikum ' + i, x: +(cx - 5).toFixed(1), y: +(cy - 5).toFixed(1), w: 10, h: 10}); select({kind: 'zone', id: 'z' + i}); emit('draft'); };
  $('.sadd', body).onclick = () => { const [cx, cy] = viewCenter(); let i = D.speakers.length + 1; while (D.speakers.some(s => s.name === 'LS' + i)) i++;
    D.speakers.push({name: 'LS' + i, x: +cx.toFixed(1), y: +cy.toFixed(1), role: 'surr'}); select({kind: 'spk', id: 'LS' + i}); emit('draft'); };
  $('.restart', body).onclick = () => { if (confirm('Engine neu starten? Der Ton setzt ca. 10 s aus, der Zustand wird wiederhergestellt.')) send('/engine/restart'); };
  $('.vscan', body).onclick = () => { send('/vst/scan'); toast('Suche läuft …'); };
  const ok = $('.ok', body);
  if (ok) {
    ok.onclick = async () => {
      const sig = d => d.speakers.map(s => s.name + ':' + s.role).join();
      if (sig(D) !== sig(S.layout) && !confirm('Anzahl, Namen oder Rollen der Lautsprecher haben sich geändert – die Engine startet neu (~10 s Tonpause). Fortfahren?')) return;
      try { const r = await api('/layout', D); S.layout = r.layout; S.draft = JSON.parse(JSON.stringify(r.layout)); S.draftDirty = false; toast(r.restart ? 'Gespeichert – Engine startet neu' : 'Layout übernommen'); emit('layout'); emit('audio'); }
      catch (e) { toast(e.message, 1); }
    };
    $('.no', body).onclick = () => { S.draft = JSON.parse(JSON.stringify(S.layout)); S.draftDirty = false; select(null); emit('layout'); emit('audio'); };
  }
  renderAudio($('#audiosec'));
}
function renderAudio(sec) {
  const A = S.audio;
  if (!A) { sec.innerHTML = '<h3>Geräte</h3><div class="note">Lade …</div>'; return; }
  if (A.backend === 'off') { sec.innerHTML = '<h3>Geräte</h3><div class="note">Ohne Tonausgabe gestartet (--dummy).</div>'; return; }
  const cfg = A.cfg, opt = (list, cur, extra = '') => extra + list.map(s => `<option value="${esc(s.node)}" ${s.node === cur ? 'selected' : ''}>${esc(s.label)} (${s.ports.length} Kan.)</option>`).join('');
  const main = A.sinks.find(s => s.node === cfg.main.node), nSpk = A.speakers || S.speakers.length;
  const ports = A.sources.flatMap(s => s.ports.map(p => ({id: p, label: `${s.label} · ${p.split(':').pop()}`, kind: s.kind})));
  const used = Object.keys(cfg.inputs || {}).map(Number), rows = [...new Set([...used, 1, 2])].sort((a, b) => a - b);
  sec.innerHTML = `<h3>Geräte <span class="sub dim">${A.backend === 'pw' ? 'PipeWire' : 'JACK'}</span><span class="grow"></span><button class="sm ghost rel" title="Geräteliste neu lesen">↻</button></h3>
    ${A.engine ? '' : '<div class="note" style="color:var(--red)">Engine nicht gefunden – läuft sie?</div>'}
    <div class="row wide"><span title="Ausgänge 1…n in Lautsprecher-Reihenfolge">Lautsprecher</span><select class="amain">${opt(A.sinks, cfg.main.node, '<option value="">– nicht verbunden –</option>')}</select></div>
    ${main ? `<div class="row wide"><span>ab Kanal</span><span><input class="num aoff" type="number" min="1" max="${main.ports.length}" value="${(cfg.main.offset || 0) + 1}"> <span class="dim">${Math.min(nSpk, main.ports.length - (cfg.main.offset || 0))} von ${nSpk} Lautsprechern</span></span></div>` : ''}
    ${main && main.ports.length < nSpk ? `<div class="note">Das Gerät hat nur ${main.ports.length} Kanäle – es spielen nur die ersten Lautsprecher. Zum Arbeiten ohne Anlage das Vorhören nutzen.</div>` : ''}
    <div class="row wide"><span title="Kopfhörer-Abbild der Anlage vom Abhörplatz 🎧 aus">Vorhören</span><select class="amon">${opt(A.sinks, cfg.monitor.node, `<option value="">– aus –</option><option value="@default" ${cfg.monitor.node === '@default' ? 'selected' : ''}>Standard-Ausgabe</option>`)}</select></div>
    <h3 style="margin-top:10px">Eingänge <span class="grow"></span><button class="sm inmore" title="Weiteren Eingang belegen">＋</button></h3>
    ${rows.map(n => `<div class="row wide"><span>Eingang ${n}</span><select class="ain" data-n="${n}"><option value="">–</option>${ports.map(p => `<option value="${esc(p.id)}" ${cfg.inputs[n] === p.id ? 'selected' : ''}>${esc(p.label)}</option>`).join('')}
      ${cfg.inputs[n] && !ports.some(p => p.id === cfg.inputs[n]) ? `<option selected value="${esc(cfg.inputs[n])}">${esc(cfg.inputs[n])} (nicht da)</option>` : ''}</select></div>`).join('')}
    <div class="note">Quellen sind Aufnahmegeräte und laufende Programme (Player, DAW, JACK-Clients). Als Objekt in die Szene: Klänge → Externer Eingang.</div>
    <label class="note" style="display:flex;gap:6px;align-items:center"><input type="checkbox" class="aman" ${cfg.manage ? 'checked' : ''}> Verkabelung automatisch halten (aus = von Hand, z. B. qjackctl)</label>`;
  const push = () => saveAudio(cfg);
  $('.amain', sec).onchange = e => { cfg.main = {node: e.target.value, offset: 0}; push(); };
  const off = $('.aoff', sec); if (off) off.onchange = () => { cfg.main.offset = Math.max(0, +off.value - 1); push(); };
  $('.amon', sec).onchange = e => { cfg.monitor = {node: e.target.value}; push(); };
  $$('.ain', sec).forEach(s => s.onchange = () => { if (s.value) cfg.inputs[s.dataset.n] = s.value; else delete cfg.inputs[s.dataset.n]; push(); });
  $('.aman', sec).onchange = e => { cfg.manage = e.target.checked; push(); };
  $('.rel', sec).onclick = loadAudio;
  $('.inmore', sec).onclick = () => { let n = 1; while (rows.includes(n)) n++; if (n > S.inputs) return; cfg.inputs[n] = cfg.inputs[n] || ''; rows.push(n); S.audio.cfg = cfg; cfg.inputs[n] = ports[0] ? ports[0].id : ''; if (cfg.inputs[n]) push(); };
}
