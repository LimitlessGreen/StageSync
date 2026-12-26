// Kern: Zustand, Verbindung zur Brücke, kleine Helfer. Alle Module lesen aus S und hören auf Ereignisse (on/emit).
export const S = {
  connected: false, pin: '', wsPort: 8765,
  speakers: [], sources: [], scenes: [], rooms: [], seqs: [], plugins: [], inputs: 12, fxAvail: false,
  objs: new Map(), locos: new Map(), bigbens: new Map(), meta: {}, meters: [], spk: {trim: [], mute: [], test: []},
  show: {rec: 0, seqRec: '', running: []}, tl: {t: 0, len: 60, playing: true, at: 0},
  fx: {}, room: {name: '', p: {}},
  layout: null, audio: null,
  sel: null,            // {kind: 'obj'|'spk'|'zone'|'node'|'listener', id}
  view: 'stage', sideTab: 'objs', glide: 0, setup: false,
};
try { S.pin = localStorage.getItem('pult_pin') || ''; } catch (e) {}
{ const m = location.hash.match(/pin=([^&]+)/);   // beim Wechsel zum anderen Rechner (Haupt/Backup) reist die PIN mit
  if (m) { S.pin = decodeURIComponent(m[1]); try { localStorage.setItem('pult_pin', S.pin); } catch (e) {} history.replaceState(null, '', location.pathname + location.search); } }

const bus = new EventTarget();
export const on = (names, fn) => names.split(' ').forEach(n => bus.addEventListener(n, e => fn(e.detail)));
export const emit = (name, detail) => bus.dispatchEvent(new CustomEvent(name, {detail}));

