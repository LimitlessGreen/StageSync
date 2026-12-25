// Showrunner im Pult: Cue-Liste (Ansicht „Cues“), GO-Leiste, Cue-Inspektor, Show-Einstellungen, Backup-Anzeige.
// Die Cue-Logik läuft in der Brücke (tools/cues.py) – hier wird nur angezeigt und bearbeitet.
import { S, $, $$, h, on, emit, send, esc, select, popover, toast, clean, api } from './core.js';
import { Q, op, cues, listCues, cue, activeOf, TYPES, MODES, CONT, CONT_NAME, cueName, cueInfo, fmtT, progress, otherMachine } from './showcore.js';

const view = $('#cueView'), insp = $('#insp');
view.innerHTML = `
  <div class="qbar">
    <button class="qgo keep" title="Nächsten Cue starten (Leertaste)">GO</button>
    <div class="qnext"><span class="k">Als Nächstes</span><b>–</b><small></small></div>
    <div class="qrun"></div>
    <span class="qtc" title="Eingehender Timecode"></span>
    <button class="qstop" title="Alle Cues anhalten, die Szene bleibt (Esc)">■ Stopp</button>
  </div>
  <div class="qhead"><span></span><span>Nr.</span><span></span><span>Cue</span><span>Wirkung</span><span title="Vorlauf">Vorl.</span><span>Dauer</span><span></span></div>
  <div class="qlist"></div>
  <div class="qfoot">
    <button class="qshow pill" title="Show öffnen, neu anlegen, sichern"><span class="k">Show</span> <b>–</b> ▾</button>
    <div class="qadd"></div>
    <div class="grow"></div>
    <span class="qpeer"></span>
    <button class="qundo ghost" title="Letzte Änderung zurücknehmen (Strg+Z)">↶</button>
    <button class="qcfg" title="Ziele (MA3, OSC), MIDI, Fernsteuerung, Handy-Ansichten">⚙ Einstellungen</button>
  </div>`;
const list = $('.qlist', view);
const selId = () => (S.sel && S.sel.kind === 'cue' ? S.sel.id : null);
const NEW = {audio: {}, video: {}, scene: {}, fade: {}, stop: {}, ma3: {}, osc: {}, midi: {}, msc: {}, wait: {}, group: {}, memo: {}, engine: {}, seq: {}, start: {}, goto: {}, pause: {}, load: {}, devamp: {}, reset: {}, arm: {}, disarm: {}, target: {}};

// ---------- Leiste unten: neue Cues, Show-Menü
$('.qadd', view).innerHTML = Object.keys(NEW).slice(0, 10).map(t => `<button data-t="${t}" title="${TYPES[t].tip}"><i style="color:${TYPES[t].col}">${TYPES[t].ico}</i> ${TYPES[t].name}</button>`).join('') + '<button class="more" title="Weitere Cue-Arten">＋ …</button>';
function addCue(type) {
  const c = {type}, s = cue(selId());
  if (s && ['fade', 'stop', 'start', 'goto'].includes(type)) c.target = s.id;        // zielt auf den gewählten Cue
  if (type === 'fade' && s) c.name = 'Fade ' + cueName(s);
  if ((type === 'ma3' || type === 'osc') && Q.doc.settings.patches[0]) c.patch = Q.doc.settings.patches[0].id;
  op({op: 'add', cue: c, after: selId() || (listCues().length ? listCues()[listCues().length - 1].id : ''), tag: me});
}
const me = Math.random().toString(36).slice(2);
on('qadded', ({id, tag}) => { if (tag === me) setTimeout(() => { select({kind: 'cue', id}); const n = $('.qf [data-k=name]', insp); if (n) n.focus(); }, 60); });
$$('.qadd [data-t]', view).forEach(b => b.onclick = () => addCue(b.dataset.t));
$('.qadd .more', view).onclick = e => popover(e.currentTarget, (p, close) => {
  p.innerHTML = '<h4>Weitere Cue-Arten</h4>';
  for (const t of Object.keys(NEW).slice(10)) { const b = h(`<button class="item"><i style="color:${TYPES[t].col}">${TYPES[t].ico}</i> ${TYPES[t].name}<small>${TYPES[t].tip}</small></button>`); b.onclick = () => { addCue(t); close(); }; p.appendChild(b); }
});
$('.qundo', view).onclick = () => send('/show/undo');
$('.qcfg', view).onclick = () => select(S.sel && S.sel.kind === 'showcfg' ? null : {kind: 'showcfg', id: 0});
$('.qshow', view).onclick = e => popover(e.currentTarget, (p, close) => {
  p.innerHTML = `<h4>Show öffnen</h4><div class="list"></div><hr><h4>Neu / Kopie</h4>
    <div class="line"><input type="text" class="nm" placeholder="Name"><button class="new">Neu</button><button class="copy" title="Aktuelle Show unter neuem Namen sichern">Kopie</button></div>
    <hr><button class="item renum">Cues neu nummerieren</button>`;
  for (const n of Q.shows) { const b = h(`<button class="item ${n === Q.doc.name ? 'on' : ''}">${esc(n)}</button>`); b.onclick = () => { if (n !== Q.doc.name && (!Q.state.active.length || confirm('Es laufen Cues – trotzdem die Show wechseln?'))) { send('/show/open', n); select(null); } close(); }; $('.list', p).appendChild(b); }
  const name = () => { const n = clean($('.nm', p).value); if (!n) $('.nm', p).focus(); return n; };
  $('.new', p).onclick = () => { const n = name(); if (n) { send('/show/new', n); select(null); close(); } };
  $('.copy', p).onclick = () => { const n = name(); if (n) { send('/show/saveas', n); close(); } };
  $('.renum', p).onclick = () => { op({op: 'renumber'}); close(); };
});

