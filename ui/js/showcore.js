// Showrunner – gemeinsamer Kern für das Pult (cues.js) und die Rollen-Ansichten (remote.js):
// Stand der Cue-Liste, Befehle, Anzeige-Texte, Wechsel zum anderen Rechner (Haupt/Backup).
import { S, on, emit, send, handle, srcName } from './core.js';

export const Q = {
  doc: null,                                                        // {name, settings, cues}
  state: {playhead: '', active: [], standby: false, role: 'main', peers: [], tc: '', undo: 0, out: {}},
  at: 0, shows: [], media: [],
};

handle('/show/doc', a => { try { Q.doc = JSON.parse(a[0]); } catch (e) { return; } emit('qdoc'); });
handle('/show/state', a => { try { Q.state = JSON.parse(a[0]); } catch (e) { return; } Q.at = performance.now(); emit('qstate'); });
handle('/show/list', a => { Q.shows = a; emit('qlist'); });
handle('/show/media', a => { try { Q.media = JSON.parse(a[0]); } catch (e) { return; } emit('qmedia'); });
handle('/show/log', a => emit('qlog', {level: a[0], text: a[1]}));
handle('/show/added', a => emit('qadded', {id: a[0], tag: a[1]}));

export const op = o => send('/show/op', JSON.stringify(o));
export const cues = () => (Q.doc ? Q.doc.cues : []);
export const cue = id => cues().find(c => c.id === id);
// Cues der Liste, in der GO weitergeht. Weitere Listen, Carts und Audio-Dateien bearbeitet man in der App.
const listOf = c => { let n = 0; while (c.group && cue(c.group) && n++ < 12) c = cue(c.group); return c.inlist || ''; };
export const listCues = () => (Q.doc && Q.doc.lists ? cues().filter(c => listOf(c) === (Q.state.list || '')) : cues());
export const activeOf = id => Q.state.active.find(a => a.id === id);

export const TYPES = {
  audio: {name: 'Audio', ico: '♪', col: '#b39cff', tip: 'Klang aus der Bibliothek als Objekt im Raum'},
  video: {name: 'Bild', ico: '▣', col: '#f29bd0', tip: 'Film, Standbild, Text, Kamera oder Farbfläche auf einer Leinwand'},
  scene: {name: 'Szene', ico: '◎', col: '#d3c4a2', tip: 'Soundscape-Szene laden'},
  fade: {name: 'Fade', ico: '◢', col: '#b39cff', tip: 'Pegel eines Cues, Objekts oder des Masters fahren'},
  stop: {name: 'Stopp', ico: '■', col: '#a3a3a1', tip: 'Cue anhalten (ohne Ziel: alle)'},
  engine: {name: 'Engine', ico: '⚙', col: '#9cc9cf', tip: 'Beliebiger Befehl an die Soundscape-Engine'},
  seq: {name: 'Ablauf', ico: '≋', col: '#d3c4a2', tip: 'Aufgezeichneten Ablauf starten'},
  ma3: {name: 'MA3', ico: '☀', col: '#ffad6b', tip: 'Befehl an die grandMA3 (Kommandozeile über OSC)'},
  osc: {name: 'OSC', ico: '⇢', col: '#9cc9cf', tip: 'OSC-Nachricht an ein fremdes Gerät'},
  midi: {name: 'MIDI', ico: '♬', col: '#9cc9cf', tip: 'Note, Controller oder Programmwechsel'},
  msc: {name: 'MSC', ico: '⌁', col: '#9cc9cf', tip: 'MIDI Show Control'},
  wait: {name: 'Warten', ico: '◷', col: '#a3a3a1', tip: 'Pause in einer Kette'},
  memo: {name: 'Notiz', ico: '✎', col: '#a3a3a1', tip: 'Hinweis ohne Wirkung'},
  group: {name: 'Gruppe', ico: '▤', col: '#a3a3a1', tip: 'Mehrere Cues zusammenfassen'},
  start: {name: 'Start', ico: '▶', col: '#a3a3a1', tip: 'Einen anderen Cue starten'},
  goto: {name: 'Gehe zu', ico: '↪', col: '#a3a3a1', tip: 'Playhead auf einen anderen Cue setzen'},
  pause: {name: 'Anhalten', ico: '⏸', col: '#a3a3a1', tip: 'Cue anhalten; noch einmal: weiter'},
  load: {name: 'Laden', ico: '⇥', col: '#a3a3a1', tip: 'Cue ab einer bestimmten Stelle bereitlegen'},
  devamp: {name: 'Schleife verlassen', ico: '↷', col: '#a3a3a1', tip: 'Schleife einer Audio-Datei zu Ende spielen und verlassen'},
  reset: {name: 'Zurücksetzen', ico: '↺', col: '#a3a3a1', tip: 'Zurück auf Anfang'},
  arm: {name: 'Scharf', ico: '◉', col: '#a3a3a1', tip: 'Cue für diesen Lauf scharf schalten'},
  disarm: {name: 'Unscharf', ico: '○', col: '#a3a3a1', tip: 'Cue für diesen Lauf unscharf schalten'},
  target: {name: 'Zielwechsel', ico: '⌖', col: '#a3a3a1', tip: 'Einem Cue für diesen Lauf ein anderes Ziel geben'},
};
export const MODES = {all: 'alle zugleich', first: 'der Reihe nach', playlist: 'Playlist', random: 'zufällig einer', one: 'nur der erste'};
export const CONT = {none: '', continue: '↓', follow: '⤓'};
export const CONT_NAME = {none: 'wartet auf GO', continue: 'nächster startet mit', follow: 'nächster folgt danach'};

