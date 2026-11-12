// Knotenkatalog des Steuergraphen – Gegenstück zu ~gFuncs in engine/control.scd.
// ins:    [Schlüssel, Typ, Name, Vorgabe, {min,max,step,unit}]  – Eingang mit Anschluss; unverbunden gilt der eingetragene Wert
//         Typ 'num' Zahl · 'pos' Position (x/y in m) · 'trig' Auslöser · 'snd' Ton (Stereo; Schlüssel immer 'snd', mehrere Verbindungen werden addiert)
// outs:   [Schlüssel, Typ, Name]
// params: [Schlüssel, Art, Name, Vorgabe, Optionen]  – ohne Anschluss; Art 'num' | 'bool' | 'sel' | 'obj'
import { PARAMS, ROOM_PARAMS } from './core.js';

export const CATS = ['Ton', 'Bewegung', 'Zeit', 'Wert', 'Rechnen'];
const SND_IN = ['snd', 'snd', 'Ton ein', null], SND_OUT = [['snd', 'snd', 'Ton aus']];
export const NODES = {
  // ---- Ton: Eingang links, Ausgang rechts – Gegenstück zu engine/audiograph.scd
  fxchain: {name: 'Effekte (VST3)', cat: 'Ton', tip: 'Kette aus VST3-Plugins. Plugins im Inspektor hinzufügen; ◆ an einem Regler automatisiert ihn.',
    ins: [SND_IN], outs: SND_OUT, params: []},
  verb: {name: 'Hall', cat: 'Ton', tip: 'Eigener Hall (Stereo). Z. B. mehrere Objekte → Hall → „Lautsprecher diffus“ oder in ein Objekt (dann hat der Hall eine Position).',
    ins: [SND_IN, ['t60', 'num', 'Nachhall', 2, {min: 0.1, max: 20, step: 0.1, unit: 's'}], ['size', 'num', 'Raumgröße', 1, {min: 0.2, max: 3, step: 0.05}],
      ['damp', 'num', 'Dämpfung ab', 6000, {min: 200, max: 20000, step: 100, unit: 'Hz'}], ['pre', 'num', 'Vorverzögerung', 0.02, {min: 0, max: 0.25, step: 0.005, unit: 's'}],
      ['mix', 'num', 'Anteil Hall', 1, {min: 0, max: 1, step: 0.05}]],
    outs: SND_OUT, params: []},
  echo: {name: 'Echo', cat: 'Ton', tip: 'Wiederholungen (Ping-Pong links/rechts), z. B. Felswand, Hafenbecken.',
    ins: [SND_IN, ['time', 'num', 'Abstand', 0.35, {min: 0.02, max: 2, step: 0.01, unit: 's'}], ['fb', 'num', 'Rückkopplung', 0.4, {min: 0, max: 0.95, step: 0.05}],
      ['damp', 'num', 'Dämpfung ab', 5000, {min: 200, max: 20000, step: 100, unit: 'Hz'}], ['mix', 'num', 'Anteil Echo', 0.5, {min: 0, max: 1, step: 0.05}],
      ['spread', 'num', 'Breite', 0.5, {min: 0, max: 1, step: 0.05}]],
    outs: SND_OUT, params: []},
  filter: {name: 'Filter / Pegel', cat: 'Ton', tip: 'Tiefpass, Hochpass und Pegel – z. B. vor einem Hall nur die Höhen schicken.',
    ins: [SND_IN, ['gain', 'num', 'Pegel', 0, {min: -90, max: 24, step: 0.5, unit: 'dB'}], ['lpf', 'num', 'Tiefpass', 20000, {min: 100, max: 20000, step: 100, unit: 'Hz'}],
      ['hpf', 'num', 'Hochpass', 20, {min: 20, max: 8000, step: 10, unit: 'Hz'}]],
    outs: SND_OUT, params: []},

  path: {name: 'Pfad', cat: 'Bewegung', tip: 'Fährt eine gezeichnete Strecke ab. Punkte auf der Karte ziehen; Doppelklick auf die Linie = neuer Punkt.',
    ins: [['phase', 'num', 'Stelle 0–1', null]],
    outs: [['pos', 'pos', 'Position'], ['phase', 'num', 'Stelle']],
    params: [['dur', 'num', 'Dauer je Runde', 20, {min: 0.5, max: 3600, step: 0.5, unit: 's'}],
      ['mode', 'sel', 'Ablauf', 'pingpong', {loop: 'im Kreis', pingpong: 'hin und zurück', once: 'einmal'}],
      ['closed', 'bool', 'geschlossen', false], ['smooth', 'bool', 'weiche Kurven', true]]},
  orbit: {name: 'Kreisen', cat: 'Bewegung', tip: 'Kreis- oder Ellipsenbahn um einen Mittelpunkt.',
    ins: [['center', 'pos', 'Mittelpunkt', null], ['rx', 'num', 'Radius quer', 10, {min: 0, max: 500, step: 0.5, unit: 'm'}],
      ['ry', 'num', 'Radius tief', 10, {min: 0, max: 500, step: 0.5, unit: 'm'}], ['period', 'num', 'Umlaufzeit', 20, {min: 0.5, max: 3600, step: 0.5, unit: 's'}]],
    outs: [['pos', 'pos', 'Position']],
    params: [['dir', 'sel', 'Richtung', 1, {1: 'im Uhrzeigersinn', '-1': 'gegen den Uhrzeigersinn'}], ['phase', 'num', 'Startstelle 0–1', 0, {min: 0, max: 1, step: 0.05}]]},
  randpos: {name: 'Zufallsposition', cat: 'Bewegung', tip: 'Springt (oder gleitet) in Abständen an eine zufällige Stelle der Fläche. „Sprung“ kann ein Objekt auslösen.',
    ins: [['center', 'pos', 'Mittelpunkt', null], ['trig', 'trig', 'Sprung jetzt', null],
      ['interval', 'num', 'Abstand', 8, {min: 0.1, max: 600, step: 0.1, unit: 's'}], ['glide', 'num', 'Gleitzeit', 0, {min: 0, max: 120, step: 0.1, unit: 's'}]],
    outs: [['pos', 'pos', 'Position'], ['trig', 'trig', 'Sprung']],
    params: [['shape', 'sel', 'Fläche', 'rect', {rect: 'Rechteck', circle: 'Ellipse'}], ['w', 'num', 'Breite', 20, {min: 0, max: 2000, step: 0.5, unit: 'm'}],
      ['h', 'num', 'Tiefe', 20, {min: 0, max: 2000, step: 0.5, unit: 'm'}], ['jitter', 'num', 'Unregelmäßigkeit', 0.3, {min: 0, max: 1, step: 0.05}]]},
  wander: {name: 'Umherwandern', cat: 'Bewegung', tip: 'Treibt weich und ziellos um einen Mittelpunkt.',
    ins: [['center', 'pos', 'Mittelpunkt', null], ['radius', 'num', 'Radius', 8, {min: 0, max: 500, step: 0.5, unit: 'm'}],
      ['period', 'num', 'Zeit je Abschnitt', 8, {min: 0.5, max: 600, step: 0.5, unit: 's'}]],
    outs: [['pos', 'pos', 'Position']], params: []},
  follow: {name: 'Folgen', cat: 'Bewegung', tip: 'Position eines anderen Objekts oder Mikroports (Tracking).',
    ins: [['lag', 'num', 'Trägheit', 0.5, {min: 0, max: 20, step: 0.1, unit: 's'}]],
    outs: [['pos', 'pos', 'Position']], params: [['target', 'obj', 'Ziel', '']]},
  offset: {name: 'Versetzen', cat: 'Bewegung', tip: 'Verschiebt, dreht und skaliert eine Position.',
    ins: [['pos', 'pos', 'Position', null], ['dx', 'num', 'quer', 0, {step: 0.5, unit: 'm'}], ['dy', 'num', 'tief', 0, {step: 0.5, unit: 'm'}],
      ['scale', 'num', 'Maßstab', 1, {step: 0.05}], ['rot', 'num', 'Drehung', 0, {step: 1, unit: '°'}]],
    outs: [['pos', 'pos', 'Position']], params: []},
  xy: {name: 'x/y → Position', cat: 'Bewegung', ins: [['x', 'num', 'x quer', 0, {step: 0.5, unit: 'm'}], ['y', 'num', 'y tief', 0, {step: 0.5, unit: 'm'}]],
    outs: [['pos', 'pos', 'Position']], params: []},
  split: {name: 'Position → x/y', cat: 'Bewegung', ins: [['pos', 'pos', 'Position', null]], outs: [['x', 'num', 'x quer'], ['y', 'num', 'y tief']], params: []},

  curve: {name: 'Kurve', cat: 'Zeit', tip: 'Verlauf über die Schleife – wird in der Timeline gezeichnet.',
    ins: [['phase', 'num', 'Stelle 0–1', null]], outs: [['val', 'num', 'Wert']],
    params: [['wrap', 'bool', 'über das Schleifenende verbinden', true], ['lo', 'num', 'Anzeige von', 0, {step: 0.1}], ['hi', 'num', 'Anzeige bis', 1, {step: 0.1}]]},
  time: {name: 'Zeit', cat: 'Zeit', tip: 'Abspielposition der Schleife.', ins: [], outs: [['t', 'num', 'Sekunden'], ['phase', 'num', 'Stelle 0–1']], params: []},
  clock: {name: 'Takt', cat: 'Zeit', tip: 'Löst regelmäßig (oder unregelmäßig) aus.',
    ins: [['interval', 'num', 'Abstand', 5, {min: 0.1, max: 600, step: 0.1, unit: 's'}]], outs: [['trig', 'trig', 'Auslöser']],
    params: [['jitter', 'num', 'Unregelmäßigkeit', 0, {min: 0, max: 1, step: 0.05}]]},

  lfo: {name: 'Schwingung', cat: 'Wert', tip: 'Gleichmäßiges Auf und Ab zwischen zwei Werten.',
    ins: [['period', 'num', 'Dauer', 10, {min: 0.05, max: 3600, step: 0.5, unit: 's'}], ['min', 'num', 'von', 0, {step: 0.1}], ['max', 'num', 'bis', 1, {step: 0.1}]],
    outs: [['val', 'num', 'Wert']],
    params: [['shape', 'sel', 'Form', 'sine', {sine: 'Sinus', tri: 'Dreieck', saw: 'Rampe', square: 'Rechteck'}], ['phase', 'num', 'Startstelle 0–1', 0, {min: 0, max: 1, step: 0.05}]]},
  noise: {name: 'Zufall weich', cat: 'Wert', tip: 'Wandert zufällig und weich zwischen zwei Werten (z. B. Wind, Brandung).',
    ins: [['period', 'num', 'Zeit je Abschnitt', 5, {min: 0.05, max: 600, step: 0.5, unit: 's'}], ['min', 'num', 'von', 0, {step: 0.1}], ['max', 'num', 'bis', 1, {step: 0.1}]],
    outs: [['val', 'num', 'Wert']], params: []},
  rand: {name: 'Zufall Stufen', cat: 'Wert', tip: 'Wählt in Abständen einen neuen Zufallswert.',
    ins: [['trig', 'trig', 'neu jetzt', null], ['interval', 'num', 'Abstand', 5, {min: 0.1, max: 600, step: 0.1, unit: 's'}],
      ['min', 'num', 'von', 0, {step: 0.1}], ['max', 'num', 'bis', 1, {step: 0.1}], ['glide', 'num', 'Gleitzeit', 0, {min: 0, max: 120, step: 0.1, unit: 's'}]],
    outs: [['val', 'num', 'Wert'], ['trig', 'trig', 'Wechsel']], params: [['jitter', 'num', 'Unregelmäßigkeit', 0.3, {min: 0, max: 1, step: 0.05}]]},
  num: {name: 'Zahl', cat: 'Wert', ins: [['value', 'num', 'Wert', 0, {step: 0.1}]], outs: [['val', 'num', 'Wert']], params: []},

  math: {name: 'Rechnen', cat: 'Rechnen', ins: [['a', 'num', 'A', 0, {step: 0.1}], ['b', 'num', 'B', 0, {step: 0.1}]], outs: [['val', 'num', 'Ergebnis']],
    params: [['op', 'sel', 'Rechenart', 'add', {add: 'A + B', sub: 'A − B', mul: 'A × B', div: 'A ÷ B', min: 'kleinerer', max: 'größerer', pow: 'A hoch B', mod: 'Rest', gt: 'A > B → 1'}]]},
  map: {name: 'Bereich umrechnen', cat: 'Rechnen', tip: 'Rechnet einen Wertebereich in einen anderen um (z. B. 0–1 → −30…0 dB).',
    ins: [['val', 'num', 'Wert', 0, {step: 0.1}], ['inMin', 'num', 'von (ein)', 0, {step: 0.1}], ['inMax', 'num', 'bis (ein)', 1, {step: 0.1}],
      ['outMin', 'num', 'von (aus)', 0, {step: 0.1}], ['outMax', 'num', 'bis (aus)', 1, {step: 0.1}]],
    outs: [['val', 'num', 'Wert']], params: [['clamp', 'bool', 'begrenzen', true]]},
};

// Ziele: feste Knoten, die die Engine kennt
export const OBJ_SOCKS = [['snd', 'snd', 'Ton ein'], ['pos', 'pos', 'Position'], ...Object.entries(PARAMS).map(([k, p]) => [k, 'num', p.name]), ['trigger', 'trig', 'Auslösen']];
export const ROOM_SOCKS = [['snd', 'snd', 'Ton → Raumhall'], ...Object.entries(ROOM_PARAMS).map(([k, p]) => [k, 'num', p.name])];
export const OUT_SOCKS = [['snd', 'snd', 'Ton']];
export const OBJ_OUTS = [['snd', 'snd', 'Ton aus']];
export const isSnd = k => k === 'snd';
export const MASTER_SOCKS = [['gain', 'num', 'Pegel dB']];
export const MOTION = {path: 'Pfad abfahren', orbit: 'Kreisen', randpos: 'Zufallspositionen', wander: 'Umherwandern', follow: 'Folgen'};
