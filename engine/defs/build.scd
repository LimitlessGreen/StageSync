// =====================================================================
// Baut die Klangdefinitionen der Engine als .scsyndef-Dateien – für scsynth (Show) und SuperSonic (Browser).
// Ersetzt die SynthDefs aus engine.scd / samples.scd / live.scd; die Logik dazu liegt im Rust-Kern (core/src/stage.rs).
//
//   SC80_LAYOUT=config/layout.json SC80_DEFS=engine/defs/out QT_QPA_PLATFORM=offscreen sclang engine/defs/build.scd
//
// Die Definitionen hängen von der Zahl und den Rollen der Lautsprecher ab (nicht von ihren Positionen):
// andere Anzahl/Rollen → neu bauen. Alle Lautsprecher-Ausgänge liegen ab Bus `spk` (Show: 0, Browser: privater Bus),
// die Kopfhörer-Vorschau schreibt auf `out` (Show: 22, Browser: 0).
// =====================================================================
(
var here = thisProcess.nowExecutingPath.dirname;
var layoutFile = "SC80_LAYOUT".getenv ?? { here +/+ "../../config/layout.json" };
var outDir = "SC80_DEFS".getenv ?? { here +/+ "out" };
var j = File.readAllString(layoutFile).parseJSON;
var speakers = j["speakers"].collect { |d| [d["name"].asSymbol, d["x"].asFloat, d["y"].asFloat, d["role"].asSymbol] };
var nSpk = speakers.size;
var maxObjDelay = 4.0;
var atmosIdx = (0..nSpk - 1).select { |i| [\main, \delay, \surr].includes(speakers[i][3]) };
var subIdx = (0..nSpk - 1).select { |i| speakers[i][3] == \sub };
// Hall-Lautsprecher: Mains (ohne Center), Surrounds, Delay-Linie – höchstens 8, mittlere Delays fallen zuerst weg
var revSpk = {
	var idx = (0..nSpk - 1).select { |i| [\main, \surr, \delay].includes(speakers[i][3]) and: { speakers[i][0] != \C } };
	while { idx.size > 8 } {
		var del = idx.select { |i| speakers[i][3] == \delay };
		if(del.isEmpty) { idx = idx.keep(8) } { idx.remove(del.minItem { |i| speakers[i][1].abs }) };
	};
	idx
}.value;
var defs = List.new;
var def = { |name, func| defs.add(SynthDef(name, func)) };
var vdefs = List.new;   // nur nativ: brauchen die Server-Erweiterung VSTPlugin
var vdef = { |name, func| vdefs.add(SynthDef(name, func)) };
File.mkdir(outDir);

// Objekt-Spatializer in 4 Varianten: M/S = Mono-/Stereo-Eingang, P/W = Punkt / breit (4 dekorrelierte Teilquellen)
[[\spatMP, false, false], [\spatMW, false, true], [\spatSP, true, false], [\spatSW, true, true]].do { |v|
	var stereo = v[1], wide = v[2];
	def.(v[0], { |in, spk = 0, amp = 0, lpf = 20000, hpf = 20, dist = 0, dlag = 0.3, gain = 1, gfade = 0.3,
		revBus, revAmp = 0.25, subBus, lfe = 1, decor = 0, gate = 1, fade = 2|
		var env = EnvGen.kr(Env.asr(fade, 1, fade, \sin), gate, doneAction: 2);
		var g = NamedControl.kr(\gains, 0 ! (4 * nSpk), 0.2);
		var sd = NamedControl.kr(\sdel, 0 ! nSpk, 0.3);
		var dc = decor.lag(0.5) * 2 - 1, copies, mono, l, r;
		var chans = In.ar(in, if(stereo) { 2 } { 1 }).asArray.collect { |x|
			x = DelayC.ar(x, maxObjDelay, Lag.kr(dist, dlag));
			x = HPF.ar(LPF.ar(LPF.ar(x, lpf.lag(0.3)), lpf.lag(0.3)), hpf.lag(0.3));
			x * amp.lag(0.3) * Lag.kr(gain, gfade) * env
		};
		var ap = { |x, k|
			[[0.0131, 0.0057], [0.0113, 0.0071], [0.0167, 0.0049]][k].do { |t| x = AllpassN.ar(x, 0.02, t, 0.06) };
			x
		};
		l = chans[0]; r = chans.last; mono = chans.mean;
		copies = if(wide) {
			[l, XFade2.ar(r, ap.(r, 0), dc), XFade2.ar(l, ap.(l, 1), dc), XFade2.ar(r, ap.(r, 2), dc)]
		} { chans };
		Out.ar(revBus, mono * revAmp.lag(0.3));
		Out.ar(subBus, mono * lfe.lag(0.3));
		atmosIdx.do { |i|
			Out.ar(spk + i, DelayL.ar(copies.collect { |c, k| c * g[k * nSpk + i] }.sum, 0.3, sd[i]));
		};
	});
};

def.(\spatMic, { |in, spk = 0, gain = 1, gfade = 0.3, revBus, revAmp = 0.15, gate = 1, fade = 0.5|
	var sig = In.ar(in, 1);
	var env = EnvGen.kr(Env.asr(fade, 1, fade), gate, doneAction: 2);
	var g = NamedControl.kr(\gains, 0 ! nSpk, 0.05);
	var d = NamedControl.kr(\delays, 0 ! nSpk, 0.05);
	sig = sig * Lag.kr(gain, gfade) * env;
	Out.ar(revBus, sig * revAmp);
	Out.ar(spk, nSpk.collect { |i| DelayC.ar(sig, 0.3, d[i]) * g[i] });
});

// 8-kanaliges Feedback-Delay-Netzwerk (Hadamard), Ausgänge dekorreliert auf die Hall-Lautsprecher
def.(\fdn, { |in, out = 0, t60 = 1.5, size = 1, damp = 6000, pre = 0.02, amp = 0.5|
	var n = 8, x, fb, dts, gs;
	var had = { |v|
		var h = v;
		[1, 2, 4].do { |st|
			h = h.clump(st * 2).collect { |grp| (grp[0..st - 1] + grp[st..]) ++ (grp[0..st - 1] - grp[st..]) }.flatten;
		};
		h * 8.sqrt.reciprocal
	};
	var src = DelayC.ar(In.ar(in, 1), 0.25, pre.lag(1));
	dts = [0.0297, 0.0371, 0.0411, 0.0437, 0.0533, 0.0617, 0.0683, 0.0739] * size.lag(2);
	gs = (-60 * dts / t60.lag(2)).dbamp;
	fb = LocalIn.ar(n);
	x = had.(fb) + (src * [1, -1, 1, 1, -1, 1, -1, -1]);
	x = DelayC.ar(x, 0.25, (dts - ControlDur.ir).max(0));
	x = LPF.ar(x, damp.lag(2)) * gs;
	LocalOut.ar(x);
	n.do { |i| Out.ar(out + revSpk.wrapAt(i), x[i] * amp.lag(2)) };
});

// feste Zeitausrichtung (Hall), Mikroports und Objekte laufen daran vorbei
def.(\align, { |in, spk = 0|
	var sig = In.ar(in, nSpk), d = NamedControl.kr(\d, 0 ! nSpk, 0.5);
	Out.ar(spk, nSpk.collect { |i| DelayL.ar(sig[i], 0.3, d[i]) });
});

def.(\sub, { |in, spk = 0, freq = 90, amp = 1|
	var sig = LPF.ar(LPF.ar(In.ar(in, 1), freq), freq) * amp.lag(0.3);
	subIdx.do { |ch| Out.ar(spk + ch, sig) };
});

// Ausgangsstufe: Master, Trim/Stumm je Lautsprecher, Testrauschen, Begrenzer ohne Lookahead (keine Zusatzlatenz für Mikroports)
def.(\master, { |spk = 0, ceil = -1, gain = 1, testAmp = 0.1|
	var trim = NamedControl.kr(\trim, 1 ! nSpk, 0.1);
	var test = NamedControl.kr(\test, 0 ! nSpk, 0.05);
	var sig = In.ar(spk, nSpk) * gain.lag(0.5) * trim;
	sig = sig + (PinkNoise.ar(testAmp) * LFPulse.kr(1.5, 0, 0.6).lag(0.01) * test);
	sig = Compander.ar(sig, sig, (ceil - 4).dbamp, 1, 0.1, 0.0005, 0.15);
	ReplaceOut.ar(spk, sig.clip2(ceil.dbamp));
});

// Kopfhörer-Vorschau: jeder Lautsprecher von der Abhörposition aus (Laufzeit, Pegel, Ohrdifferenzen, hinten dumpfer)
def.(\monitor, { |spk = 0, out = 22, gain = 0.5, on = 1|
	var sig = In.ar(spk, nSpk);
	var d = NamedControl.kr(\d, 0 ! nSpk, 0.3), a = NamedControl.kr(\a, 0 ! nSpk, 0.3);
	var gl = NamedControl.kr(\gl, 0 ! nSpk, 0.3), gr = NamedControl.kr(\gr, 0 ! nSpk, 0.3);
	var dl = NamedControl.kr(\dl, 0 ! nSpk, 0.3), dr = NamedControl.kr(\dr, 0 ! nSpk, 0.3);
	var lp = NamedControl.kr(\lp, 20000 ! nSpk, 0.3);
	var l = 0, r = 0;
	SendPeakRMS.kr(sig, 10, 3, '/meters');
	nSpk.do { |i|
		var x = LPF.ar(DelayC.ar(sig[i], 0.25, d[i]) * a[i], lp[i]);
		l = l + (DelayC.ar(x, 0.002, dl[i]) * gl[i]);
		r = r + (DelayC.ar(x, 0.002, dr[i]) * gr[i]);
	};
	Out.ar(out, [l, r] * gain.lag(0.2) * on.lag(0.1));
});

// ---------------------------------------------------------------- Aufnahmen aus der Klangbibliothek
def.(\smp_loop, { |out, bufL, bufR, rate = 1, amp = 1|
	var r = rate.lag(0.5);
	var start = Rand(0, 1) * BufFrames.ir(bufL);
	var drift = LFNoise2.kr(0.07).range(-1.5, 1.5).dbamp;
	Out.ar(out, [PlayBuf.ar(1, bufL, BufRateScale.kr(bufL) * r, 1, start, 1),
		PlayBuf.ar(1, bufR, BufRateScale.kr(bufR) * r, 1, start, 1)] * amp * drift);
});

def.(\smp_grain, { |out, bufL, bufR, rate = 1, amp = 1, density = 0.5|
	var n = density.lag(1).linlin(0, 1, 3, 14), gdur = 1.6;
	var sig = [bufL, bufR].collect { |b|
		var t = Dust.kr(n);
		GrainBuf.ar(1, t, gdur * TRand.kr(0.7, 1.3, t), b, BufRateScale.kr(b) * rate.lag(0.5) * TRand.kr(0.97, 1.03, t),
			TRand.kr(0.03, 0.85, t), 4)
	};
	Out.ar(out, sig * amp * (2 / (n * gdur)).sqrt);
});

def.(\smp_shot, { |out, bufL, bufR, rate = 1, amp = 1, pan = 0|
	var dur = BufDur.kr(bufL) / rate;
	var env = EnvGen.kr(Env.linen(0.004, (dur - 0.05).max(0.01), 0.04), doneAction: 2);
	var sig = Balance2.ar(PlayBuf.ar(1, bufL, BufRateScale.kr(bufL) * rate), PlayBuf.ar(1, bufR, BufRateScale.kr(bufR) * rate), pan);
	Out.ar(out, sig * env * amp);
});

// ---------------------------------------------------------------- Audio-Dateien der Cue-Liste (Ablauf im Kern: player.rs)
// Zählt die Samples des laufenden Abschnitts; am Ende springt der Leser samplegenau zu `nstart` und spielt dort `nlen`
// Samples weiter. nlen < 0 = Schluss. Der Kern merkt nach jedem Sprung den nächsten Abschnitt vor.
def.(\cue_file, { |out, bufL, bufR, len0 = 48000, nstart = 0, nlen = -1, rate = 1, env = 0, env0 = 0, eTime = 0|
	var r = BufRateScale.ir(bufL) * Ramp.kr(rate, 0.05);
	var fb = LocalIn.ar(1);
	var pos = Phasor.ar(0, r, 0, fb + (len0 * (fb <= 0)));
	var jump = HPZ1.ar(pos) < 0;
	var len = Latch.ar(K2A.ar(nlen), jump);
	var over = SetResetFF.ar(jump * (K2A.ar(nlen) < 0));
	var go = jump * (K2A.ar(nlen) > 0) * (1 - over);
	var db = VarLag.kr(env, eTime, warp: \lin, start: env0);
	var amp = db.dbamp * (db > -59.9) * Slew.ar(1 - over, 1e6, 250);
	LocalOut.ar(len);
	SendReply.ar(go, '/cueseg', PulseCount.ar(go));
	// jede Sekunde die Stelle (s im Abschnitt): die Uhr der Tonkarte läuft anders als die des Rechners, das Bild folgt dem Ton
	SendReply.ar(Impulse.ar(1), '/cuepos', [PulseCount.ar(go), pos / BufSampleRate.ir(bufL)]);
	FreeSelf.kr(TDelay.kr(A2K.kr(over), 0.05));
	Out.ar(out, [PlayBuf.ar(1, bufL, r, go, nstart), PlayBuf.ar(1, bufR, r, go, nstart)] * amp);
});
// fest auf Lautsprecher: Kanal 1 und 2 mit eigenem Pegel je Lautsprecher, ohne Laufzeiten, Hall und Sub-Weiche
def.(\spatDir, { |in, spk = 0, gain = 1, gfade = 0.3, gate = 1, fade = 2|
	var env = EnvGen.kr(Env.asr(fade, 1, fade, \sin), gate, doneAction: 2);
	var g = NamedControl.kr(\gains, 0 ! (2 * nSpk), 0.02);
	var sig = In.ar(in, 2) * Lag.kr(gain, gfade) * env;
	Out.ar(spk, nSpk.collect { |i| (sig[0] * g[i]) + (sig[1] * g[nSpk + i]) });
});

// ---------------------------------------------------------------- Klangquellen (prozedural, epochentreu)
def.(\src_waves, { |out, density = 0.5|
	var swell = LFNoise2.kr(0.12).range(0.2, 1) * SinOsc.kr(0.09 + LFNoise1.kr(0.05).range(0, 0.04)).range(0.35, 1);
	var sig = LPF.ar(BrownNoise.ar, swell.linexp(0.07, 1, 250, 2000 + (density * 2000))) * swell;
	sig = sig + (HPF.ar(PinkNoise.ar, 3500) * swell.cubed * 0.15);
	Out.ar(out, sig * 0.5);
});

def.(\src_gulls, { |out, density = 0.3|
	var trig = Dust.kr(density * 1.2);
	var calls = Trig1.kr(trig, TRand.kr(0.3, 1.2, trig)) * Impulse.kr(TRand.kr(3, 5, trig));
	var f = Latch.kr(TRand.kr(1700, 2500, calls), calls);
	var penv = EnvGen.kr(Env([1.0, 1.3, 0.75], [0.06, 0.2], [\sin, \lin]), calls);
	var aenv = EnvGen.kr(Env.perc(0.015, 0.22, 1, -3), calls);
	var fr = f * penv * SinOsc.kr(17, 0, 0.02, 1);
	var src = Pulse.ar(fr * 0.5, 0.25);
	var sig = BPF.ar(src, fr, 0.25) + BPF.ar(src, fr * 1.7, 0.3, 0.4);
	Out.ar(out, sig * aenv * 0.8);
});

def.(\src_engine, { |out, density = 0.5|
	var rate = density.lag(3).linlin(0, 1, 0.7, 2.5);
	var chuff = Decay2.ar(Impulse.ar(rate * 2), 0.01, 0.3 / rate) * LPF.ar(PinkNoise.ar, 1100);
	var thump = Ringz.ar(Decay2.ar(Impulse.ar(rate), 0.005, 0.05), 52, 0.35, 0.25);
	var paddle = BPF.ar(BrownNoise.ar, 380, 1) * LFPulse.kr(rate * 4, 0, 0.35).lag(0.06) * 0.6;
	Out.ar(out, (chuff * 0.7 + thump + paddle).tanh * 0.6);
});

def.(\src_whistle, { |out, t_trig = 0, base = 196, dur = 2.5|
	var env = EnvGen.kr(Env([0, 1, 1, 0], [0.3, dur, 0.7], [2, 0, -3]), t_trig);
	var bend = EnvGen.kr(Env([0.9, 1], [0.5], \sin), t_trig);
	var f = base * bend * [1, 1.26, 1.5] * (1 + LFNoise2.kr(5, 0.004));
	var exc = PinkNoise.ar(2) + Saw.ar(f, 0.15).sum;
	var tone = Mix(BPF.ar(exc, (f *.x [1, 2, 3]).flat, 0.006, 8));
	var air = BPF.ar(WhiteNoise.ar, 2800, 1.5) * 0.1;
	Out.ar(out, (tone + air) * env * 0.35);
});

def.(\src_bell, { |out, t_trig = 0, freq = 620|
	var strikes = t_trig + TDelay.kr(t_trig, 0.55);
	var exc = Decay.ar(K2A.ar(strikes), 0.003, WhiteNoise.ar(0.3));
	var sig = Klank.ar(`[[1, 2.0, 2.76, 4.07, 5.43], [1, 0.6, 0.45, 0.25, 0.15], [4, 3, 2.2, 1.5, 1]], exc, freq);
	Out.ar(out, sig * 0.15);
});

// Mikroport mit Kanalzug: Werte und Vorbild in core/src/voice.rs (Strip::run rechnet dasselbe). on = 0 → unverändert.
def.(\src_mic, { |out, ch = 0, on = 0, trim = 0, lc = 20, lsF = 200, lsG = 0, hsF = 8000, hsG = 0,
	dsF = 6500, dsT = 0, dsR = 0, gT = -90, gR = 0, cT = 0, cR = 1, mk = 0|
	var pk = NamedControl.kr(\pk, [300, 0, 1, 1000, 0, 1, 3000, 0, 1, 5000, 0, 1], 0.05);
	var dry = SoundIn.ar(ch), sig, over;
	var level = { |x, up, dn| A2K.kr(LagUD.ar(x.squared, up, dn)).max(1e-12).log10 * 10 };
	sig = dry * trim.lag(0.05).dbamp;
	sig = BHiPass.ar(BHiPass.ar(sig, lc.lag(0.05), 1.848), lc.lag(0.05), 0.765);
	sig = sig * (level.(sig, 0.01, 0.4) - gT).clip(gR.neg, 0).dbamp;
	sig = BLowShelf.ar(sig, lsF.lag(0.05), 1, lsG.lag(0.05));
	pk.clump(3).do { |p| sig = BPeakEQ.ar(sig, p[0], p[2].reciprocal, p[1]) };
	sig = BHiShelf.ar(sig, hsF.lag(0.05), 1, hsG.lag(0.05));
	over = (level.(BHiPass.ar(sig, dsF * 0.8, 1.41421356), 0.003, 0.05) - dsT).clip(0, dsR);
	sig = BHiShelf.ar(sig, dsF, 1, over.neg);
	sig = sig * ((level.(sig, 0.02, 0.25) - cT).max(0) * (cR.max(1).reciprocal - 1)).dbamp * mk.lag(0.05).dbamp;
	Out.ar(out, LinXFade2.ar(dry, sig, (on.lag(0.05) * 2) - 1));
});
def.(\src_in, { |out, ch = 0, st = 0| Out.ar(out, [SoundIn.ar(ch), SoundIn.ar(ch + 1) * st]) });


// ---------------------------------------------------------------- Ton-Graph (aus audiograph.scd; Aufbau im Kern: stage.rs)
def.(\agPatch, { |in, out, mono = 0, gate = 1|
	var env = EnvGen.kr(Env.asr(0.03, 1, 0.03), gate, doneAction: 2), sig = In.ar(in, 2);
	Out.ar(out, [sig[0], Select.ar(mono, [sig[1], sig[0]])] * env);
});
def.(\agPatchMono, { |in, out, mono = 0, gate = 1|   // in den (einkanaligen) Raumhall
	var env = EnvGen.kr(Env.asr(0.03, 1, 0.03), gate, doneAction: 2), sig = In.ar(in, 2);
	Out.ar(out, Select.ar(mono, [sig.sum * 0.5, sig[0]]) * env);
});

// Hall als Knoten: 8-Kanal-FDN wie der Raumhall, aber Stereo-Ausgang, an Ort und Stelle auf dem Knoten-Bus
def.(\agVerb, { |bus, t60 = 2, size = 1, damp = 6000, pre = 0.02, mix = 1|
	var n = 8, dry = In.ar(bus, 2), x, fb, dts, gs, src, wet, m = mix.clip(0, 1).lag(0.2);
	var had = { |v|
		var h = v;
		[1, 2, 4].do { |st| h = h.clump(st * 2).collect { |g| (g[0..st - 1] + g[st..]) ++ (g[0..st - 1] - g[st..]) }.flatten };
		h * 8.sqrt.reciprocal
	};
	src = DelayC.ar(dry.sum * 0.5, 0.25, pre.clip(0, 0.25).lag(1));
	dts = [0.0297, 0.0371, 0.0411, 0.0437, 0.0533, 0.0617, 0.0683, 0.0739] * size.clip(0.2, 3).lag(2);
	gs = (-60 * dts / t60.clip(0.1, 20).lag(2)).dbamp;
	fb = LocalIn.ar(n);
	x = had.(fb) + (src * [1, -1, 1, 1, -1, 1, -1, -1]);
	x = DelayC.ar(x, 0.25, (dts - ControlDur.ir).max(0));
	x = LPF.ar(x, damp.clip(200, 20000).lag(2)) * gs;
	LocalOut.ar(x);
	wet = [x[0] + x[2] + x[4] + x[6], x[1] + x[3] + x[5] + x[7]] * 0.2;
	ReplaceOut.ar(bus, (dry * (1 - m)) + (wet * m));
});
def.(\agEcho, { |bus, time = 0.35, fb = 0.4, damp = 5000, mix = 0.5, spread = 0.5|
	var dry = In.ar(bus, 2), loc = LocalIn.ar(2), d, m = mix.clip(0, 1).lag(0.2);
	var dt = (time.clip(0.02, 2).lag(0.3) * [1, 1 + (spread.clip(0, 1) * 0.15)] - ControlDur.ir).max(0.001);
	d = DelayC.ar(dry + (loc.reverse * fb.clip(0, 0.95)), 2.5, dt);   // über Kreuz zurück → Ping-Pong
	d = LPF.ar(d, damp.clip(200, 20000).lag(0.3));
	LocalOut.ar(d);
	ReplaceOut.ar(bus, (dry * (1 - m)) + (d * m));
});
def.(\agFilter, { |bus, gain = 0, lpf = 20000, hpf = 20|
	var sig = In.ar(bus, 2);
	sig = HPF.ar(LPF.ar(sig, lpf.clip(100, 20000).lag(0.2)), hpf.clip(20, 8000).lag(0.2));
	ReplaceOut.ar(bus, sig * gain.clip(-90, 24).lag(0.2).dbamp);
});
// diffus auf die Hall-Lautsprecher: links → linke Seite, rechts → rechte Seite
def.(\agDiffuse, { |in, out|
	var sig = In.ar(in, 2);
	var nl = revSpk.count { |i| speakers[i][1] <= 0 }.max(1), nr = revSpk.count { |i| speakers[i][1] >= 0 }.max(1);
	revSpk.do { |i|
		var x = speakers[i][1];
		Out.ar(out + i, (if(x <= 0) { sig[0] / nl.sqrt } { 0 }) + (if(x >= 0) { sig[1] / nr.sqrt } { 0 }));
	};
});

// ---------------------------------------------------------------- Dampflok (aus loco.scd; Physik im Kern: core/src/props.rs)
~loco = (wheelD: 1.75, railLen: 9.0, vmax: 25);
~locoAxles = [0, 2.3, 4.6, 7.8, 10.0, 14, 19.5, 25.5, 31, 37, 42.5];   // Lok, Tender, 3 Wagen
~locoAxleAmp = [1, 1, 0.9, 0.7, 0.7, 0.5, 0.5, 0.45, 0.45, 0.4, 0.4];
def.(\src_loco, { |out, speed = 0, reg = 0, cutoff = 0.6, brake = 0, cocks = 0, safety = 0,
	injector = 0, whistle = 0, wpitch = 1, sampleMix = 0, nbufs = 0, density = 0.5|
	var bufs = NamedControl.kr(\bufs, 0 ! 8);
	var v = speed.lag(0.2), rg = reg.lag(0.4), co = cutoff.lag(0.4);
	var revRate = v / (pi * ~loco.wheelD);
	var chuffRate = revRate * 4;
	var interval = chuffRate.max(0.3).reciprocal;
	var trig = Impulse.ar(chuffRate, 0.92);   // erster Schlag kurz nach dem Anfahren
	var beatAmp = Demand.ar(trig, 0, Dseq([1, 0.74, 0.92, 0.68], inf)) * Demand.ar(trig, 0, Dwhite(0.85, 1.1));
	var beatTone = Demand.ar(trig, 0, Dwhite(0.88, 1.12));
	var strength = (rg * (0.3 + (co * 0.9))).clip(0, 1.2);
	var decay = (0.12 + (co * 0.45)).min(interval * 0.95);
	var env = EnvGen.ar(Env.perc(0.006, 1, 1, -5), trig, timeScale: decay);
	var noise = WhiteNoise.ar;
	var chuff, roar, smp, cock, rods, joints, roll, saf, inj, squeal, simmer, whis, sig;

	// --- Auspuffschlag (synthetisch): Druckstoß durch Blasrohr/Schornstein
	chuff = Resonz.ar(noise, 95 * beatTone, 0.6) * 5
		+ BPF.ar(noise, 230 * beatTone, 0.9) * 1.4
		+ BPF.ar(noise, 700 * beatTone, 1.2) * 0.6
		+ (HPF.ar(noise, 2600) * 0.25 * co);
	chuff = (chuff * env * beatAmp * 2.2).tanh * strength;
	// bei hohem Tempo verschmelzen die Schläge zu einem Rauschen
	roar = LPF.ar(BrownNoise.ar, 300 + (v * 25)) * rg * (chuffRate / 14).clip(0, 1) * 0.5;

	// --- echte Schläge aus Samples (zwei Stimmen im Wechsel)
	smp = 2.collect { |k|
		var t = PulseDivider.ar(trig, 2, k);
		var b = Select.kr(TIRand.kr(0, (nbufs - 1).max(0), A2K.kr(t)), bufs);
		PlayBuf.ar(1, b, BufRateScale.kr(b) * Latch.ar(beatTone.sqrt, t), t)
			* EnvGen.ar(Env([0, 1, 1, 0], [0.002, 1, 0.08]), t, timeScale: decay * 1.4)
	}.sum * beatAmp * strength * (nbufs > 0);
	chuff = (chuff * (1 - sampleMix)) + (smp * sampleMix * 1.5);

	// --- Zylinderhähne: Dampfstrahl bei jedem Schlag + Grundzischen
	cock = (HPF.ar(noise, 1500) + BPF.ar(noise, 4200, 0.6)) *
		(EnvGen.ar(Env.perc(0.01, 1, 1, -2), trig, timeScale: interval * 0.9) * (0.4 + rg) + 0.12) * cocks.lag(0.3) * 0.5;

	// --- Treib- und Kuppelstangen: metallisches Klappern pro Umdrehung
	rods = Ringz.ar(Impulse.ar(revRate * 2) * Demand.ar(Impulse.ar(revRate * 2), 0, Dwhite(0.3, 1)),
		[1350, 2240, 3120, 870], [0.05, 0.04, 0.03, 0.08]).sum * 0.025 * (v / 10).clip(0, 1);

	// --- Schienenstöße: jede Achse überfährt den Stoß nacheinander
	joints = ~locoAxles.collect { |pos, i|
		var t = TDelay.ar(Impulse.ar(v / ~loco.railLen), (pos / v.max(0.5)).min(60));
		var e = Decay2.ar(t, 0.001, 0.06);
		(Ringz.ar(t, [180, 540, 1250], [0.12, 0.06, 0.03]).sum * 0.08 + (BPF.ar(noise, 2000, 1) * e * 0.6))
			* ~locoAxleAmp[i]
	}.sum * (v / 6).clip(0, 1);

	// --- Rollgeräusch
	roll = LPF.ar(BrownNoise.ar, 150 + (v * 35)) * (v / ~loco.vmax).clip(0, 1) * 0.5;

	// --- Sicherheitsventil, Injektor, Bremse, Kessel
	saf = (HPF.ar(noise, 1200) + BPF.ar(noise, 3300, 0.25, 2) + BPF.ar(noise, 6100, 0.3)) * safety.lag(0.6) * 0.45;
	inj = (BPF.ar(noise, 5200, 0.4) + (SinOsc.ar(2900 + LFNoise2.kr(4, 60)) * 0.08) + LPF.ar(BrownNoise.ar, 400) * 0.3)
		* injector.lag(0.5) * 0.35;
	squeal = (BPF.ar(noise, 2700 + LFNoise1.kr(1.3, 400), 0.015) * 9 + BPF.ar(noise, 800, 1) * 0.4)
		* brake.lag(0.3) * (v / 3).clip(0, 1) * (v > 0.2) * 0.5;
	simmer = HPF.ar(PinkNoise.ar, 3500) * 0.02 + (Dust.ar(3) * 0.15).lag(0.0005);

	// --- Pfeife (1870er Glockenpfeife, ein Ton, schrill), Taste halten
	whis = {
		var g = EnvGen.kr(Env.asr(0.08, 1, 0.25), whistle);
		var f = 820 * wpitch * EnvGen.kr(Env([0.92, 1], [0.15]), whistle) * (1 + LFNoise2.kr(6, 0.003));
		var exc = PinkNoise.ar + (Saw.ar(f) * 0.1);
		(Mix(BPF.ar(exc, f * [1, 2, 3.02], [0.004, 0.006, 0.01], [10, 4, 1.5])) + (BPF.ar(noise, 5000, 1) * 0.08)) * g * 0.35
	}.value;

	sig = chuff + roar + cock + rods + joints + roll + saf + inj + squeal + simmer + whis;
	Out.ar(out, LeakDC.ar(sig) * 0.5);
});

// ---------------------------------------------------------------- Big Ben (aus bigben.scd; Läutwerk im Kern)
~bb = (gain: [1, 1, 1, 1, 1], level: 1.0, resRms: 0.02 ! 5);
~bbModel = { |f, ring = 1|
	var r = [0.5, 1, 1.2, 1.5, 2, 2.5, 2.67, 3.0, 3.35, 4.0, 4.55, 5.15, 5.85, 6.6, 7.35, 8.2, 9.1, 10.05, 11.1, 12.3];
	var a = [0.55, 0.42, 0.75, 0.22, 1, 0.5, 0.35, 0.55, 0.25, 0.4, 0.22, 0.2, 0.15, 0.13, 0.1, 0.08, 0.07, 0.05, 0.04, 0.03];
	r.collect { |x, k| [x * f, a[k] * 0.06, (if(k == 0) { 16 } { 13 / x }) * ring] }
};
~bb.modes = [[415.30, 0.9], [369.99, 0.95], [329.63, 1.0], [246.94, 1.15], [164.81, 1.9]].collect { |x| ~bbModel.(*x) };
if(File.exists(here +/+ "../bigben_model.scd")) { (here +/+ "../bigben_model.scd").load } { "Big Ben: bigben_model.scd fehlt → Ersatzmodell".postln };
def.(\src_bigben, { |out, muffle = 0, t_trig = 0, clang = 1, damp = 1|
	// o0..o4: Ausgang je Glocke (Standard = out; bei getrennten Glocken der Bus des jeweiligen Glocken-Objekts)
	var outs = 5.collect { |i| NamedControl.kr(("o" ++ i).asSymbol, 0) };
	var mf = muffle.lag(0.3), ofs = [0, 0.0004, 0.0011, 0.0017, 0.0026, 0.0031, 0.0039, 0.0046];
	var sig = 5.collect { |i|
		var tr = NamedControl.tr(("b" ++ i).asSymbol, 0) + (t_trig * (i == 4).binaryValue);   // Wert = Anschlagstärke
		var vel = Latch.kr(tr, tr);
		var imp = DelayN.ar(T2A.ar(tr), 0.01, ControlDur.ir);   // einen Block später: Filter kennt dann schon die Stärke
		var m = ~bb.modes[i].flop, n = m[0].size;
		var cut = (vel.linexp(0.4, 1, 3500, 16000) * mf.linexp(0, 1, 1, 0.06)).clip(300, 16000);
		var exc = LPF.ar(imp, cut), dsc = (1 - (mf * 0.35)) * damp.lag(0.05);
		var body = ofs.size.collect { |j|
			var idx = (j, j + ofs.size .. n - 1);
			DynKlank.ar(`[m[0][idx], m[1][idx], m[2][idx]], DelayN.ar(exc, 0.006, ofs[j]), decayscale: dsc)
		}.sum;
		// Anschlaggeräusch (nur reine Synthese; im Hybrid kommt es aus der Aufnahme)
		var nz = HPF.ar(LPF.ar(WhiteNoise.ar, (cut * 0.3).clip(300, 4500)), 600)
			* Decay2.ar(imp, 0.004, if(i == 4) { 0.45 } { 0.25 }) * (~bb.resRms[i] / 0.22) * clang;
		(body + nz) * ~bb.gain[i]
	};
	5.do { |i| Out.ar(Select.kr(outs[i] > 0, [out, outs[i]]), LeakDC.ar(sig[i]) * ~bb.level) };
});

