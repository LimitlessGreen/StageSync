// Hauptmodul: Kopfzeile (Szene, Schleife, Master), Ansichten, Tastatur. Die Bereiche stecken in eigenen Modulen.
import { S, $, $$, h, on, emit, send, esc, connect, popover, toast, clean, select, selObj } from './core.js';
import { G, commit, removeObjLinks, undo, redo } from './graphdoc.js';
import * as map from './map.js';
import * as graph from './grapheditor.js';
import { setTab, upload } from './side.js';
import { whistle } from './inspector.js';
import './timeline.js';
import { cueKey } from './cues.js';

// ---------- Verbindung / Status
on('conn meta', () => {
  $('#status').classList.toggle('ok', S.connected);
  $('#statusT').textContent = S.connected ? `CPU ${(+S.meta.cpu || 0).toFixed(0)} %` : 'getrennt – läuft die Engine?';
  if (S.meta.scene !== undefined) $('#sceneName').textContent = S.meta.scene === 'none' ? '–' : S.meta.scene;
  for (const [id, v] of [['master', S.meta.master], ['mon', S.meta.mon]]) {
    const el = $('#' + id); if (v !== undefined && document.activeElement !== el) { el.value = v; $('#' + id + 'V').textContent = (+v).toFixed(1); }
  }
});
$('#master').oninput = e => { send('/master/gain', +e.target.value); $('#masterV').textContent = (+e.target.value).toFixed(1); };
$('#mon').oninput = e => { send('/monitor/gain', +e.target.value); $('#monV').textContent = (+e.target.value).toFixed(1); };
$('#panic').onclick = () => send('/show/panic');   // Cues, Abläufe und Szene aus – Mikroports bleiben offen
$('#lockBtn').onclick = () => { const l = document.body.classList.toggle('locked'); $('#lockBtn').textContent = l ? '🔒' : '🔓'; $('#lockBtn').classList.toggle('on', l); };
$('#recBtn').onclick = () => send(S.show.rec ? '/rec/stop' : '/rec/start');
$('#binRecBtn').onclick = () => send(S.show.binRec ? '/rec/stop' : '/rec/start', 'bin');
on('show', () => { $('#recBtn').classList.toggle('on', !!S.show.rec); $('#binRecBtn').classList.toggle('on', !!S.show.binRec); });

// ---------- Schleife
on('tl', () => {
  $('#tlPlay').textContent = S.tl.playing ? '⏸' : '▶';
  const l = $('#tlLen'); if (document.activeElement !== l) l.value = Math.round(S.tl.len * 10) / 10;
});
$('#tlPlay').onclick = () => send('/tl/play', S.tl.playing ? 0 : 1);
$('#tlHome').onclick = () => send('/tl/seek', 0);
$('#tlLen').onchange = e => send('/tl/len', +e.target.value);
$('#tlToggle').onclick = () => { document.body.classList.toggle('notl'); map.redraw(); };
$('#glide').onchange = e => { S.glide = Math.max(0, +e.target.value); };

// ---------- Szenen
$('#sceneBtn').onclick = e => popover(e.currentTarget, (p, close) => {
  p.innerHTML = `<h4>Szene laden</h4><div class="list"></div><div class="line"><span class="k">Überblenden</span><input class="num fade" type="number" value="3" min="0" step="0.5"><span class="dim">s</span></div>
    <hr><h4>Aktuellen Stand speichern</h4><div class="line"><input type="text" class="nm" placeholder="Name" value="${S.meta.scene && S.meta.scene !== 'none' ? esc(S.meta.scene) : ''}"><button class="save">Speichern</button></div>`;
  const l = $('.list', p);
  if (!S.scenes.length) l.innerHTML = '<div class="note" style="padding:4px 7px">Noch keine Szenen.</div>';
  for (const n of S.scenes) { const b = h(`<button class="item ${n === S.meta.scene ? 'on' : ''}">${esc(n)}</button>`); b.onclick = () => { send('/scene/load', n, +$('.fade', p).value); select(null); close(); }; l.appendChild(b); }
  $('.save', p).onclick = () => {
    const n = clean($('.nm', p).value); if (!n) return $('.nm', p).focus();
    if (S.scenes.includes(n) && !confirm(`Szene „${n}“ überschreiben?`)) return;
    send('/scene/save', n); toast(`Szene „${n}“ gespeichert`); close();
  };
});