// ---------- GO-Leiste
$('.qgo', view).onclick = () => send('/show/go');
$('.qstop', view).onclick = () => send('/show/stop');
function drawBar() {
  const n = cue(Q.state.playhead), nx = $('.qnext', view);
  $('b', nx).textContent = n ? `${n.number}  ${cueName(n)}` : 'Ende der Liste';
  $('small', nx).textContent = n ? (n.notes || cueInfo(n)) : '';
  $('.qgo', view).disabled = !n || Q.state.standby;
  $('.qtc', view).textContent = Q.state.tc || '';
  const peer = $('.qpeer', view);
  peer.textContent = Q.state.role === 'main' ? (Q.state.peers.length ? '● Backup läuft mit' : '') : '';
  $('.qundo', view).disabled = !Q.state.undo;
}

// ---------- Liste
let built = '';
function depth(c) { let d = 0, g = c; while (g && g.group && d < 4) { g = cue(g.group); d++; } return d; }
function drawList() {
  if (!Q.doc) return;
  $('.qshow b', view).textContent = Q.doc.name;
  const key = JSON.stringify(Q.doc.cues) + '|' + (Q.state.list || '') + '|' + S.sources.length + '|' + JSON.stringify(Q.doc.settings.patches);
  if (key !== built) {
    built = key; list.innerHTML = '';
    if (!listCues().length) list.innerHTML = `<div class="empty">Noch keine Cues.<br><br>Unten eine Cue-Art wählen – z. B. <b>Szene</b> für eine Soundscape, <b>Audio</b> für einen Einzelklang, <b>MA3</b> für einen Befehl ans Lichtpult.<br>Mit <b>GO</b> (Leertaste) startet der Cue am Zeiger ▶, der Zeiger rückt weiter.</div>`;
    for (const c of listCues()) {
      const T = TYPES[c.type], d = depth(c);
      const row = h(`<div class="qrow ${c.armed ? '' : 'off'} ${c.type === 'group' ? 'grp' : ''}" data-id="${c.id}" draggable="true" style="${c.color ? '--qc:' + esc(c.color) : ''}">
        <span class="ph" title="Zeiger hierher setzen"></span><span class="nr">${esc(c.number)}</span>
        <span class="ty" style="color:${T.col};padding-left:${d * 14}px" title="${T.name}">${T.ico}</span>
        <span class="nm">${esc(cueName(c))}${c.notes ? `<small>${esc(c.notes)}</small>` : ''}</span>
        <span class="inf">${esc(cueInfo(c))}</span><span class="pre">${c.pre ? (+c.pre).toFixed(1) : ''}</span><span class="dur"></span>
        <span class="ct" title="${CONT_NAME[c.cont]}">${CONT[c.cont]}${c.trig || c.tc ? '<i title="Auslöser: ' + esc([c.trig, c.tc].filter(Boolean).join(' · ')) + '">⌁</i>' : ''}</span><i class="bar"></i></div>`);
      row.onclick = e => { if (e.target.classList.contains('ph')) send('/show/playhead', c.id); else select({kind: 'cue', id: c.id}); };
      row.ondblclick = () => send('/show/fire', c.id);
      row.ondragstart = e => { e.dataTransfer.setData('text/sc80-cue', c.id); e.dataTransfer.effectAllowed = 'move'; };
      row.ondragover = e => { if (e.dataTransfer.types.includes('text/sc80-cue')) { e.preventDefault(); row.classList.add('dropat'); } };
      row.ondragleave = () => row.classList.remove('dropat');
      row.ondrop = e => { e.preventDefault(); e.stopPropagation(); row.classList.remove('dropat'); const id = e.dataTransfer.getData('text/sc80-cue');
        if (id && id !== c.id) op({op: 'move', ids: [id], before: c.id, group: c.group}); };
      list.appendChild(row);
    }
  }
  drawState();
}
list.ondragover = e => { if (e.dataTransfer.types.includes('text/sc80-cue')) e.preventDefault(); };
list.ondrop = e => { const id = e.dataTransfer.getData('text/sc80-cue'); if (id) op({op: 'move', ids: [id], before: '', group: ''}); };