// stumme Quelle der Glocken-Objekte (der Klang kommt über deren Bus von der Big-Ben-Quelle bzw. den Einzelschlägen)
def.(\src_bbpart, { |out| Out.ar(out, Silent.ar(2)) });

// Einzelschlag aus der Aufnahme (ganzer Ausklang) bzw. nur der Anschlag (Hybrid); endet von selbst.
// dbus: Steuerbus des Objekts, > 0 = abdämpfen
def.(\bb_smp, { |out, buf, amp = 1, muffle = 0, dbus|
	var env = EnvGen.kr(Env.cutoff(1.0, 1, -3), 1 - (In.kr(dbus) > 0), doneAction: 2);
	var sig = PlayBuf.ar(1, buf, BufRateScale.ir(buf), doneAction: 2);
	sig = LPF.ar(sig, muffle.linexp(0, 1, 18000, 900));
	Out.ar(out, sig * env * amp * ~bb.level);
});

// ---------------------------------------------------------------- VST3 (aus fx_vst.scd; nur nativ, Steuerung im Kern: fx.rs)
if(\VSTPlugin.asClass.notNil) {
vdef.(\fxVst, { |bus, bypass = 0, mix = 1, mono = 0, gate = 1|
	var dry = In.ar(bus, 2), env = EnvGen.kr(Env.asr(0.08, 1, 0.08), gate, doneAction: 2), wet;
	// bypass * 2 = weicher Bypass (Plugin läuft weiter, VSTPlugin blendet über): der harte Bypass (1) bringt
	// Dragonfly Hall im Audio-Thread zum Absturz (live gemessen 2026-11-14)
	dry = [dry[0], Select.ar(mono, [dry[1], dry[0]])];
	wet = VSTPlugin.ar(dry, 2, bypass * 2, id: \vst);
	ReplaceOut.ar(bus, XFade2.ar(dry, wet, (mix.lag(0.1) * env * 2) - 1));
});
// Plugin-Knoten mit Sidechain: zweiter Eingangsbus des Plugins liest `sc` (Stereo). Unverbunden ist der Bus in
// diesem Block nicht beschrieben, In.ar liefert dann Stille.
vdef.(\fxVstSc, { |bus, sc, bypass = 0, mix = 1, mono = 0, gate = 1|
	var dry = In.ar(bus, 2), env = EnvGen.kr(Env.asr(0.08, 1, 0.08), gate, doneAction: 2), wet;
	dry = [dry[0], Select.ar(mono, [dry[1], dry[0]])];
	wet = VSTPlugin.ar(`[dry, In.ar(sc, 2)], 2, bypass * 2, id: \vst);
	ReplaceOut.ar(bus, XFade2.ar(dry, wet, (mix.lag(0.1) * env * 2) - 1));
});
// Hall-Plugin: bekommt die Hall-Summe, Ausgang links/rechts auf die Hall-Lautsprecher der jeweiligen Seite
vdef.(\fxRoomVst, { |in, out, bypass = 0, mix = 1, gate = 1|
	var src = In.ar(in, 1), env = EnvGen.kr(Env.asr(0.3, 1, 0.3), gate, doneAction: 2);
	var wet = VSTPlugin.ar(src ! 2, 2, bypass * 2, id: \vst) * mix.lag(0.1) * env * (1 - bypass);
	var nl = revSpk.count { |i| speakers[i][1] <= 0 }.max(1), nr = revSpk.count { |i| speakers[i][1] >= 0 }.max(1);
	revSpk.do { |i|
		var x = speakers[i][1];
		Out.ar(out + i, (if(x <= 0) { wet[0] / nl.sqrt } { 0 }) + (if(x >= 0) { wet[1] / nr.sqrt } { 0 }));
	};
});
} { "VSTPlugin fehlt – fxVst/fxRoomVst werden nicht gebaut (tools/install_vstplugin.sh)".postln };

// ---------------------------------------------------------------- Mitschnitt (aus show.scd; nur nativ, schreibt auf die Platte)
vdef.(\recSpk, { |in, buf| DiskOut.ar(buf, In.ar(in, nSpk)) });
vdef.(\recBin, { |in, buf| DiskOut.ar(buf, In.ar(in, 2)) });

// ---------------------------------------------------------------- Soundcheck (server/src/soundcheck.rs): Pegel aller Eingänge, Aufnahme eines Mikroports
vdef.(\micMeter, { SendPeakRMS.kr(SoundIn.ar((0..11)), 20, 3, '/inmeters') });
vdef.(\recMic, { |ch, buf| DiskOut.ar(buf, SoundIn.ar(ch)) });

(defs ++ vdefs).do { |d| d.writeDefFile(outDir) };
// vstIndex: Stelle der VSTPlugin-UGen in der Definition (für /u_cmd)
File.use(outDir +/+ "defs.json", "w", { |f|
	f.write("{\"speakers\":%,\"defs\":[%],\"native\":[%],\"vstIndex\":{%}}".format(nSpk,
		defs.collect { |d| d.name.asString.quote }.join(","), vdefs.collect { |d| d.name.asString.quote }.join(","),
		vdefs.select { |d| d.children.any { |u| u.class.name == \VSTPlugin } }
			.collect { |d| "%:%".format(d.name.asString.quote, d.children.detectIndex { |u| u.class.name == \VSTPlugin }) }.join(",")))
});
"% Klangdefinitionen (+ % nur nativ) für % Lautsprecher → %".format(defs.size, vdefs.size, nSpk, outDir).postln;
0.exit;
)
