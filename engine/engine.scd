// =====================================================================
// Soundscape-Engine Prototyp v0.1 – „In 80 Tagen um die Welt“
// Setzt einen gebooteten Server voraus (s). Laden mit: "engine.scd".loadRelative
//
// Koordinaten (m): x quer (0 = Mitte, + = rechts vom Publikum aus),
//                  y Tiefe (0 = Bühnenkante, Bühne y<0, Publikum 2..47)
// =====================================================================
(
~engineDir = thisProcess.nowExecutingPath.dirname;
~cfg = (
	c: 343.0,              // Schallgeschwindigkeit (später temperaturabhängig)
	listener: 0 @ 24,      // Referenz-Hörposition (Publikumsmitte) für das Distanzmodell
	far: 30,               // ab diesem Radius wird Atmos-Panning auf Richtung projiziert
	refDist: 10,           // Objektpegel gilt für 10 m Abstand
	micOffset: 0.008,      // Darsteller soll ~8 ms vor dem Lautsprecher ankommen
	sysLatency: 0.006,     // gemessene Systemlatenz (WING + Puffer) – wird abgezogen
	micRows: (main: 1.0, ff: 0.3, delay: 0.6),   // Zonenpegel für Mikroports
	maxObjDelay: 4.0,
	objAlign: \source,     // \source = Laufzeiten je Lautsprecher von der virtuellen Quelle aus (quellorientiert),
	                       // \stage  = alte feste Ausrichtung auf die Bühne
	subXover: 90,          // Trennfrequenz Sub (Hz)
	monitorOut: 22,        // Kopfhörer-Vorschau auf Ausgang 23/24 (unabhängig von der Lautsprecherzahl)
);

// name, x, y, Rolle  (Layout v1, siehe tools/sim_layout.py)
// Reihenfolge = Ausgangskanäle. Wird aus config/layout.json gelesen (Rollen: main ff delay surr sub).
~layoutFile = ~engineDir +/+ "../config/layout.json";
~alignRef = 0 @ -3;
~readLayout = {   // -> Lautsprecherliste oder nil; setzt Hörbezugspunkt und Bühnen-Bezugspunkt (Mitte der ersten Bühnen-Zone)
	if(File.exists(~layoutFile)) {
		var j = File.readAllString(~layoutFile).parseJSON, st;
		j["listener"] !? { |l| ~cfg.listener = l[0].asFloat @ l[1].asFloat };
		st = (j["zones"] ? []).detect { |z| z["kind"] == "stage" };
		st !? { ~alignRef = (st["x"].asFloat + (st["w"].asFloat / 2)) @ (st["y"].asFloat + (st["h"].asFloat / 2)) };
		j["speakers"].collect { |d| [d["name"].asSymbol, d["x"].asFloat, d["y"].asFloat, d["role"].asSymbol] }
	} { nil }
};
~speakers = ~readLayout.() ?? {
	[
		[\L, -13.5, -1, \main], [\C, 0, -1, \main], [\R, 13.5, -1, \main],
		[\FF1, -9, 0, \ff], [\FF2, -3, 0, \ff], [\FF3, 3, 0, \ff], [\FF4, 9, 0, \ff],
		[\D1, -8, 20, \delay], [\D2, 0, 20, \delay], [\D3, 8, 20, \delay],
		[\SL, -14.5, 24, \surr], [\SR, 14.5, 24, \surr], [\RL, -10, 47, \surr], [\RR, 10, 47, \surr],
		[\SUB, 0, 1, \sub]
	]
};
~nSpk = ~speakers.size;
~spkPos = ~speakers.collect { |s| s[1] @ s[2] };
// Zeitausrichtung für Atmos/Hall: Laufzeit vom Bezugspunkt Bühne (~alignRef) zum Lautsprecher
~calcAlign = { var d = ~spkPos.collect { |p| (p - ~alignRef).rho / ~cfg.c }; (d - d.minItem).min(0.29) };
~alignDelays = ~calcAlign.();
// Hall-Lautsprecher: Mains (ohne Center), Surrounds, Delay-Linie – höchstens 8, mittlere Delays fallen zuerst weg
~revSpk = {
	var idx = (0..~nSpk - 1).select { |i| [\main, \surr, \delay].includes(~speakers[i][3]) and: { ~speakers[i][0] != \C } };
	while { idx.size > 8 } {
		var del = idx.select { |i| ~speakers[i][3] == \delay };
		if(del.isEmpty) { idx = idx.keep(8) } { idx.remove(del.minItem { |i| ~spkPos[i].x.abs }) };
	};
	idx
}.value;
~subIdx = (0..~nSpk - 1).select { |i| ~speakers[i][3] == \sub };

// ---------------------------------------------------------------- Geometrie
// DBAP (distanzbasiertes Amplituden-Panning) – passt zu unregelmäßigen Outdoor-Layouts
~dbap = { |pos, roles, blur = 3.0, rolloff = 1.5|
	var g = ~speakers.collect { |s, i|
		var d, w;
		if(roles.includes(s[3])) {
			d = ((~spkPos[i].x - pos.x).squared + (~spkPos[i].y - pos.y).squared + blur.squared).sqrt;
			w = if(s[0] == \C) { 0.5 } { 1.0 };   // Center für Atmos zurückhaltend
			w / d.pow(rolloff)
		} { 0 }
	};
	var norm = g.squared.sum.sqrt;
	if(norm > 0) { g / norm } { g }
};

// ferne Objekte: Richtung behalten, Panning-Position auf Kreis um Hörposition
~panPos = { |pos|
	var v = pos - ~cfg.listener, r = v.rho;
	if(r > ~cfg.far) { ~cfg.listener + (v * (~cfg.far / r)) } { pos }
};

// Breite: 4 Teilquellen um die Objektposition (0/2 = linker Kanal, 1/3 = rechter Kanal, vom Hörer aus gesehen)
~widthPts = { |pos, w|
	var v = pos - ~cfg.listener, r = max(v.rho, 0.001), rad = v / r, left = Point(rad.y, rad.x.neg);
	[pos + (left * w), pos - (left * w),
	 pos + (left * (w * 0.35)) + (rad * (w * 0.9)), pos - (left * (w * 0.35)) - (rad * (w * 0.9))]
};

// Laufzeiten je Lautsprecher von der (ggf. auf den Fernkreis projizierten) Quelle aus
~srcDelays = { |pos|
	var p = ~panPos.(pos), d;
	if(~cfg.objAlign == \stage) { ~alignDelays } {
		d = ~spkPos.collect { |sp| (sp - p).rho / ~cfg.c };
		(d - d.minItem).min(0.28)
	}
};

// Distanzmodell: Pegel 1/r, Luftdämpfung als Tiefpass, Laufzeit
~distModel = { |pos|
	var r = max((pos - ~cfg.listener).rho, 1);
	(
		amp: (~cfg.refDist / r).min(2),
		lpf: (20000 / (1 + (r / 150))).clip(300, 20000),
		delay: (r / ~cfg.c).min(~cfg.maxObjDelay),
		r: r
	)
};

// Mikroports: Zonenpegel pro Lautsprecherreihe, seitliche Gewichtung nach x,
// Delays quellorientiert: d(Darsteller, LS)/c + Offset – Systemlatenz
~micMatrix = { |pos|
	var gains = Array.fill(~nSpk, 0), delays = Array.fill(~nSpk, 0);
	~cfg.micRows.keysValuesDo { |role, lvl|
		var idx = (0..~nSpk - 1).select { |i| ~speakers[i][3] == role };
		var w = idx.collect { |i| 1 / ((~spkPos[i].x - pos.x).abs + 4).pow(1.2) };
		w = w / w.squared.sum.sqrt;
		idx.do { |i, k| gains[i] = w[k] * lvl };
	};
	~nSpk.do { |i|
		delays[i] = max(0, ((~spkPos[i] - pos).rho / ~cfg.c) + ~cfg.micOffset - ~cfg.sysLatency);
	};
	[gains, delays]
};

// ---------------------------------------------------------------- SynthDefs
// Objekt-Spatializer in 4 Varianten (CPU): M/S = Mono-/Stereo-Eingang, P/W = Punkt / breit.
// Breit: 4 Teilquellen um die Position, dekorreliert. Dazu Laufzeit je Lautsprecher, Hall- und Sub-Send.
// Die Variante wird in ~updateObj passend gewählt und bei Bedarf überblendet (~makeSpat).
~atmosIdx = (0..~nSpk - 1).select { |i| [\main, \delay, \surr].includes(~speakers[i][3]) };
[[\spatMP, false, false], [\spatMW, false, true], [\spatSP, true, false], [\spatSW, true, true]].do { |v|
	var stereo = v[1], wide = v[2];
	SynthDef(v[0], { |in, out = 0, amp = 0, lpf = 20000, hpf = 20, dist = 0, dlag = 0.3, gain = 1, gfade = 0.3,
		revBus, revAmp = 0.25, subBus, lfe = 1, decor = 0, gate = 1, fade = 2|
		var env = EnvGen.kr(Env.asr(fade, 1, fade, \sin), gate, doneAction: 2);
		var g = NamedControl.kr(\gains, 0 ! (4 * ~nSpk), 0.2);
		var sd = NamedControl.kr(\sdel, 0 ! ~nSpk, 0.3);
		var dc = decor.lag(0.5) * 2 - 1, copies, mono, l, r;
		var chans = In.ar(in, if(stereo) { 2 } { 1 }).asArray.collect { |x|
			x = DelayC.ar(x, ~cfg.maxObjDelay, Lag.kr(dist, dlag));          // Laufzeit + Doppler
			x = HPF.ar(LPF.ar(LPF.ar(x, lpf.lag(0.3)), lpf.lag(0.3)), hpf.lag(0.3));   // Luftdämpfung / Klang
			x * amp.lag(0.3) * Lag.kr(gain, gfade) * env
		};
		var ap = { |x, k|   // Dekorrelation: Allpass-Kette, je Teilquelle andere Zeiten
			[[0.0131, 0.0057], [0.0113, 0.0071], [0.0167, 0.0049]][k].do { |t| x = AllpassN.ar(x, 0.02, t, 0.06) };
			x
		};
		l = chans[0]; r = chans.last; mono = chans.mean;
		copies = if(wide) {
			[l, XFade2.ar(r, ap.(r, 0), dc), XFade2.ar(l, ap.(l, 1), dc), XFade2.ar(r, ap.(r, 2), dc)]
		} { chans };
		Out.ar(revBus, mono * revAmp.lag(0.3));
		Out.ar(subBus, mono * lfe.lag(0.3));
		~atmosIdx.do { |i|
			Out.ar(out + i, DelayL.ar(copies.collect { |c, k| c * g[k * ~nSpk + i] }.sum, 0.3, sd[i]));
		};
	}).add;
};
~objSt = { |o| if(o.stereo > 0 or: { (o.fx ? []).size > 0 } or: { o[\agIn].notNil }) { 1 } { 0 } };   // mit Effekten / Ton-Eingang aus dem Graphen immer zweikanalig
~spatDefFor = { |o| ("spat" ++ if(~objSt.(o) > 0) { "S" } { "M" } ++ if(o.width > 0) { "W" } { "P" }).asSymbol };

SynthDef(\spatMic, { |in, gain = 1, gfade = 0.3, revBus, revAmp = 0.15, gate = 1, fade = 0.5|
	var sig = In.ar(in, 1);
	var env = EnvGen.kr(Env.asr(fade, 1, fade), gate, doneAction: 2);
	var g = NamedControl.kr(\gains, 0 ! ~nSpk, 0.05);
	var d = NamedControl.kr(\delays, 0 ! ~nSpk, 0.05);
	sig = sig * Lag.kr(gain, gfade) * env;
	Out.ar(revBus, sig * revAmp);
	Out.ar(0, ~nSpk.collect { |i| DelayC.ar(sig, 0.3, d[i]) * g[i] });
}).add;

// 8-kanaliges Feedback-Delay-Netzwerk (Hadamard), Ausgänge dekorreliert auf 8 Lautsprecher
SynthDef(\fdn, { |in, out = 0, t60 = 1.5, size = 1, damp = 6000, pre = 0.02, amp = 0.5|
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
	n.do { |i| Out.ar(out + ~revSpk.wrapAt(i), x[i] * amp.lag(2)) };
}).add;

// ---------------------------------------------------------------- Klangquellen (prozedural, epochentreu)
SynthDef(\src_waves, { |out, density = 0.5|
	var swell = LFNoise2.kr(0.12).range(0.2, 1) * SinOsc.kr(0.09 + LFNoise1.kr(0.05).range(0, 0.04)).range(0.35, 1);
	var sig = LPF.ar(BrownNoise.ar, swell.linexp(0.07, 1, 250, 2000 + (density * 2000))) * swell;
	sig = sig + (HPF.ar(PinkNoise.ar, 3500) * swell.cubed * 0.15);   // Gischt
	Out.ar(out, sig * 0.5);
}).add;

SynthDef(\src_gulls, { |out, density = 0.3|
	var trig = Dust.kr(density * 1.2);
	var calls = Trig1.kr(trig, TRand.kr(0.3, 1.2, trig)) * Impulse.kr(TRand.kr(3, 5, trig));  // „kia-kia-kia“
	var f = Latch.kr(TRand.kr(1700, 2500, calls), calls);
	var penv = EnvGen.kr(Env([1.0, 1.3, 0.75], [0.06, 0.2], [\sin, \lin]), calls);
	var aenv = EnvGen.kr(Env.perc(0.015, 0.22, 1, -3), calls);
	var fr = f * penv * SinOsc.kr(17, 0, 0.02, 1);
	var src = Pulse.ar(fr * 0.5, 0.25);
	var sig = BPF.ar(src, fr, 0.25) + BPF.ar(src, fr * 1.7, 0.3, 0.4);
	Out.ar(out, sig * aenv * 0.8);
}).add;

SynthDef(\src_engine, { |out, density = 0.5|   // Dampfmaschine + Schaufelrad
	var rate = density.lag(3).linlin(0, 1, 0.7, 2.5);
	var chuff = Decay2.ar(Impulse.ar(rate * 2), 0.01, 0.3 / rate) * LPF.ar(PinkNoise.ar, 1100);
	var thump = Ringz.ar(Decay2.ar(Impulse.ar(rate), 0.005, 0.05), 52, 0.35, 0.25);
	var paddle = BPF.ar(BrownNoise.ar, 380, 1) * LFPulse.kr(rate * 4, 0, 0.35).lag(0.06) * 0.6;
	Out.ar(out, (chuff * 0.7 + thump + paddle).tanh * 0.6);
}).add;

SynthDef(\src_whistle, { |out, t_trig = 0, base = 196, dur = 2.5|   // Dampfpfeife (Akkord)
	var env = EnvGen.kr(Env([0, 1, 1, 0], [0.3, dur, 0.7], [2, 0, -3]), t_trig);
	var bend = EnvGen.kr(Env([0.9, 1], [0.5], \sin), t_trig);
	var f = base * bend * [1, 1.26, 1.5] * (1 + LFNoise2.kr(5, 0.004));
	var exc = PinkNoise.ar(2) + Saw.ar(f, 0.15).sum;
	var tone = Mix(BPF.ar(exc, (f *.x [1, 2, 3]).flat, 0.006, 8));
	var air = BPF.ar(WhiteNoise.ar, 2800, 1.5) * 0.1;
	Out.ar(out, (tone + air) * env * 0.35);
}).add;

SynthDef(\src_bell, { |out, t_trig = 0, freq = 620|   // Schiffsglocke, Doppelschlag
	var strikes = t_trig + TDelay.kr(t_trig, 0.55);
	var exc = Decay.ar(K2A.ar(strikes), 0.003, WhiteNoise.ar(0.3));
	var sig = Klank.ar(`[[1, 2.0, 2.76, 4.07, 5.43], [1, 0.6, 0.45, 0.25, 0.15], [4, 3, 2.2, 1.5, 1]], exc, freq);
	Out.ar(out, sig * 0.15);
}).add;


// feste Zeitausrichtung (Atmos + Hall), Mikroports laufen daran vorbei
SynthDef(\align, { |in|
	var sig = In.ar(in, ~nSpk), d = NamedControl.kr(\d, ~alignDelays, 0.5);
	Out.ar(0, ~nSpk.collect { |i| DelayL.ar(sig[i], 0.3, d[i]) });
}).add;

// Sub: Summe der Objekt-Sends, Tiefpass 4. Ordnung
SynthDef(\sub, { |in, freq = 90, amp = 1|
	var sig = LPF.ar(LPF.ar(In.ar(in, 1), freq), freq) * amp.lag(0.3);
	~subIdx.do { |ch| Out.ar(ch, sig) };
}).add;

// Ausgangsstufe: Master, Trim/Stumm je Lautsprecher, Testrauschen, Sicherheitsbegrenzer – OHNE Lookahead,
// damit keine Zusatzlatenz für die Mikroports entsteht (Limiter.ar hätte ~10 ms)
SynthDef(\master, { |ceil = -1, gain = 1, testAmp = 0.1|
	var trim = NamedControl.kr(\trim, 1 ! ~nSpk, 0.1);
	var test = NamedControl.kr(\test, 0 ! ~nSpk, 0.05);
	var sig = In.ar(0, ~nSpk) * gain.lag(0.5) * trim;
	sig = sig + (PinkNoise.ar(testAmp) * LFPulse.kr(1.5, 0, 0.6).lag(0.01) * test);
	sig = Compander.ar(sig, sig, (ceil - 4).dbamp, 1, 0.1, 0.0005, 0.15);
	ReplaceOut.ar(0, sig.clip2(ceil.dbamp));
}).add;

SynthDef(\src_mic, { |out, ch = 0| Out.ar(out, SoundIn.ar(ch)) }).add;
// externe Quelle (JACK/PipeWire-Eingang): 'in:3' = Eingang 3 mono, 'in:3+4' = Stereo-Paar
SynthDef(\src_in, { |out, ch = 0, st = 0| Out.ar(out, [SoundIn.ar(ch), SoundIn.ar(ch + 1) * st]) }).add;
~inSpec = { |src|
	var str = src.asString, parts;
	if(str.beginsWith("in:")) { parts = str.drop(3).split($+); [parts[0].asInteger.max(1) - 1, if(parts.size > 1) { 1 } { 0 }] } { nil }
};

(~engineDir +/+ "samples.scd").load;
(~engineDir +/+ "control.scd").load;
(~engineDir +/+ "fx.scd").load;
(~engineDir +/+ "audiograph.scd").load;

// ---------------------------------------------------------------- JSON (Szenen-Dateien)
~toJson = { |v|
	case
	{ v.isNil } { "null" }
	{ v.isKindOf(Boolean) } { v.asString }
	{ v.isKindOf(Symbol) or: { v.isKindOf(String) } } { v.asString.quote }
	{ v.isNumber } { if(v.isKindOf(Integer)) { v.asString } { v.round(0.001).clip(-1e9, 1e9).asString } }
	{ v.isKindOf(Dictionary) } {
		"{" ++ v.keys.asArray.sort.collect { |k| k.asString.quote ++ ":" ++ ~toJson.(v[k]) }.join(",") ++ "}"
	}
	{ v.isKindOf(SequenceableCollection) } { "[" ++ v.collect { |x| ~toJson.(x) }.join(",") ++ "]" }
	{ true } { v.asString.quote };
};

// ---------------------------------------------------------------- Server-Struktur
// Aufruf nach s.sync (SynthDefs müssen am Server angekommen sein): ~engineInit.()
~engineInit = {
~gSrc = Group.head(s);
~gFx = Group.after(~gSrc);      // Effekte (VST3) je Objekt, zwischen Quelle und Verräumlichung
~gSpat = Group.after(~gFx);
~gRev = Group.after(~gSpat);
~revBus = Bus.audio(s, 1);
~subBus = Bus.audio(s, 1);
~atmosBus = Bus.audio(s, ~nSpk);

~rooms = (
	open:    (t60: 0.5, size: 1.6, damp: 2500, pre: 0.04, amp: 0.25),   // Hafen/Park
	salon:   (t60: 0.9, size: 0.45, damp: 5000, pre: 0.008, amp: 0.5),  // Dampfer-Salon, Holz
	club:    (t60: 1.4, size: 0.8, damp: 4500, pre: 0.015, amp: 0.5),   // Reform Club
	bahnhof: (t60: 3.5, size: 2.0, damp: 4000, pre: 0.03, amp: 0.6),    // Bahnhofshalle, Glas/Eisen
);
~currentRoom = \open;
~setRoom = { |name|
	var r = ~rooms[name];
	if(r.notNil) { ~roomCur = r.copy; ~rev.set(*r.asKeyValuePairs); ~currentRoom = name; ~roomDirty = true; "Raum: %".format(name).postln } { "unbekannter Raum %".format(name).warn };
};
// einzelne Hall-Werte von Hand/aus dem Graphen (t60 size damp pre amp); /room/save legt daraus ein Preset an
~roomLimits = (t60: [0.1, 12], size: [0.2, 4], damp: [500, 16000], pre: [0, 0.2], amp: [0, 2]);
~roomCur = ~rooms[\open].copy;
~roomSet = { |key, val|
	var lim = ~roomLimits[key];
	if(lim.notNil and: { val.isNumber }) {
		val = val.clip(lim[0], lim[1]);
		if(((~roomCur[key] ? -1) - val).abs > 1e-5) { ~roomCur[key] = val; ~rev.set(key, val); ~roomDirty = true };
	};
};
~roomsFile = ~engineDir +/+ "../config/rooms.json";
if(File.exists(~roomsFile)) {
	try { File.readAllString(~roomsFile).parseJSON.keysValuesDo { |k, d|
		var r = (); d.keysValuesDo { |kk, v| r[kk.asSymbol] = v.asFloat }; ~rooms[k.asSymbol] = r } } { "rooms.json nicht lesbar".warn };
};
~roomSave = { |name|
	var out = ();
	~rooms[name] = ~roomCur.copy; ~currentRoom = name;
	~rooms.keysValuesDo { |k, r| out[k] = r };
	File.use(~roomsFile, "w", { |f| f.write(~toJson.(out)) });
	~roomDirty = true; ~onSceneList.();
};

// ---------------------------------------------------------------- Objekte
~objects = IdentityDictionary.new;

~updateObj = { |o|
	var dm, m, pts, dec, gains, wide;
	if(o.kind == \mic) {
		m = ~micMatrix.(o.pos);
		o.spat.set(\gains, m[0], \delays, m[1]);
	} {
		dm = ~distModel.(o.pos);
		if(o.spatDef != ~spatDefFor.(o)) { ~makeSpat.(o, 0.25) };   // Punkt <-> breit: Variante überblenden
		wide = o.width > 0;
		dec = (o.width / 6).clip(0, 1);
		// Teilquellen: breit 4 (kohärent → 1/4, dekorreliert → 1/2), Punkt 1 (mono) bzw. 2 (stereo, je 1/2)
pts = if(wide) { ~widthPts.(o.pos, o.width) } { o.pos ! (1 + ~objSt.(o)) };
		gains = pts.collect { |p| ~dbap.(~panPos.(p), [\main, \delay, \surr]) }.flatten
			/ if(wide) { 4 - (2 * dec) } { pts.size };
		gains = gains.extend(4 * ~nSpk, 0);
		o.spat.set(\amp, dm.amp, \lpf, min(dm.lpf, o.lpf), \hpf, o.hpf, \dist, (dm.delay * o.doppler).min(~cfg.maxObjDelay),
			\decor, dec, \lfe, o.lfe,
			// Hall-Anteil fällt langsamer als der Direktschall → fern = halliger
			\revAmp, (0.25 * o.rev / dm.amp.max(0.006).pow(0.3)).min(3),
			\sdel, ~srcDelays.(o.pos), \gains, gains);
	};
};

// (Neu-)Anlegen des Spatializers; ein vorhandener wird ausgeblendet (Wechsel Punkt <-> breit)
~makeSpat = { |o, fade = 2|
	o.spat !? { |old| old.set(\fade, fade, \gate, 0) };
	o.spatDef = if(o.kind == \mic) { \spatMic } { ~spatDefFor.(o) };
	o.spat = Synth(o.spatDef, [in: o[\agIn] ? o.bus, out: 0, revBus: ~revBus, subBus: ~subBus,
		gain: if(o.mute) { 0 } { o.gainDb.dbamp }, fade: fade], ~gSpat);
};

~addObj = { |id, src, pos, gainDb = 0, args, fade = 2, kind = \atmos|
	var ent = ~libEntry.(src), a = (args ? []).asDict, bus, o, inp = ~inSpec.(src);
	if(ent.isNil and: { inp.isNil } and: { SynthDescLib.global[src.asSymbol].isNil }) {
		"unbekannte Quelle % (Objekt %)".format(src, id).warn; nil
	} {
		bus = Bus.audio(s, 2);
		o = (id: id, kind: kind, pos: pos, bus: bus, doppler: 1, srcDef: src.asSymbol, gainDb: gainDb, mute: false,
			density: a[\density] ? 0.5, width: a[\width] ? 0, rev: 1, lpf: 20000, hpf: 20, pitch: 1, lfe: 1,
			smode: \synth, stereo: 0, micCh: a[\ch]);
		~removeObj.(id, 0.1);
o.src = case
			{ ent.notNil } { ~smpStart.(o, ent) }
			{ inp.notNil } { o.smode = \input; o.stereo = inp[1]; Synth(\src_in, [out: bus, ch: inp[0], st: inp[1]], ~gSrc) }
			{ true } { Synth(src, [out: bus] ++ (args ? []), ~gSrc) };
		~makeSpat.(o, fade);
		~objects[id] = o;
		~updateObj.(o);
		~agRefresh.();
		o
	}
};

~removeObj = { |id, fade = 2|
	var o = ~objects.removeAt(id);
	if(o.notNil) {
		o.mover.stop; o.task.stop;
		o.spat.set(\fade, fade, \gate, 0);
		~agRefresh.();
		SystemClock.sched(fade + 0.3, { ~fxFreeAll.(o); o.src.free; o.bus.free; o[\agIn] !? { |b| b.free }; nil });
	};
};

~moveObj = { |o, to, sec|
	var from = o.pos, steps = max(1, (sec * 30).asInteger);
	o.mover.stop;
	o.mover = Routine {
		steps.do { |i|
			o.pos = from + ((to - from) * ((i + 1) / steps));
			~updateObj.(o);
			(1 / 30).wait;
		};
	}.play(SystemClock);
};

~objCmd = { |id, cmd, a, msgPath|
	var o = ~objects[id];
	if(o.isNil) { "unbekanntes Objekt %".format(id).warn } {
		switch(cmd,
			"pos", { o.mover.stop; o.pos = a[0] @ a[1]; ~updateObj.(o) },
			"posad", {   // Azimut (0° = Bühne, + = rechts), Distanz ab Hörposition
				o.mover.stop;
				o.pos = ~cfg.listener + ((a[1] * sin(a[0].degrad)) @ (a[1] * cos(a[0].degrad).neg));
				~updateObj.(o)
			},
			"move", { ~moveObj.(o, a[0] @ a[1], a[2]) },
			"gain", { o.gainDb = a[0]; if(o.mute.not) { o.spat.set(\gfade, a[1] ? 0.3, \gain, a[0].dbamp) } },
			"mute", { o.mute = a[0] > 0; o.spat.set(\gfade, 0.1, \gain, if(o.mute) { 0 } { o.gainDb.dbamp }) },
			"density", { o.density = a[0]; o.src.set(\density, a[0]) },
			"trigger", { if(o.lib.notNil) { ~smpShot.(o, 0, 1) } { o.src.set(\t_trig, 1) } },
			"doppler", { o.doppler = a[0].clip(0, 1.5); ~updateObj.(o) },   // 0 = ohne Laufzeit/Doppler, 1 = physikalisch, > 1 übertrieben
			"width", { o.width = a[0].clip(0, 200); ~updateObj.(o) },          // Radius in m
			"rev", { o.rev = a[0].clip(0, 4); ~updateObj.(o) },                // Hall-Anteil (1 = normal)
			"lpf", { o.lpf = a[0].clip(100, 20000); ~updateObj.(o) },
			"hpf", { o.hpf = a[0].clip(20, 8000); ~updateObj.(o) },
			"lfe", { o.lfe = a[0].clip(0, 2); ~updateObj.(o) },                // Sub-Anteil
			"pitch", { o.pitch = a[0].clip(0.25, 4); o.src.set(\rate, o.pitch) },
"remove", { ~removeObj.(id, a[0] ? 2) },
				"fx", { ~fxCmd.(o, a, msgPath) },
			{ "unbekannter Befehl %".format(cmd).warn }
		);
	};
};

// Layout live übernehmen: nur Positionen/Zonen geändert → ohne Unterbrechung; andere Anzahl/Namen/Rollen → Neustart
~layoutReload = {
	var old = ~speakers, new = ~readLayout.();
	if(new.notNil) {
		if(new.size == old.size and: { new.every { |sp, i| sp[0] == old[i][0] and: { sp[3] == old[i][3] } } }) {
			~speakers = new; ~spkPos = new.collect { |sp| sp[1] @ sp[2] };
			~alignDelays = ~calcAlign.(); ~align.set(\d, ~alignDelays);
			~objects.do { |o| ~updateObj.(o) };
			~onLayout.();
			"Layout übernommen".postln;
		} { ~engineRestart.() };
	};
};

// ---------------------------------------------------------------- Lautsprecher (Einmessen)
~spkTrimDb = 0 ! ~nSpk; ~spkMute = false ! ~nSpk; ~spkTest = 0 ! ~nSpk;
~spkApply = {
	~master.set(\trim, ~nSpk.collect { |i| if(~spkMute[i]) { 0 } { ~spkTrimDb[i].dbamp } }, \test, ~spkTest);
};
~spkCmd = { |name, cmd, a|
	var i = ~speakers.detectIndex { |sp| sp[0] == name };
	if(i.isNil) { "unbekannter Lautsprecher %".format(name).warn } {
		switch(cmd,
			"trim", { ~spkTrimDb[i] = a[0].clip(-40, 12) },
			"mute", { ~spkMute[i] = a[0] > 0 },
			"test", { ~spkTest[i] = a[0].clip(0, 1) }
		);
		~spkApply.();
	};
};

// ---------------------------------------------------------------- Szenen
// Code-Szenen (scenes/*.scd) und gespeicherte Szenen (scenes/*.json, vom Pult)
~scenes = ();
~sceneDir = ~engineDir +/+ "../scenes";
(~sceneDir +/+ "*.scd").pathMatch.do { |p| p.load };
~sceneFile = { |name| ~sceneDir +/+ name.asString ++ ".json" };
~sceneNames = {
	(~scenes.keys.asArray ++ (~sceneDir +/+ "*.json").pathMatch.collect { |p| p.basename.splitext[0].asSymbol }).asSet.asArray.sort
};

// Zustand als Daten (für Szenen-Dateien und die automatische Sicherung)
~sceneData = { |withMics = false, fxDir, fxForce = false|
	var objs = ~objects.values.select { |o| withMics or: { o.kind != \mic } }.collect { |o|
		var d = (id: o.id, src: o.srcDef, kind: o.kind, x: o.pos.x, y: o.pos.y, gain: o.gainDb, density: o.density,
			width: o.width, rev: o.rev, lpf: o.lpf, hpf: o.hpf, pitch: o.pitch, lfe: o.lfe,
			mute: o.mute, doppler: o.doppler);
		o.micCh !? { d[\ch] = o.micCh };
		o.loco !? { d[\loco] = o.loco.copy };
		o.bigben !? { |b| d[\bigben] = (parts: b.parts ? [], muffle: b.muffle, tempo: b.tempo, mode: b.mode, orbit: b.orbit.copy) };   // Big Ben: getrennte Glocken-Objekte
		if((o.fx ? []).size > 0) { d[\fx] = ~fxData.(o, fxDir, fxForce) };
		d
	}.asArray.sort { |x, y| x[\id] <= y[\id] };
	(room: ~currentRoom, roomParams: ~roomCur.copy, roomFx: ~fxData.(~roomHolder, fxDir, fxForce),
		graph: ~graphDoc ?? { ~graphEmpty.() }, agFx: ~agFxData.(fxDir, fxForce), objects: objs)
};

~saveScene = { |name|
	var fxDir = ~sceneDir +/+ name.asString ++ ".fx";
	File.use(~sceneFile.(name), "w", { |f| f.write(~toJson.(~sceneData.(false, fxDir, true))) });
	~currentScene = name;
	"Szene gespeichert: %".format(name).postln;
	~onSceneList.();
};

~applyScene = { |j, fade = 3|
	var num = { |d, k, def| if(d[k].isNil) { def } { d[k].asFloat } };
	j["room"] !? { |r| ~setRoom.(r.asSymbol) };
	j["roomParams"] !? { |rp| rp.keysValuesDo { |k, v| ~roomSet.(k.asSymbol, v.asFloat) } };
	~fxFreeAll.(~roomHolder);
	(j["roomFx"] ? []).do { |fd| ~fxRestore.(~roomHolder, fd) };
	~graphSet.(~jconv.(j["graph"] ?? { ~graphEmpty.() }));
	~agFxRestore.(j["agFx"]);
	j["objects"].do { |d|
		var id = d["id"].asSymbol, mic = d["kind"] == "mic";
		var o = ~addObj.(id, d["src"].asSymbol, num.(d, "x", 0) @ num.(d, "y", 0), num.(d, "gain", 0),
			if(mic) { [ch: num.(d, "ch", 0)] } { [density: num.(d, "density", 0.5)] }, if(mic) { 0.5 } { fade },
			if(mic) { \mic } { \atmos });
		if(o.notNil) {
			o.width = num.(d, "width", 0); o.rev = num.(d, "rev", 1); o.lpf = num.(d, "lpf", 20000);
			o.hpf = num.(d, "hpf", 20); o.pitch = num.(d, "pitch", 1); o.lfe = num.(d, "lfe", 1);
			o.doppler = num.(d, "doppler", 1); o.mute = d["mute"].asString == "true";
if(mic.not) { o.src.set(\rate, o.pitch) };
			(d["fx"] ? []).do { |fd| ~fxRestore.(o, fd) };
			if(o.mute) { o.spat.set(\gain, 0) };
			~updateObj.(o);
			d["bigben"] !? { |bd|   // Glocken-Objekte (eigene Einträge dieser Szene) wieder mit Big Ben verknüpfen
				SystemClock.sched(0.5, {
					~objects[id] !? { |ob| var b = ~bbInit.(ob), ps = (bd["parts"] ? []).collect(_.asSymbol);
						b.muffle = num.(bd, "muffle", 0); b.tempo = num.(bd, "tempo", 1); ob.src.set(\muffle, b.muffle);
						if(bd["mode"].notNil) { ~bbSetMode.(ob, bd["mode"].asSymbol) };
						if(ps.size == 5) { b.parts = ps; ~bbRoute.(ob);
							bd["orbit"] !? { |ot| ~bbOrbit.(ob, num.(ot, "on", 0) > 0, num.(ot, "r", 8), num.(ot, "v", 20)) } } };
					nil
				});
			};
			d["loco"] !? { |lc|
				SystemClock.sched(0.5, {
					~objects[id] !? { |ob| ob.loco !? { |cur|
						lc.keysValuesDo { |k, v| if(v.notNil) { cur[k.asSymbol] = v.asFloat } } } };
					nil
				});
			};
		};
	};
};
~loadSceneFile = { |name, fade = 3| ~applyScene.(File.readAllString(~sceneFile.(name)).parseJSON, fade) };

~currentScene = nil;
~loadScene = { |name, fade = 3|
	var sc = ~scenes[name], file = File.exists(~sceneFile.(name));
	if(sc.isNil and: { file.not }) { "unbekannte Szene %".format(name).warn } {
		~objects.keys.copy.do { |id| if(~objects[id].kind != \mic) { ~removeObj.(id, fade) } };
if(file) { ~loadSceneFile.(name, fade) } {   // gespeicherte Fassung hat Vorrang
			~fxFreeAll.(~roomHolder); ~graphSet.(~graphEmpty.()); sc.(fade) };
		~currentScene = name;
		"Szene: %".format(name).postln;
	};
};

// ---------------------------------------------------------------- OSC-API
~micId = { |n| ("mic" ++ n).asSymbol };
thisProcess.removeOSCRecvFunc(~oscFunc);
~oscFunc = { |msg, time, addr|
	var p = msg[0].asString.split($/).reject(_.isEmpty), a = msg[1..];
	switch(p[0],
		"scene", { switch(p[1],
			"load", { ~loadScene.(a[0].asSymbol, a[1] ? 3) },
			"save", { ~saveScene.(a[0].asSymbol) })
		},
"room", { switch(p[1],
			"preset", { ~setRoom.(a[0].asSymbol) },
			"set", { ~roomSet.(a[0].asSymbol, a[1]) },
			"save", { ~roomSave.(a[0].asSymbol) },
			"fx", { ~fxCmd.(~roomHolder, a, p) })
		},
		"obj", { ~objCmd.(p[1].asSymbol, p[2], a, p) },
		"ag", { if(p[2] == "fx") { ~agCmd.(p[1].asSymbol, a) } },
		"graph", { if(p[1] == "set") { ~graphSet.(~jconv.(a[0].asString.parseJSON), a[1]) } },
		"tl", { switch(p[1],
			"play", { ~tl[\playing] = a[0] > 0 },
			"seek", { ~tl[\t] = a[0].clip(0, ~tl[\len]) },
			"len", { ~tlSetLen.(a[0]) })
		},
		"layout", { if(p[1] == "reload") { ~layoutReload.() } },
		"vst", { if(p[1] == "scan") { ~fxScan.(true) } },
		"spk", { ~spkCmd.(p[1].asSymbol, p[2], a) },
		"lib", { if(p[1] == "rescan") { fork { ~libLoad.() } } },
		"mic", {
			if(p[2] == "on") {   // /mic/<n>/on <Eingang>
				~addObj.(~micId.(p[1]), \src_mic, 0 @ -3, 0, [ch: a[0].max(0)], 0.5, \mic)
			} { ~objCmd.(~micId.(p[1]), p[2], a) }
		},
		"status", {
			addr.sendMsg("/status/reply", ~currentScene ? \none, ~objects.size, s.peakCPU, s.avgCPU)
		}
	);
};
thisProcess.addOSCRecvFunc(~oscFunc);
~roomHolder = (id: \room, isRoom: true);
~rev = Synth(\fdn, [in: ~revBus, out: ~atmosBus], ~gRev);
~gRoomFx = Group.after(~rev);   // Hall-Plugins (VST3) parallel zum eingebauten Hall
~agInit.();                     // Audio-Graph (engine/audiograph.scd)
~align = Synth(\align, [in: ~atmosBus], ~gRev, \addToTail);
~sub = Synth(\sub, [in: ~subBus, freq: ~cfg.subXover], ~gRev, \addToTail);
~master = Synth(\master, nil, ~gRev, \addToTail);
~libLoad.();
"Engine bereit – OSC auf Port %".format(NetAddr.langPort).postln;
};
)