function drawState() {
  drawBar();
  const sel = selId();
  $$('.qrow', list).forEach(row => {
    const id = row.dataset.id, a = activeOf(id);
    row.classList.toggle('play', id === Q.state.playhead); row.classList.toggle('sel', id === sel);
    row.classList.toggle('run', !!a && a.state === 'run'); row.classList.toggle('wait', !!a && a.state === 'pre');
  });
  const run = $('.qrun', view), act = Q.state.active.filter(a => cue(a.id));
  const sig = act.map(a => a.id + a.state).join();
  if (run.dataset.sig !== sig) {
    run.dataset.sig = sig;
    run.innerHTML = act.map(a => { const c = cue(a.id); return `<button data-id="${a.id}" title="Anhalten"><b>${esc(c.number)}</b> ${esc(cueName(c))} <span></span> ✕</button>`; }).join('');
    $$('button', run).forEach(b => b.onclick = () => send('/show/stop', b.dataset.id, 0.5));
  }
  tick();
}
function tick() {     // Laufzeiten und Balken
  for (const a of Q.state.active) {
    const p = progress(a), txt = p.pre ? '−' + fmtT(p.total - p.el) : p.open ? fmtT(p.el) : fmtT(Math.max(0, p.total - p.el));
    const row = list.querySelector(`.qrow[data-id="${a.id}"]`);
    if (row) { $('.dur', row).textContent = txt; $('.bar', row).style.width = (p.open ? 100 : p.frac * 100) + '%'; }
    const b = $(`.qrun button[data-id="${a.id}"] span`, view); if (b) b.textContent = txt;
  }
  $$('.qrow:not(.run):not(.wait) .dur', list).forEach(d => { if (d.textContent) { d.textContent = ''; d.parentElement.querySelector('.bar').style.width = '0'; } });
}
setInterval(() => { if (S.view === 'cues' && Q.state.active.length) tick(); }, 100);
on('qdoc setup view', () => { if (S.view === 'cues') drawList(); });
let drawn = '';
on('qstate sel', () => {
  if (S.view === 'cues') { if (drawn !== (Q.state.list || '')) { drawn = Q.state.list || ''; drawList(); } else drawState(); }
  drawRole();
});
on('qlog', ({level, text}) => { if (level !== 'info') toast(text, level === 'err'); });
on('qlist', () => {});

// ---------- Tastatur (nur in der Cue-Ansicht): Leertaste GO · Esc Stopp, zweimal = Alles aus · ↑↓ Zeiger · Entf · Strg+Z/D
let escAt = 0;
export function cueKey(e) {
  const id = selId();
  if (e.ctrlKey || e.metaKey) {
    if (e.key === 'z') { send('/show/undo'); e.preventDefault(); return true; }
    if (e.key === 'd' && id) { duplicate(id); e.preventDefault(); return true; }
    return false;
  }
  if (e.code === 'Space') { e.preventDefault(); if (!e.repeat) send('/show/go'); return true; }
  if (e.key === 'Escape') { const now = performance.now(); if (now - escAt < 600) send('/show/panic'); else send('/show/stop'); escAt = now; return true; }
  if (e.key === 'ArrowDown' || e.key === 'ArrowUp') { e.preventDefault(); send(e.key === 'ArrowDown' ? '/show/next' : '/show/prev'); return true; }
  if ((e.key === 'Delete' || e.key === 'Backspace') && id) { remove(id); return true; }
  if (e.key === 'Enter' && id) { send('/show/playhead', id); return true; }
  return false;
}
function remove(id) {
  const c = cue(id); if (!c) return;
  const kids = cues().filter(x => x.group === id).length;
  if (kids && !confirm(`Gruppe „${cueName(c)}“ löschen? Die ${kids} Cues darin bleiben erhalten.`)) return;
  const i = cues().indexOf(c), nx = cues()[i + 1] || cues()[i - 1];
  op({op: 'del', ids: [id]}); select(nx ? {kind: 'cue', id: nx.id} : null);
}
function duplicate(id) { const c = cue(id); if (c) op({op: 'add', cue: {...c, number: '', name: c.name ? c.name + ' Kopie' : ''}, after: id, tag: me}); }

