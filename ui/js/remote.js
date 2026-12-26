// Rollen-Ansichten für Handy und Tablet: GO-Fernbedienung · Inspizienz (nur lesen) · Mischer.
// Bearbeitet wird am Pult (index.html). Aufruf: /remote.html  oder fest auf eine Rolle: /remote.html?rolle=go|inspizienz|mischer
import { S, $, $$, h, on, send, esc, connect, toast, objColor, objPath, srcName } from './core.js';
import { Q, listCues, cue, activeOf, TYPES, CONT, cueName, cueInfo, fmtT, progress, otherMachine } from './showcore.js';

const PANES = {go: 'Go', inspizienz: 'Sm', mischer: 'Mix'};
const fixed = PANES[(new URLSearchParams(location.search).get('rolle') || '').toLowerCase()];
let pane = fixed || 'Go';
try { if (!fixed) pane = localStorage.getItem('remote_pane') || 'Go'; } catch (e) {}
function setPane(p) {
  pane = p;
  for (const k of Object.values(PANES)) $('#pane' + k).hidden = k !== p;
  $$('nav button').forEach(b => b.classList.toggle('on', b.dataset.p === p));
  try { localStorage.setItem('remote_pane', p); } catch (e) {}
  draw(); drawMix(true);
}
$$('nav button').forEach(b => b.onclick = () => setPane(b.dataset.p));
if (fixed) $('nav').hidden = true;

// ---------- GO
$('#go').onclick = () => { send('/show/go'); if (navigator.vibrate) navigator.vibrate(30); };
$('#prev').onclick = () => send('/show/prev');
$('#next').onclick = () => send('/show/next');
$('#stop').onclick = () => send('/show/stop');
$('#panic').onclick = () => { if (confirm('Alles aus? Cues, Abläufe und Szene werden ausgeblendet (Mikroports bleiben offen).')) send('/show/panic'); };

function draw() {
  if (!Q.doc) return;
  $('#showName').textContent = Q.doc.name;
  const st = Q.state, n = cue(st.playhead);
  // Haupt-/Backup-Rechner
  const role = $('#role');
  role.hidden = !(st.role === 'backup' || !S.connected);
  role.className = !S.connected ? 'lost' : st.standby ? 'standby' : 'active';
  role.textContent = !S.connected ? 'Verbindung verloren – suche den Rechner …' : st.standby ? 'BACKUP im Mitlauf – tippen für den Hauptrechner' : 'BACKUP AKTIV – dieser Rechner fährt die Show';
  role.onclick = S.connected && st.standby ? otherMachine : null;
  $('#go').disabled = !n || st.standby || !S.connected;

  if (pane === 'Go') {
    $('#nName').textContent = n ? `${n.number}  ${cueName(n)}` : 'Ende der Liste';
    $('#nNote').textContent = n ? (n.notes || cueInfo(n)) : '';
    const list = listCues(), i = list.indexOf(n), after = i >= 0 ? list.slice(i + 1).find(c => !c.group) : null;
    $('#nAfter').textContent = after ? `danach: ${after.number}  ${cueName(after)}` : '';
    const box = $('#running'), act = st.active.filter(a => cue(a.id)), sig = act.map(a => a.id + a.state).join();
    if (box.dataset.sig !== sig) {
      box.dataset.sig = sig;
      box.innerHTML = act.map(a => { const c = cue(a.id); return `<div class="rrow ${a.state === 'pre' ? 'pre' : ''}" data-id="${a.id}"><span><b>${esc(c.number)}</b> ${esc(cueName(c))}</span><time></time><button aria-label="ausblenden">✕</button><i></i></div>`; }).join('');
      $$('.rrow button', box).forEach(b => b.onclick = () => send('/show/stop', b.parentElement.dataset.id, 0.5));
    }
  }
  if (pane === 'Sm') {
    const box = $('#smList'), sig = JSON.stringify(Q.doc.cues) + (Q.state.list || '');
    if (box.dataset.sig !== sig) {
      box.dataset.sig = sig;
      box.innerHTML = listCues().map(c => `<div class="srow ${c.group ? 'kid' : ''} ${c.armed ? '' : 'off'}" data-id="${c.id}" style="${c.color ? '--qc:' + esc(c.color) : ''}"><span class="nr">${esc(c.number)}</span>
        <span class="nm"><b><i style="font-style:normal;color:${TYPES[c.type].col}">${TYPES[c.type].ico}</i> ${esc(cueName(c))} ${CONT[c.cont]}</b>${c.notes ? `<small>${esc(c.notes)}</small>` : ''}</span><time></time></div>`).join('') || '<div class="empty">Die Cue-Liste ist leer.</div>';
    }
    let cur = null;
    $$('.srow', box).forEach(r => {
      const a = activeOf(r.dataset.id), play = r.dataset.id === st.playhead;
      r.classList.toggle('play', play); r.classList.toggle('run', !!a && a.state === 'run'); r.classList.toggle('pre', !!a && a.state === 'pre');
      if (play) cur = r;
    });
    if (cur && box.dataset.at !== st.playhead) { box.dataset.at = st.playhead; cur.scrollIntoView({block: 'center', behavior: 'smooth'}); }
    $('#smTc').textContent = st.tc ? 'TC ' + st.tc : '';
  }
  tick();
}
function tick() {
  const d = new Date(), t = d.toLocaleTimeString('de-DE');
  $('#clock').textContent = t.slice(0, 5); $('#smClock').textContent = t;
  for (const a of Q.state.active) {
    const p = progress(a), txt = p.pre ? '−' + fmtT(p.total - p.el) : p.open ? fmtT(p.el) : fmtT(Math.max(0, p.total - p.el));
    const r = document.querySelector(`.rrow[data-id="${a.id}"]`);
    if (r) { $('time', r).textContent = txt; $('i', r).style.width = (p.open ? 0 : p.frac * 100) + '%'; }
    const s = document.querySelector(`.srow[data-id="${a.id}"] time`); if (s) s.textContent = txt;
  }
  $$('.srow:not(.run):not(.pre) time').forEach(e => { if (e.textContent) e.textContent = ''; });
}
setInterval(tick, 200);
on('qdoc qstate conn', draw);
on('conn', () => $('#hd').classList.toggle('ok', S.connected));
on('qlog', ({level, text}) => { if (level !== 'info') toast(text, level === 'err'); });