export const $ = (s, root = document) => root.querySelector(s);
export const $$ = (s, root = document) => [...root.querySelectorAll(s)];
export const esc = t => String(t ?? '').replace(/[&<>"]/g, c => ({'&': '&amp;', '<': '&lt;', '>': '&gt;', '"': '&quot;'}[c]));
export const clamp = (v, a, b) => Math.max(a, Math.min(b, v));
export const clean = v => v.trim().toLowerCase().replace(/ä/g, 'ae').replace(/ö/g, 'oe').replace(/ü/g, 'ue').replace(/ß/g, 'ss').replace(/[^a-z0-9_]+/g, '_').replace(/^_+|_+$/g, '');
export function h(html) { const t = document.createElement('template'); t.innerHTML = html.trim(); return t.content.firstElementChild; }

let ws;
export function send(addr, ...args) { if (ws && ws.readyState === 1) ws.send(JSON.stringify({addr, args})); }
export const withPin = url => S.pin ? url + (url.includes('?') ? '&' : '?') + 'pin=' + encodeURIComponent(S.pin) : url;
export async function api(path, body) {
  const r = await fetch(withPin(path), body === undefined ? {} : {method: 'POST', body: typeof body === 'string' || body instanceof Blob ? body : JSON.stringify(body)});
  const j = await r.json().catch(() => ({}));
  if (!r.ok) throw new Error(j.error || r.statusText);
  return j;
}

const chunk = (a, n) => Array.from({length: Math.floor(a.length / n)}, (_, i) => a.slice(i * n, i * n + n));
const handlers = {
  '/auth/fail'() {
    const p = prompt('PIN für das Pult:'); if (p === null) return;
    S.pin = p; try { localStorage.setItem('pult_pin', p); } catch (e) {}
  },
  '/setup/speakers'(a) { S.speakers = chunk(a, 4).map(([n, x, y, r]) => ({n, x, y, r})); emit('setup'); loadLayout(); },
  '/setup/sources'(a) { S.sources = chunk(a, 3).map(([def, name, mode]) => ({def, name, mode})); emit('setup'); },
  '/setup/scenes'(a) { S.scenes = a; emit('setup'); },
  '/setup/rooms'(a) { S.rooms = a; emit('setup'); emit('room'); },
  '/setup/seqs'(a) { S.seqs = a; emit('show'); },
  '/setup/inputs'(a) { S.inputs = a[0]; S.fxAvail = !!a[1]; emit('setup'); },
  '/setup/plugins'(a) { try { S.plugins = JSON.parse(a[0]); } catch (e) { S.plugins = []; } emit('setup'); },
  '/state/objs'(a) {
    const seen = new Set(); let changed = false;
    for (const [id, src, kind, x, y, gain, dens, mute, trig, width, rev, lpf, hpf, pitch, lfe, smode, doppler] of chunk(a, 17)) {
      seen.add(id);
      let o = S.objs.get(id);
      if (!o) { o = {}; S.objs.set(id, o); changed = true; }
      Object.assign(o, {id, src, kind, gain, density: dens, mute: !!mute, trig: !!trig, width, rev, lpf, hpf, pitch, lfe, smode, doppler});
      if (!o.hold) { o.x = x; o.y = y; }
    }
    for (const id of [...S.objs.keys()]) if (!seen.has(id)) { S.objs.delete(id); changed = true; }
    if (changed && S.sel && S.sel.kind === 'obj' && !S.objs.has(S.sel.id)) select(null);
    emit('objs', changed);
  },
  '/state/meta'(a) {
    const [scene, room, master, mon, mx, my, cpu] = a;
    S.meta = {scene, room, master, mon, mx, my, cpu}; emit('meta');
  },
  '/meters'(a) { S.meters = a; emit('meters'); },
  '/state/spk'(a) { const n = a.length / 3; S.spk = {trim: a.slice(0, n), mute: a.slice(n, 2 * n), test: a.slice(2 * n)}; emit('spk'); },
  '/state/show'(a) { S.show = {rec: a[0] & 1, binRec: a[0] & 2, seqRec: a[1] || '', running: a.slice(2)}; emit('show'); },
  '/state/loco'(a) {
    const [id, speed, reg, cutoff, brake, cocks, safety, injector, physics, track, dir, target, sampleMix, nbufs] = a;
    S.locos.set(id, {speed, reg, cutoff, brake, cocks, safety, injector, physics, track, dir, target, sampleMix, nbufs}); emit('loco', id);
  },
  '/state/bigben'(a) {
    const [id, anlass, h, m, muffle, tempo, running, clock, mode, has, split, orbit, orbitR, orbitV] = a;
    S.bigbens.set(id, {anlass, h, m, muffle, tempo, running, clock, mode, has, split, orbit, orbitR, orbitV}); emit('bigben', id);
  },
  '/bigben/strike'(a) { emit('bbstrike', {id: a[0], bell: a[1]}); },
  '/state/tl'(a) { S.tl = {t: a[0], len: a[1], playing: !!a[2], at: performance.now()}; emit('tl'); },
  '/state/fx'(a) { try { S.fx = JSON.parse(a[0]); } catch (e) { S.fx = {}; } emit('fx'); },
  '/state/room'(a) { try { S.room = JSON.parse(a[0]); } catch (e) {} emit('room'); },
  '/graph/state'(a) { emit('graphIn', {json: a[0], tag: a[1] || ''}); },
};

export const handle = (addr, fn) => { handlers[addr] = fn; };   // weitere Module (Showrunner) hängen sich hier ein

export function tlNow() {   // Abspielposition zwischen zwei Meldungen hochrechnen
  const {t, len, playing, at} = S.tl;
  return playing ? (t + (performance.now() - at) / 1000) % len : t;
}

export async function connect() {
  try { const c = await (await fetch('/cfg')).json(); S.wsPort = c.ws; } catch (e) {}
  const open = () => {
    ws = new WebSocket(`ws://${location.hostname || 'localhost'}:${S.wsPort}`);
    ws.onopen = () => { if (S.pin) ws.send(JSON.stringify({pin: S.pin})); S.connected = true; emit('conn'); };
    ws.onclose = () => { S.connected = false; emit('conn'); setTimeout(open, 1000); };
    ws.onmessage = e => { const m = JSON.parse(e.data); const f = handlers[m.addr]; if (f) f(m.args); };
  };
  open(); loadLayout();
}

export async function loadLayout() { try { S.layout = await api('/layout'); emit('layout'); } catch (e) {} }

export function select(sel) {
  const same = (a, b) => (!a && !b) || (a && b && a.kind === b.kind && a.id === b.id);
  if (same(S.sel, sel)) return;
  S.sel = sel; emit('sel');
}
export const selObj = () => S.sel && S.sel.kind === 'obj' ? S.objs.get(S.sel.id) : null;
export const objPath = o => o.kind === 'mic' ? '/mic/' + o.id.slice(3) : '/obj/' + o.id;

let toastT;
export function toast(msg, err) {
  const t = $('#toast'); t.textContent = msg; t.className = err ? 'err' : ''; t.hidden = false;
  clearTimeout(toastT); toastT = setTimeout(() => t.hidden = true, err ? 5000 : 2200);
}

// Popover an einem Element (oder an Bildschirmkoordinaten). build(el, close) füllt den Inhalt.
export function popover(anchor, build) {
  const p = $('#pop'); p.innerHTML = ''; p.hidden = false;
  const close = () => { p.hidden = true; document.removeEventListener('pointerdown', away, true); document.removeEventListener('keydown', key, true); };
  const away = e => { if (!p.contains(e.target)) close(); };
  const key = e => { if (e.key === 'Escape') close(); };
  build(p, close);
  const r = anchor.getBoundingClientRect ? anchor.getBoundingClientRect() : {left: anchor.x, bottom: anchor.y, top: anchor.y, right: anchor.x};
  const w = p.offsetWidth, hh = p.offsetHeight;
  p.style.left = clamp(r.left, 6, innerWidth - w - 6) + 'px';
  p.style.top = (r.bottom + hh + 6 > innerHeight ? Math.max(6, r.top - hh - 4) : r.bottom + 4) + 'px';
  setTimeout(() => { document.addEventListener('pointerdown', away, true); document.addEventListener('keydown', key, true); }, 0);
  return close;
}

// Anzeige-Namen und Farben
export const MODES = {loop: 'Schleife', textur: 'Textur', scatter: 'Streuung', oneshot: 'Einzelton', synth: 'Synthese', input: 'Eingang'};
const SRC_COL = {src_loco: '#ff7b3a', src_waves: '#4f8fd8', src_gulls: '#e8e8e8', src_engine: '#c9733b', src_bell: '#e0c03a', src_bigben: '#c8a24a', src_whistle: '#d85a9a'};
const MODE_COL = {loop: '#4f8fd8', textur: '#3fb0a0', scatter: '#d9dde4', oneshot: '#e0c03a', input: '#b98cf0'};
export const objColor = o => o.kind === 'mic' ? '#3ddc84' : SRC_COL[o.src] || MODE_COL[o.smode] || '#aaa';
export function srcName(def) {
  const s = S.sources.find(x => x.def === def); if (s) return s.name;
  if (def.startsWith('in:')) return 'Eingang ' + def.slice(3).replace('+', '+');
  return def.replace('src_', '').replace('lib:', '').replace('file:', '');
}

// Objekt-Parameter: Bereich, Anzeige, Regler-Skala (Filter logarithmisch). Auch Wertebereich für Timeline-Kurven.
const hz = v => v >= 1000 ? (v / 1000).toFixed(1) + ' k' : Math.round(v) + ' Hz';
const pct = v => Math.round(v * 100) + ' %';
export const PARAMS = {
  gain: {name: 'Pegel', min: -60, max: 24, step: 0.5, fmt: v => (+v).toFixed(1) + ' dB', tip: 'Lautstärke des Objekts (gilt für 10 m Abstand)'},
  density: {name: 'Dichte', min: 0, max: 1, step: 0.01, fmt: pct, tip: 'Häufigkeit der Ereignisse bzw. Körnung'},
  width: {name: 'Breite', min: 0, max: 80, step: 0.5, fmt: v => (+v).toFixed(1) + ' m', tip: 'Radius der Klangfläche: 0 = Punkt, groß = umhüllend'},
  rev: {name: 'Hall', min: 0, max: 3, step: 0.05, fmt: pct, tip: 'Anteil im Raumhall (100 % = normal, wächst zusätzlich mit der Entfernung)'},
  lpf: {name: 'Höhen', min: 200, max: 20000, log: true, fmt: hz, tip: 'Tiefpass: dumpfer = weiter weg / hinter einer Wand'},
  hpf: {name: 'Tiefen', min: 20, max: 4000, log: true, fmt: hz, tip: 'Hochpass: dünner'},
  pitch: {name: 'Tonhöhe', min: 0.5, max: 2, step: 0.01, fmt: v => '×' + (+v).toFixed(2), tip: 'Abspieltempo/Tonhöhe (nur Aufnahmen)'},
  lfe: {name: 'Sub', min: 0, max: 2, step: 0.05, fmt: pct, tip: 'Anteil auf dem Subwoofer'},
  doppler: {name: 'Doppler', min: 0, max: 1.5, step: 0.05, fmt: pct, tip: 'Laufzeit-Effekt bei Bewegung (Tonhöhenverschiebung beim Vorbeifahren/Kreisen): 0 = aus, 100 % = physikalisch'},
};
export const ROOM_PARAMS = {
  t60: {name: 'Nachhall', min: 0.1, max: 8, step: 0.05, fmt: v => (+v).toFixed(2) + ' s', tip: 'Nachhallzeit'},
  size: {name: 'Größe', min: 0.2, max: 4, step: 0.05, fmt: v => '×' + (+v).toFixed(2), tip: 'Raumgröße (Abstand der Reflexionen)'},
  damp: {name: 'Dämpfung', min: 500, max: 16000, log: true, fmt: hz, tip: 'Höhen im Nachhall: niedrig = dumpf (Holz, Stoff), hoch = hart (Glas, Stein)'},
  pre: {name: 'Vorlauf', min: 0, max: 0.2, step: 0.002, fmt: v => Math.round(v * 1000) + ' ms', tip: 'Zeit bis zum ersten Hall'},
  amp: {name: 'Pegel', min: 0, max: 2, step: 0.01, fmt: pct, tip: 'Lautstärke des eingebauten Halls (0 = aus, z. B. wenn ein Hall-Plugin übernimmt)'},
};
// Regler <-> Wert (logarithmisch für Filter)
export const toSlider = (spec, v) => spec.log ? Math.log10(clamp(v, spec.min, spec.max)) : v;
export const fromSlider = (spec, s) => spec.log ? Math.pow(10, s) : s;
export function sliderAttrs(spec) {
  return spec.log ? `min="${Math.log10(spec.min)}" max="${Math.log10(spec.max)}" step="0.005"` : `min="${spec.min}" max="${spec.max}" step="${spec.step}"`;
}