// ---------- Inspektor: gewählter Cue
const num = (k, label, step = 0.1, unit = '', tip = '') => `<div class="row wide" title="${tip}"><span>${label}</span><span class="un"><input class="num" type="number" step="${step}" data-k="${k}"> <span class="dim">${unit}</span></span></div>`;
const txt = (k, label, ph = '', tip = '') => `<div class="row wide" title="${tip}"><span>${label}</span><input type="text" data-k="${k}" placeholder="${ph}"></div>`;
const sel = (k, label, opts, tip = '') => `<div class="row wide" title="${tip}"><span>${label}</span><select data-k="${k}">${opts.map(([v, n]) => `<option value="${esc(v)}">${esc(n)}</option>`).join('')}</select></div>`;
const chk = (k, label, tip = '') => `<label class="qchk" title="${tip}"><input type="checkbox" data-k="${k}"> ${label}</label>`;
const cueOpts = (skip, filter = () => true) => [['', '–'], ...cues().filter(c => c.id !== skip && filter(c)).map(c => [c.id, `${c.number}  ${cueName(c)}`])];
const patchOpts = () => [['', '– Ziel wählen –'], ...Q.doc.settings.patches.map(p => [p.id, `${p.name} (${p.host}:${p.port})`])];

function typeForm(c) {
  switch (c.type) {
    case 'audio': return sel('src', 'Klang', [['', '– wählen –'], ...(c.src.startsWith('file:') ? [[c.src, c.src.slice(5) + ' (Datei)']] : []), ...S.sources.map(s => [s.def, s.name])], 'Schleifen und Texturen laufen, bis sie angehalten werden; Einzeltöne spielen einmal durch')
      + num('gain', 'Pegel', 0.5, 'dB') + num('fadeIn', 'Einblenden', 0.1, 's')
      + `<div class="row wide" title="Ort im Raum in Metern: x quer (0 = Mitte), y Tiefe (0 = Bühnenkante, Publikum positiv)"><span>Ort x / y</span><span class="un"><input class="num" type="number" step="0.5" data-k="x"> <input class="num" type="number" step="0.5" data-k="y"> <span class="dim">m</span></span></div>`
      + num('width', 'Breite', 0.5, 'm', '0 = Punktquelle, groß = umhüllend')
      + `<div class="note">Läuft der Cue, erscheint er als Objekt <code>cue_${c.id}</code> auf der Bühne und lässt sich dort wie jedes Objekt verschieben.</div>`;
    case 'video': {
      const src = c.src || '', files = Q.media.filter(m => m.pic).map(m => 'file:' + m.name);
      const kinds = [['', '– wählen –'], ['text', 'Text'], ...files.map(f => [f, f.slice(5)]), ...(!src || src === 'text' || files.includes(src) ? [] : [[src, src.replace(/^file:/, '') + (src.startsWith('file:') ? ' (nicht da)' : '')]])];
      return sel('src', 'Quelle', kinds) + (src === 'text' ? `<div class="row wide" style="align-items:start"><span>Text</span><textarea data-k="text" rows="2"></textarea></div>` : '')
        + (src.startsWith('file:') ? num('gain', 'Pegel', 0.5, 'dB') : '') + num('layer', 'Ebene', 1, '', 'Höhere Ebenen liegen vorn')
        + num('fadeIn', 'Einblenden', 0.1, 's') + num('fadeOut', 'Ausblenden', 0.1, 's', 'am Ende')
        + `<div class="note">Lage, Aussehen, Kameras und die Bildausgabe stellt man in der App ein.</div>`;
    }
    case 'scene': return sel('scene', 'Szene', [['', '– wählen –'], ...S.scenes.map(s => [s, s])]) + num('fade', 'Überblenden', 0.5, 's')
      + `<div class="note">Szenen baut man in der Ansicht <b>Bühne</b> und speichert sie oben links.</div>`;
    case 'fade': return sel('target', 'Ziel-Cue', cueOpts(c.id, x => ['audio', 'video', 'group'].includes(x.type)), 'Audio- oder Bild-Cue, der gefahren wird')
      + sel('obj', 'oder Objekt', [['', '–'], ['master', 'Master (Gesamtpegel)'], ...[...S.objs.keys()].filter(i => !i.startsWith('cue_')).map(i => [i, i]), ...(c.obj && c.obj !== 'master' && !S.objs.has(c.obj) ? [[c.obj, c.obj + ' (gerade nicht in der Szene)']] : [])], 'Objekt der Szene – hat Vorrang vor dem Ziel-Cue')
      + (c.only === 'pic' ? '' : num('gain', 'auf', 0.5, 'dB')) + num('time', 'in', 0.1, 's') + chk('stop', 'danach anhalten / entfernen');
    case 'stop': return sel('target', 'Ziel-Cue', [['', 'alle laufenden Cues'], ...cueOpts(c.id).slice(1)]) + num('time', 'Ausblenden', 0.1, 's');
    case 'engine': return txt('addr', 'Adresse', '/obj/moewen1/gain') + txt('args', 'Werte', '-12 5', 'Mit Leerzeichen getrennt; Text mit Leerzeichen in \'…\'')
      + `<div class="note">Alle Befehle der Engine, z. B. <code>/obj/ID/move x y sek</code>, <code>/obj/ID/gain dB sek</code>, <code>/obj/ID/trigger</code>, <code>/room/preset salon</code>, <code>/obj/ID/bigben play voll</code>.</div>`;
    case 'seq': return sel('seq', 'Ablauf', [['', '– wählen –'], ...S.seqs.map(s => [s, s])]) + `<div class="note">Abläufe nimmt man links unter <b>Abläufe</b> auf.</div>`;
    case 'ma3': return sel('patch', 'Pult', patchOpts()) + txt('cmd', 'Befehl', 'Go+ Sequence 1', 'Wird wie in der Kommandozeile der grandMA3 ausgeführt')
      + `<div class="note">Beispiele: <code>Go+ Sequence 3</code> · <code>Goto Cue 12 Sequence 3</code> · <code>Off Sequence 3</code> · <code>Macro 5</code> · <code>FaderMaster Page 1.201 At 50</code></div>`;
    case 'osc': return sel('patch', 'Ziel', patchOpts()) + txt('addr', 'Adresse', '/pfad') + txt('args', 'Werte', '1 2.5 text', 'Mit Leerzeichen getrennt; Ganzzahl, Kommazahl oder Text');
    case 'midi': return sel('kind', 'Art', [['note_on', 'Note an'], ['note_off', 'Note aus'], ['cc', 'Controller'], ['pc', 'Programmwechsel']]) + num('ch', 'Kanal', 1) + num('d1', 'Nummer', 1) + num('d2', 'Wert', 1);
    case 'msc': return sel('cmd', 'Befehl', ['go', 'stop', 'resume', 'timed_go', 'load', 'fire', 'all_off', 'restore', 'reset', 'go_off'].map(x => [x, x.toUpperCase()])) + txt('cue', 'Cue-Nr.', '12.5') + txt('list', 'Liste', '', 'Cue-Liste / Sequenz') + num('dev', 'Geräte-ID', 1, '', '0–111 ein Gerät, 127 = alle');
    case 'wait': return num('time', 'Dauer', 0.1, 's');
    case 'group': return sel('mode', 'Beim GO', Object.entries(MODES)) + `<div class="note">Cues kommen in die Gruppe, indem man sie auf einen Cue der Gruppe zieht oder unten „Gruppe“ wählt.</div>`;
    case 'start': case 'goto': case 'arm': case 'disarm': return sel('target', 'Ziel-Cue', cueOpts(c.id));
    case 'pause': case 'reset': return sel('target', 'Ziel-Cue', [['', c.type === 'pause' ? 'alle laufenden Cues' : 'ganze Show'], ...cueOpts(c.id).slice(1)]);
    case 'load': return sel('target', 'Ziel-Cue', cueOpts(c.id)) + num('at', 'ab Stelle', 0.1, 's', 'Minus = vom Ende gezählt');
    case 'devamp': return sel('target', 'Ziel-Cue', cueOpts(c.id, x => (x.src || '').startsWith('file:'))) + chk('next', 'danach den nächsten Cue starten') + chk('halt', 'danach anhalten');
    case 'target': return sel('target', 'Cue', cueOpts(c.id)) + sel('to', 'zielt auf', cueOpts(c.id));
    default: return '';
  }
}
let formKey = '';
function drawInsp() {
  if (!S.sel || !Q.doc) { formKey = ''; return; }
  if (S.sel.kind === 'showcfg') return drawCfg();
  if (S.sel.kind !== 'cue') { formKey = ''; return; }
  const c = cue(S.sel.id); if (!c) { formKey = ''; return select(null); }
  const T = TYPES[c.type];
  const key = [c.id, c.type, c.type === 'video' ? c.src + Q.media.length : c.only || '', cues().length, cues().map(x => x.number + x.name).join(), S.sources.length, S.scenes.join(), S.seqs.join(), JSON.stringify(Q.doc.settings.patches), [...S.objs.keys()].join()].join('|');
  if (key !== formKey) {
    if (insp.contains(document.activeElement) && formKey.startsWith(c.id + '|' + c.type + (c.type === 'video' ? '|' + c.src : ''))) return fill(c);    // beim Tippen nicht neu aufbauen
    formKey = key;
    insp.innerHTML = `<div class="phead"><h2><i style="color:${T.col}">${T.ico}</i> ${T.name}-Cue</h2><button class="sm fire" title="Diesen Cue jetzt starten (Doppelklick in der Liste)">▶</button><button class="sm halt" title="Anhalten">■</button></div>
      <div class="qf">
      <div class="sec"><div class="row wide"><span>Nr. / Name</span><span class="un"><input type="text" data-k="number" style="width:52px"> <input type="text" data-k="name" placeholder="${esc(cueName({...c, name: ''}))}" style="flex:1"></span></div>
        <div class="row wide" style="align-items:start"><span>Notiz</span><textarea data-k="notes" rows="2" placeholder="Stichwort, Hinweis für die Inspizienz"></textarea></div></div>
      <div class="sec"><h3>${T.name}</h3>${typeForm(c) || '<div class="note">Dieser Cue hat keine Wirkung – er steht als Hinweis in der Liste.</div>'}</div>
      <div class="sec"><h3>Ablauf</h3>${num('pre', 'Vorlauf', 0.1, 's', 'Wartezeit zwischen Auslösen und Wirkung')}
        ${sel('cont', 'Danach', [['none', 'wartet auf GO'], ['continue', '↓ nächster Cue startet mit'], ['follow', '⤓ nächster Cue folgt, wenn dieser fertig ist']])}
        ${sel('group', 'Gruppe', [['', '–'], ...cues().filter(x => x.type === 'group' && x.id !== c.id).map(x => [x.id, `${x.number}  ${cueName(x)}`])])}
        ${chk('armed', 'scharf', 'Ausgeschaltet wird der Cue übersprungen, die Kette läuft weiter')}</div>
      <div class="sec"><h3>Auslöser</h3>${txt('trig', 'MIDI', 'note 1 60', 'Startet diesen Cue: „note Kanal Nummer“, „cc Kanal Nummer“ oder „pc Kanal Nummer“')}
        ${txt('tc', 'Timecode', '00:12:30:00', 'Startet, sobald der eingehende MIDI-Timecode diese Marke erreicht (Einstellungen → Timecode)')}
        <div class="row wide"><span>Farbe</span><span class="qcols">${['', '#e2574c', '#e0a63a', '#5cc46a', '#4f8fd8', '#b98cf0'].map(col => `<button data-col="${col}" style="background:${col || 'none'}" title="${col ? '' : 'keine'}">${col ? '' : '∅'}</button>`).join('')}</span></div>
        <div class="note">Von außen per OSC: <code>/cue/${esc(c.number)}/start</code></div></div>
      <div class="sec btns"><button class="dup">Duplizieren</button><button class="del">Löschen</button></div></div>`;
    $('.fire', insp).onclick = () => send('/show/fire', c.id);
    $('.halt', insp).onclick = () => send('/show/stop', c.id, 0.5);
    $('.dup', insp).onclick = () => duplicate(c.id);
    $('.del', insp).onclick = () => remove(c.id);
    $$('[data-col]', insp).forEach(b => b.onclick = () => op({op: 'set', id: c.id, patch: {color: b.dataset.col}}));
    $$('.qf [data-k]', insp).forEach(el => {
      const push = () => op({op: 'set', id: c.id, patch: {[el.dataset.k]: el.type === 'checkbox' ? el.checked : el.type === 'number' ? +el.value : el.value}});
      if (el.tagName === 'SELECT' || el.type === 'checkbox') el.onchange = push; else { el.onchange = push; el.oninput = () => { clearTimeout(el._t); el._t = setTimeout(push, 400); }; }
    });
  }
  fill(c);
}
function fill(c) {
  $$('.qf [data-k]', insp).forEach(el => {
    if (el === document.activeElement) return;
    const v = c[el.dataset.k];
    if (el.type === 'checkbox') el.checked = !!v; else if (v !== undefined) el.value = v; else if (el.type === 'number') el.value = 0;
  });
  $$('[data-col]', insp).forEach(b => b.classList.toggle('on', b.dataset.col === (c.color || '')));
}
on('sel qdoc qmedia setup objs show', drawInsp);

