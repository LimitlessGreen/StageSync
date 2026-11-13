// Knotenkatalog des Graphen – kommt vom Server (`/catalog`, Quelle: core/src/catalog.json), damit Pult, App und Kern
// dieselben Knoten kennen. Hier nur in die Form gebracht, die das Pult benutzt:
// ins:    [Schlüssel, Typ, Name, Vorgabe, {min,max,step,unit}]  – Eingang mit Anschluss; unverbunden gilt der eingetragene Wert
//         Typ 'num' Zahl · 'pos' Position · 'trig' Auslöser · 'snd' Ton (Stereo; Schlüssel immer 'snd', mehrere Verbindungen werden addiert)
// outs:   [Schlüssel, Typ, Name]
// params: [Schlüssel, Art, Name, Vorgabe, Optionen]  – ohne Anschluss; Art 'num' | 'bool' | 'sel' | 'obj'
const C = await (await fetch('/catalog')).json();
const spec = f => { const o = {}; for (const k of ['min', 'max', 'step', 'unit']) if (f[k] !== undefined) o[k] = f[k]; return o; };
const socks = l => l.map(f => [f.k, f.t, f.name]);

export const CATS = C.cats;
export const NODES = Object.fromEntries(Object.entries(C.nodes).map(([type, d]) => [type, {
  name: d.name, cat: d.cat, tip: d.tip,
  ins: d.ins.map(f => [f.k, f.t, f.name, f.def ?? null, spec(f)]),
  outs: socks(d.outs),
  params: d.params.map(f => [f.k, f.kind, f.name, f.def, f.kind === 'sel' ? f.options : spec(f)]),
}]));

// Ziele: feste Knoten, die die Engine kennt
export const OBJ_SOCKS = socks(C.targets.obj.ins);
export const ROOM_SOCKS = socks(C.targets.room.ins);
export const OUT_SOCKS = socks(C.targets.out.ins);
export const STAGE_SOCKS = socks(C.targets.stage.ins);
export const OBJ_OUTS = socks(C.targets.obj.outs);
export const isSnd = k => k === 'snd';
export const MASTER_SOCKS = socks(C.targets.master.ins);
export const MOTION = {path: 'Pfad abfahren', orbit: 'Kreisen', randpos: 'Zufallspositionen', wander: 'Umherwandern', follow: 'Folgen'};
