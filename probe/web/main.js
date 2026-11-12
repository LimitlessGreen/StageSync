// Browser-Wirt der Probe: derselbe Rust-Kern (WebAssembly) steuert SuperSonic statt scsynth.
import { SuperSonic } from "./node_modules/supersonic-scsynth/dist/supersonic.js";
import initCore, { WCore, bundle, fingerprint } from "./pkg/stagecore.js";

const $ = (id) => document.getElementById(id);
const log = (s) => ($("log").textContent = s);
const probe = (window.probe = { events: 0, rms: 0, peak: 0, state: "idle" });

let sonic, core, timer, t0, analyser;

function unpack(bytes) {
  const out = [];
  const dv = new DataView(bytes.buffer, bytes.byteOffset, bytes.byteLength);
  let p = 0;
  while (p < bytes.length) {
    const t = dv.getFloat64(p, true);
    const n = dv.getUint32(p + 8, true);
    out.push({ t, msg: bytes.subarray(p + 12, p + 12 + n) });
    p += 12 + n;
  }
  return out;
}

function send(packed) {
  for (const e of unpack(packed)) {
    sonic.sendOSC(bundle(t0 + e.t, e.msg));
    probe.events++;
  }
}

const now = () => sonic.clock.now() - t0;

async function start() {
  $("start").disabled = true;
  probe.state = "booting";
  await initCore();
  const json = await (await fetch("./scene/hafen.json")).text();
  probe.fingerprint = fingerprint(json, 30);
  sonic = new SuperSonic({
    baseURL: "./node_modules/supersonic-scsynth/dist/",
    coreBaseURL: "./node_modules/supersonic-scsynth-core/",
    synthdefBaseURL: "./defs/",
    sampleBaseURL: "./samples/",
    autoConnect: false,
  });
  await sonic.init();
  probe.mode = sonic.mode;
  analyser = sonic.audioContext.createAnalyser();
  analyser.fftSize = 2048;
  sonic.node.connect(analyser);
  sonic.node.connect(sonic.audioContext.destination);

  for (const d of ["pr_loop", "pr_shot", "pr_room"]) await sonic.loadSynthDef(`./defs/${d}.scsyndef`);
  core = new WCore(json);
  for (const s of JSON.parse(core.samples()))
    await sonic.loadSample(s.buf, `./samples/${s.src}/${String(s.index).padStart(2, "0")}.wav`);

  t0 = sonic.clock.now() + 0.2;
  send(core.start());
  timer = setInterval(() => {
    send(core.advance(now() + 0.3));
    const buf = new Float32Array(analyser.fftSize);
    analyser.getFloatTimeDomainData(buf);
    let sum = 0, peak = 0;
    for (const v of buf) { sum += v * v; peak = Math.max(peak, Math.abs(v)); }
    probe.rms = Math.sqrt(sum / buf.length);
    probe.peak = Math.max(probe.peak, peak);
    probe.t = now();
    log(`läuft ${probe.t.toFixed(1)} s · Ereignisse ${probe.events} · Pegel ${probe.rms.toFixed(4)} · Modus ${probe.mode}`);
  }, 50);
  probe.state = "running";
  $("stop").disabled = false;
}

function stop() {
  clearInterval(timer);
  sonic.send("/g_freeAll", 0);
  probe.state = "stopped";
  $("stop").disabled = true;
  log("gestoppt – Seite neu laden für einen neuen Start");
}

function bind(input, out, id, param) {
  $(input).oninput = (e) => {
    const v = Number(e.target.value);
    $(out).textContent = v;
    if (core) send(core.set(id, param, v, now()));
  };
}

$("start").onclick = () => start().catch((e) => { probe.state = "error"; probe.error = String(e); log("Fehler: " + e); });
$("stop").onclick = stop;
bind("density", "dv", "moewen", "density");
bind("gain", "gv", "brandung", "gain");
bind("room", "rv", "room", "mix");