// ---------- Show-Einstellungen (Inspektor)
let ports = null;
async function drawCfg() {
  const s = Q.doc.settings, key = 'cfg|' + JSON.stringify(s) + (ports ? 1 : 0) + Q.state.role;
  if (key === formKey || (formKey.startsWith('cfg|') && insp.contains(document.activeElement) && document.activeElement.tagName === 'INPUT')) return;
  formKey = key;
  if (!ports) { api('/midiports').then(p => { ports = p; drawCfg(); }).catch(() => {}); }
  const set = patch => op({op: 'settings', patch});
  const P = ports || {in: [], out: []};
  const portSel = (cls, names, cur) => `<select class="${cls}"><option value="">– aus –</option>${names.map(n => `<option ${n === cur ? 'selected' : ''}>${esc(n)}</option>`).join('')}${cur && !names.includes(cur) ? `<option selected value="${esc(cur)}">${esc(cur)} (nicht da)</option>` : ''}</select>`;
  const base = `${location.protocol}//${location.hostname}:${location.port}`;
  insp.innerHTML = `<div class="phead"><h2>Show-Einstellungen</h2><button class="sm x">✕</button></div>
    <div class="sec"><h3>Ziele <span class="grow"></span><button class="sm padd">＋ Ziel</button></h3>
      ${s.patches.map((p, i) => `<div class="qpatch" data-i="${i}"><input type="text" class="pn" value="${esc(p.name)}" title="Name"><button class="sm ghost pdel" title="Entfernen">✕</button>
        <input type="text" class="ph" value="${esc(p.host)}" title="IP-Adresse"><input type="number" class="pp" value="${p.port}" title="Port">
        <input type="text" class="px" value="${esc(p.prefix)}" placeholder="Präfix (MA3)" title="Nur grandMA3: Präfix aus Menü → In & Out → OSC. Leer = /cmd, „gma3“ = /gma3/cmd"></div>`).join('') || '<div class="note">Noch kein Ziel. Ein Ziel ist ein Gerät im Netz: das Lichtpult (grandMA3), das Tonpult (WING) oder ein anderes Programm.</div>'}
      <div class="note"><b>grandMA3:</b> Menü → In & Out → OSC: Zeile anlegen, „Receive“ und „Receive Command“ an, Port wie hier (z. B. 8000). MA3- und OSC-Cues nutzen diese Ziele.</div></div>
    <div class="sec"><h3>MIDI</h3>
      <div class="row wide"><span>Ausgang</span>${portSel('mo', P.out, s.midiOut)}</div>
      <div class="row wide"><span>Eingang</span>${portSel('mi', P.in, s.midiIn)}</div>
      ${['go', 'stop', 'panic', 'next', 'prev'].map(k => `<div class="row wide"><span>${{go: 'GO', stop: 'Stopp', panic: 'Alles aus', next: 'Zeiger vor', prev: 'Zeiger zurück'}[k]}</span><input type="text" class="mm" data-m="${k}" value="${esc(s.midiMap[k] || '')}" placeholder="z. B. note 1 60"></div>`).join('')}
      <label class="qchk"><input type="checkbox" class="msc" ${s.mscIn ? 'checked' : ''}> MIDI Show Control annehmen (GO, STOP, ALL_OFF)</label>
      <label class="qchk"><input type="checkbox" class="mtc" ${s.mtcIn ? 'checked' : ''}> MIDI-Timecode lesen (Cues mit Timecode-Marke)</label></div>
    <div class="sec"><h3>Fernsteuerung per OSC</h3>
      <div class="row wide"><span>Port</span><span class="un"><input type="number" class="num oin" value="${s.oscIn}"> <span class="dim">0 = aus</span></span></div>
      <div class="note"><code>/go</code> <code>/stop</code> <code>/panic</code> <code>/next</code> <code>/prev</code> <code>/cue/NR/start</code> <code>/cue/NR/stop</code> <code>/playhead/NR</code></div></div>
    <div class="sec"><h3>Alles aus</h3><div class="row wide"><span>Ausblenden</span><span class="un"><input type="number" class="num pt" step="0.5" value="${s.panicTime}"> <span class="dim">s</span></span></div></div>
    <div class="sec"><h3>Handy und Tablet</h3>
      <div class="note">Im selben Netz öffnen (Start mit <code>PULT_HOST=0.0.0.0 PULT_PIN=…</code>):</div>
      <div class="note"><code>${esc(base)}/remote.html</code> – GO-Fernbedienung, Inspizienz, Mischer</div></div>
    <div class="sec"><h3>Backup-Rechner</h3><div class="note">${Q.state.role === 'backup' ? 'Dieser Rechner ist das Backup.' : Q.state.peers.length ? 'Verbunden: ' + Q.state.peers.map(esc).join(', ') : 'Kein Backup verbunden. Auf dem zweiten Rechner starten mit <code>./start.sh --backup HAUPTRECHNER-IP</code>.'}</div></div>`;
  $('.x', insp).onclick = () => select(null);
  const pats = () => $$('.qpatch', insp).map((r, i) => ({id: s.patches[i].id, name: $('.pn', r).value, host: $('.ph', r).value.trim(), port: +$('.pp', r).value, prefix: $('.px', r).value}));
  $$('.qpatch input', insp).forEach(i => i.onchange = () => set({patches: pats()}));
  $$('.pdel', insp).forEach(b => b.onclick = () => set({patches: pats().filter((_, i) => i !== +b.parentElement.dataset.i)}));
  $('.padd', insp).onclick = () => { let n = 1; while (s.patches.some(p => p.id === 'p' + n)) n++; set({patches: [...pats(), {id: 'p' + n, name: s.patches.length ? 'Ziel ' + n : 'grandMA3', host: '192.168.1.10', port: 8000, prefix: ''}]}); };
  $('.mo', insp).onchange = e => set({midiOut: e.target.value});
  $('.mi', insp).onchange = e => set({midiIn: e.target.value});
  $$('.mm', insp).forEach(i => i.onchange = () => set({midiMap: {...s.midiMap, [i.dataset.m]: i.value}}));
  $('.msc', insp).onchange = e => set({mscIn: e.target.checked});
  $('.mtc', insp).onchange = e => set({mtcIn: e.target.checked});
  $('.oin', insp).onchange = e => set({oscIn: +e.target.value});
  $('.pt', insp).onchange = e => set({panicTime: +e.target.value});
}

