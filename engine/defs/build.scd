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

def.(\src_mic, { |out, ch = 0| Out.ar(out, SoundIn.ar(ch)) });
def.(\src_in, { |out, ch = 0, st = 0| Out.ar(out, [SoundIn.ar(ch), SoundIn.ar(ch + 1) * st]) });

defs.do { |d| d.writeDefFile(outDir) };
File.use(outDir +/+ "defs.json", "w", { |f|
	f.write("{\"speakers\":%,\"defs\":[%]}".format(nSpk, defs.collect { |d| d.name.asString.quote }.join(",")))
});
"% Klangdefinitionen für % Lautsprecher → %".format(defs.size, nSpk, outDir).postln;
0.exit;
)