const ref = id => { const c = cue(id); return c ? `${c.number} ${c.name || TYPES[c.type].name}`.trim() : '–'; };
// Bild-Cues: Quelle und gefahrene Werte in Worten
const picName = c => {
  const src = c.src || '', rest = src.slice(src.indexOf(':') + 1);
  if (src === 'text') return (c.text || '').trim() ? `„${c.text.trim().replace(/\s+/g, ' ')}“` : 'Text';
  if (src.startsWith('cam:')) return 'Kamera ' + rest;
  if (src.startsWith('color:')) return 'Farbe ' + rest;
  return src ? rest : 'kein Bild gewählt';
};
const PIC = {x: ['quer', 100, ' %'], y: ['hoch', 100, ' %'], scale: ['Größe', 100, ' %'], rot: ['Drehung', 1, '°'], opacity: ['Deckkraft', 100, ' %'],
  bright: ['Helligkeit', 100, ' %'], contrast: ['Kontrast', 100, ' %'], sat: ['Sättigung', 100, ' %'], hue: ['Farbton', 1, '°']};
const picText = p => Object.entries(p || {}).filter(([k]) => PIC[k]).map(([k, v]) => `${PIC[k][0]} ${+(v * PIC[k][1]).toFixed(1)}${PIC[k][2]}`).join(' · ');
export const cueName = c => c.name || ({audio: c.src ? srcName(c.src) : '', video: c.src ? picName(c) : '', scene: c.scene, seq: c.seq, ma3: c.cmd, osc: c.addr, engine: c.addr}[c.type]) || TYPES[c.type].name;
// Kurzbeschreibung für die Liste: was der Cue tut
export function cueInfo(c) {
  const patch = id => { const p = Q.doc.settings.patches.find(x => x.id === id); return p ? p.name : (id || 'kein Ziel'); };
  switch (c.type) {
    case 'audio': return c.src ? `${srcName(c.src)} · ${(+c.gain).toFixed(0)} dB` : 'kein Klang gewählt';
    case 'scene': return c.scene ? `${c.scene} · ${c.fade} s` : 'keine Szene gewählt';
    case 'video': return picName(c) + (c.layer ? ` · Ebene ${c.layer}` : '');
    case 'fade': {
      const to = [c.only === 'pic' ? '' : `${c.gain} dB`, picText(c.pic)].filter(Boolean).join(' · ');
      return `${c.obj || ref(c.target)} ${c.rel ? 'um' : '→'} ${to} in ${c.time} s${c.stop ? ', dann Stopp' : ''}`;
    }
    case 'stop': return c.target ? `${ref(c.target)} · ${c.time} s` : `alle Cues · ${c.time} s`;
    case 'engine': return `${c.addr} ${c.args}`;
    case 'seq': return c.seq || 'kein Ablauf gewählt';
    case 'ma3': return `${patch(c.patch)}: ${c.cmd}`;
    case 'osc': return `${patch(c.patch)}: ${c.addr} ${c.args}`;
    case 'midi': return `${{note_on: 'Note an', note_off: 'Note aus', cc: 'Controller', pc: 'Programm'}[c.kind]} Kanal ${c.ch} · ${c.d1}${c.kind === 'pc' ? '' : ' / ' + c.d2}`;
    case 'msc': return `${c.cmd.toUpperCase()}${c.cue ? ' Cue ' + c.cue : ''}${c.list ? ' Liste ' + c.list : ''} · Gerät ${c.dev}`;
    case 'wait': return `${c.time} s`;
    case 'group': return MODES[c.mode] || '';
    case 'start': case 'goto': case 'load': case 'devamp': case 'arm': case 'disarm': return ref(c.target);
    case 'pause': return c.target ? ref(c.target) : 'alle laufenden Cues';
    case 'reset': return c.target ? ref(c.target) : 'ganze Show';
    case 'target': return `${ref(c.target)} zielt auf ${ref(c.to)}`;
    default: return '';
  }
}
export const fmtT = s => { s = Math.max(0, s); const m = Math.floor(s / 60); return `${m}:${(s - m * 60).toFixed(1).padStart(4, '0')}`; };
// Fortschritt eines laufenden Cues, zwischen zwei Meldungen hochgerechnet
export function progress(a) {
  const el = a.el + (performance.now() - Q.at) / 1000;
  if (a.state === 'pre') return {pre: true, el, total: a.pre, frac: a.pre > 0 ? Math.min(1, el / a.pre) : 1};
  return {pre: false, el, total: a.dur, frac: a.dur > 0 ? Math.min(1, el / a.dur) : 0, open: a.dur < 0};
}

// ---------- Haupt- und Backup-Rechner: Bedienplätze wechseln von selbst zum Rechner, der die Show fährt
let lostAt = 0, probing = false;
const hop = base => { location.href = base + location.pathname + location.search + (S.pin ? '#pin=' + encodeURIComponent(S.pin) : ''); };
async function probe() {
  if (S.connected || probing || !Q.state.peers.length) return;
  if (performance.now() - lostAt < 3000) return;
  probing = true;
  for (const base of Q.state.peers) {
    try {
      const c = await (await fetch(base + '/cfg', {signal: AbortSignal.timeout(1500)})).json();
      if (!c.standby && !S.connected) return hop(base);
    } catch (e) {}
  }
  probing = false;
}
on('conn', () => { if (!S.connected && !lostAt) lostAt = performance.now(); if (S.connected) lostAt = 0; });
setInterval(probe, 1000);
export const otherMachine = () => Q.state.peers[0] && hop(Q.state.peers[0]);