// ---------- Anzeige Haupt-/Backup-Rechner
function drawRole() {
  const bar = $('#roleBar'), st = Q.state;
  const show = st.role === 'backup';
  bar.hidden = !show; document.body.classList.toggle('hasRole', show);
  if (!show) return;
  const sig = st.standby ? 's' : 'a';
  if (bar.dataset.sig === sig) return;
  bar.dataset.sig = sig; bar.className = st.standby ? 'standby' : 'active';
  bar.innerHTML = st.standby
    ? `<b>BACKUP im Mitlauf</b> – dieser Rechner spielt alles mit, bedient wird am Hauptrechner. <button class="go">Zum Hauptrechner</button><button class="take">Jetzt übernehmen</button>`
    : `<b>BACKUP AKTIV</b> – dieser Rechner fährt die Show. <button class="back">Zurück in den Mitlauf</button>`;
  const g = $('.go', bar); if (g) g.onclick = otherMachine;
  const t = $('.take', bar); if (t) t.onclick = () => { if (confirm('Die Show auf diesem Backup-Rechner übernehmen? Der Hauptrechner darf dann nicht mehr bedient werden.')) send('/show/takeover'); };
  const b = $('.back', bar); if (b) b.onclick = () => { if (confirm('Zurück in den Mitlauf? Das geht nur, wenn der Hauptrechner wieder läuft.')) send('/show/standby'); };
}