// ---------- Ansichten
function setView(v) {
  S.view = v;
  $$('#viewSeg button').forEach(b => b.classList.toggle('on', b.dataset.view === v));
  $('#stageView').hidden = v === 'graph' || v === 'cues'; $('#graphView').hidden = v === 'stage' || v === 'cues'; $('#cueView').hidden = v !== 'cues';
  document.body.classList.toggle('vcues', v === 'cues'); emit('view');
  $('#views').classList.toggle('split', v === 'split');
  map.redraw(); graph.refresh();
  if (v === 'graph' || v === 'split') setTimeout(graph.fitView, 120);
  try { localStorage.setItem('pult_view', v); } catch (e) {}
}
$$('#viewSeg button').forEach(b => b.onclick = () => setView(b.dataset.view));
$$('#zoomSeg button').forEach(b => b.onclick = () => b.dataset.z === 'fit' ? map.fit() : map.zoom(+b.dataset.z));
$('#addNodeBtn').onclick = e => graph.addMenu(e.currentTarget);
$('#graphFit').onclick = graph.fitView;
$('#graphTidy').onclick = e => { e.currentTarget.classList.toggle('on', !graph.toggleLinkedOnly()); setTimeout(graph.fitView, 80); };

// Timeline-Höhe ziehen
$('#tlResize').onpointerdown = e => {
  const c = $('#center'), start = e.clientY, h0 = $('#timeline').offsetHeight; e.currentTarget.setPointerCapture(e.pointerId);
  e.currentTarget.onpointermove = ev => { c.style.setProperty('--tlH', Math.max(80, Math.min(innerHeight - 200, h0 + start - ev.clientY)) + 'px'); map.redraw(); };
  e.currentTarget.onpointerup = ev => { ev.currentTarget.onpointermove = null; };
};

// ---------- Tastatur
const typing = e => ['INPUT', 'SELECT', 'TEXTAREA'].includes(e.target.tagName) && e.target.type !== 'range';
document.addEventListener('keydown', e => {
  if (typing(e)) return;
  if (S.view === 'cues' && cueKey(e)) return;
  if (e.ctrlKey || e.metaKey) {
    // Rückgängig/Wiederholen für den Graphen (gilt auch für Gruppen-Streifen, Karte und Timeline)
    const k = e.key.toLowerCase();
    if (k === 'z' || k === 'y') { e.preventDefault(); (k === 'y' || e.shiftKey ? redo : undo)(); }
    return;
  }
  const o = selObj();
  if (e.code === 'Space') { e.preventDefault(); send('/tl/play', S.tl.playing ? 0 : 1); }
  else if (e.key === 'p' && !e.repeat && o && S.locos.has(o.id)) whistle(o.id, 1);
  else if (e.key === 'Delete' || e.key === 'Backspace') {
    if (S.sel && S.sel.kind === 'node') graph.deleteSelected();
    else if (o && !S.setup) { removeObjLinks(o.id); commit(); send(`/obj/${o.id}/remove`, 2); select(null); }
  }
  else if (e.key === 'm' && o) send(`/obj/${o.id}/mute`, o.mute ? 0 : 1);
  else if (e.key === 't' && o && o.trig) send(`/obj/${o.id}/trigger`);
  else if (e.key === 'Escape') select(null);
  else if (e.key === '1') setView('stage'); else if (e.key === '2') setView('graph'); else if (e.key === '3') setView('split'); else if (e.key === '4') setView('cues');
});
document.addEventListener('keyup', e => { const o = selObj(); if (e.key === 'p' && o) whistle(o.id, 0); });

// Dateien irgendwo ins Fenster ziehen = importieren
['dragenter', 'dragover'].forEach(ev => document.addEventListener(ev, e => { if (e.dataTransfer.types.includes('Files')) { e.preventDefault(); $('#drop')?.classList.add('over'); } }));
['dragleave', 'drop'].forEach(ev => document.addEventListener(ev, () => $('#drop')?.classList.remove('over')));
document.addEventListener('drop', e => { if (e.dataTransfer.files.length) { e.preventDefault(); upload([...e.dataTransfer.files]); } });

// Auswahl eines Knotens, der nicht mehr existiert, aufheben
on('graph', () => { if (S.sel && S.sel.kind === 'node' && !G.nodes.some(n => n.id === S.sel.id)) select(null); });
on('layout', () => { if (!main.fitted && S.layout) { main.fitted = true; map.fit(); } });
const main = {fitted: false};

let v0 = 'stage'; try { v0 = localStorage.getItem('pult_view') || 'stage'; } catch (e) {}
S.sideTab = ''; setView(v0); setTab('objs'); map.hint();
connect();