// ---------- Mischer
const db = x => (+x).toFixed(1).replace('.', ',').replace('-', '−') + ' dB';
let mixSig = '';
function drawMix(force) {
  if (pane !== 'Mix') return;
  const box = $('#mix'), ids = [...S.objs.keys()], sig = ids.join();
  if (force || sig !== mixSig) {
    mixSig = sig;
    box.innerHTML = `<div class="frow master"><span class="nm">Master</span><output></output><input type="range" min="-60" max="6" step="0.5" data-master><span></span></div>` +
      (ids.map(id => { const o = S.objs.get(id); return `<div class="frow" data-id="${esc(id)}"><span class="nm"><i style="display:inline-block;width:9px;height:9px;border-radius:50%;background:${objColor(o)}"></i> ${esc(id)}<small>${o.kind === 'mic' ? 'Mikroport' : esc(srcName(o.src))}</small></span><output></output><input type="range" min="-60" max="24" step="0.5"><button>M</button></div>`; }).join('') || '<div class="empty">Keine Objekte in der Szene.</div>');
    $('[data-master]', box).oninput = e => send('/master/gain', +e.target.value);
    $$('.frow[data-id]', box).forEach(r => {
      const o = () => S.objs.get(r.dataset.id);
      $('input', r).oninput = e => send(objPath(o()) + '/gain', +e.target.value, 0.1);
      $('button', r).onclick = () => send(objPath(o()) + '/mute', o().mute ? 0 : 1);
    });
  }
  const m = $('[data-master]', box);
  if (m && document.activeElement !== m && S.meta.master !== undefined) { m.value = S.meta.master; m.previousElementSibling.textContent = db(S.meta.master); }
  $$('.frow[data-id]', box).forEach(r => {
    const o = S.objs.get(r.dataset.id); if (!o) return;
    const i = $('input', r); if (document.activeElement !== i) i.value = o.gain;
    $('output', r).textContent = db(o.gain); $('button', r).classList.toggle('on', o.mute);
  });
}
on('objs meta', () => drawMix(false));

setPane(pane);
connect();
