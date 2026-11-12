// Browser-Wirt: das Pult aus dem Rust-Kern (WebAssembly) steuert SuperSonic statt scsynth.
// Lautsprecher liegen auf privaten Bussen, die Kopfhörer-Vorschau auf den beiden Ausgängen.
import { SuperSonic } from "./node_modules/supersonic-scsynth/dist/supersonic.js";
import initCore, { WDesk, bundle, fingerprint } from "./pkg/stagecore.js";

const $ = (id) => document.getElementById(id);
const log = (s) => ($("log").textContent = s);
const probe = (window.probe = { events: 0, loads: 0, rms: 0, peak: 0, state: "idle", logs: [] });
const LEAD = 0.15;          // fester Vorlauf: Ereignisse kommen so früh an, dass die Engine sie taktgenau ausführt
const HW = 4;               // 2 Ausgänge + 2 Eingänge

let sonic, desk, t0, analyser;
const now = () => sonic.clock.now() - t0;

function send(packed) {
  const dv = new DataView(packed.buffer, packed.byteOffset, packed.byteLength);
  let p = 0;
  while (p < packed.length) {
    const t = dv.getFloat64(p, true), n = dv.getUint32(p + 8, true);
    sonic.sendOSC(bundle(t0 + t + LEAD, packed.subarray(p + 12, p + 12 + n)));
    probe.events++;
    p += 12 + n;
  }
}

// Ein Kanal als Mono-WAV (24 Bit), weil PlayBuf.ar(1) einkanalige Puffer braucht
function monoWav(data, rate) {
  const buf = new ArrayBuffer(44 + data.length * 3), v = new DataView(buf);
  const str = (o, s) => [...s].forEach((c, i) => v.setUint8(o + i, c.charCodeAt(0)));
  str(0, "RIFF"); v.setUint32(4, 36 + data.length * 3, true); str(8, "WAVEfmt ");
  v.setUint32(16, 16, true); v.setUint16(20, 1, true); v.setUint16(22, 1, true); v.setUint32(24, rate, true);
  v.setUint32(28, rate * 3, true); v.setUint16(32, 3, true); v.setUint16(34, 24, true); str(36, "data");
  v.setUint32(40, data.length * 3, true);
  for (let i = 0, o = 44; i < data.length; i++, o += 3) {
    const s = Math.max(-8388608, Math.min(8388607, Math.round(data[i] * 8388607)));
    v.setUint8(o, s & 255); v.setUint8(o + 1, (s >> 8) & 255); v.setUint8(o + 2, (s >> 16) & 255);
  }
  return buf;
}

const decoded = new Map();
async function doLoads() {
  for (const l of JSON.parse(desk.take_loads())) {
    if (!decoded.has(l.file))
      decoded.set(l.file, fetch(`./samples/${l.file}`).then((r) => r.arrayBuffer()).then((b) => sonic.audioContext.decodeAudioData(b)));
    const audio = await decoded.get(l.file);
    await sonic.loadSample(l.buf, monoWav(audio.getChannelData(Math.min(l.channel, audio.numberOfChannels - 1)), audio.sampleRate));
    probe.loads++;
  }
}

function pump() {
  send(desk.advance(now()));
  for (const o of JSON.parse(desk.take_ext())) if (o.kind === "log") probe.logs.push(`${o.level}: ${o.text}`);
}

async function cmd(addr, ...args) {
  desk.command(addr, JSON.stringify(args), now());
  await doLoads();
  pump();
}
window.cmd = cmd;

async function start() {
  $("start").disabled = true;
  probe.state = "booting";
  await initCore();
  const text = (u) => fetch(u).then((r) => r.text());
  const [layout, library, scene] = await Promise.all([text("./layout.json"), text("./samples/index.json"), text(`./scenes/${$("scene").value}.json`)]);
  probe.fingerprint = fingerprint(layout, library, await text("./scenes/kern/hafen.json"), 20);
  const nSpk = JSON.parse(layout).speakers.length;
  sonic = new SuperSonic({
    baseURL: "./node_modules/supersonic-scsynth/dist/", coreBaseURL: "./node_modules/supersonic-scsynth-core/",
    autoConnect: false,
    scsynthOptions: { numOutputBusChannels: 2, numInputBusChannels: 2, maxNodes: 4096, maxWireBufs: 256, realTimeMemorySize: 262144 },
  });
  await sonic.init();
  probe.mode = sonic.mode;
  // Browser halten den Ton an, bis die Seite ihn ausdrücklich freigibt – beim Start und bei jedem weiteren Klick nachholen
  const wake = () => { if (sonic.audioContext.state !== "running") sonic.audioContext.resume(); };
  wake();
  document.addEventListener("pointerdown", wake);
  analyser = sonic.audioContext.createAnalyser();
  analyser.fftSize = 2048;
  sonic.node.connect(analyser);
  sonic.node.connect(sonic.audioContext.destination);
  const defs = JSON.parse(await text("./defs/defs.json")).defs;
  for (const d of defs) await sonic.loadSynthDef(`./defs/${d}.scsyndef`);

  desk = new WDesk(layout, HW, 0, HW + nSpk, 1872);
  desk.set_library(library);
  desk.set_extra_samples(await text("./extra.json"));
  const d = new Date();
  desk.set_wall_clock(d.getHours() * 3600 + d.getMinutes() * 60 + d.getSeconds(), 0);
  desk.set_scene("szene", scene);
  t0 = sonic.clock.now();
  desk.start(0);
  await cmd("/monitor/gain", 0);
  await cmd("/scene/load", "szene", 1.5);
  setInterval(() => {
    pump();
    const buf = new Float32Array(analyser.fftSize);
    analyser.getFloatTimeDomainData(buf);
    let sum = 0, peak = 0;
    for (const v of buf) { sum += v * v; peak = Math.max(peak, Math.abs(v)); }
    probe.rms = Math.sqrt(sum / buf.length);
    probe.peak = Math.max(probe.peak, peak);
    probe.t = now();
    const st = JSON.parse(desk.stage_state());
    probe.objects = st.objects.length;
    log(`läuft ${probe.t.toFixed(1)} s · Befehle ${probe.events} · Puffer ${probe.loads} · Objekte ${st.objects.length} · Raum ${st.room} · Pegel ${probe.rms.toFixed(4)}\nTonausgabe: ${sonic.audioContext.state === "running" ? "läuft" : "ANGEHALTEN (" + sonic.audioContext.state + ") – einmal auf die Seite klicken"} · ${sonic.audioContext.sampleRate} Hz\n` + probe.logs.slice(-4).join("\n"));
    if ($("objs").childElementCount !== st.objects.length) {
      $("objs").replaceChildren(...st.objects.map((o) => {
        const b = document.createElement("button");
        b.textContent = o.trigger ? `▶ ${o.id}` : `${o.id}`;
        b.title = "Auslösen bzw. stumm/laut";
        b.onclick = () => (o.trigger ? cmd(`/obj/${o.id}/trigger`) : cmd(`/obj/${o.id}/mute`, (b.dataset.m = b.dataset.m === "1" ? "0" : "1") === "1" ? 1 : 0));
        return b;
      }));
    }
  }, 40);
  probe.state = "running";
  $("panic").disabled = false;
}

$("start").onclick = () => start().catch((e) => { probe.state = "error"; probe.error = String(e); log("Fehler: " + e); });
$("panic").onclick = () => cmd("/panic", 2, 1);
$("master").oninput = (e) => { $("mv").textContent = e.target.value; if (desk) cmd("/master/gain", Number(e.target.value)); };
$("room").onchange = (e) => desk && cmd("/room/preset", e.target.value);
