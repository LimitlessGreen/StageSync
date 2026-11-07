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
);

// name, x, y, Rolle  (Layout v1, siehe tools/sim_layout.py)
~speakers = [
	[\L, -13.5, -1, \main], [\C, 0, -1, \main], [\R, 13.5, -1, \main],
	[\FF1, -9, 0, \ff], [\FF2, -3, 0, \ff], [\FF3, 3, 0, \ff], [\FF4, 9, 0, \ff],
	[\D1, -8, 20, \delay], [\D2, 0, 20, \delay], [\D3, 8, 20, \delay],
	[\SL, -14.5, 24, \surr], [\SR, 14.5, 24, \surr], [\RL, -10, 47, \surr], [\RR, 10, 47, \surr]
];
~nSpk = ~speakers.size;
~spkPos = ~speakers.collect { |s| s[1] @ s[2] };
// Zeitausrichtung für Atmos/Hall: Laufzeit von Bezugspunkt Bühne (0,-3) zum Lautsprecher
~alignRef = 0 @ -3;
~alignDelays = ~spkPos.collect { |p| (p - ~alignRef).rho / ~cfg.c };
~alignDelays = ~alignDelays - ~alignDelays.minItem;
~revSpk = [\L, \R, \D1, \D3, \SL, \SR, \RL, \RR].collect { |n| ~speakers.detectIndex { |s| s[0] == n } };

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
SynthDef(\spatAtmos, { |in, out = 0, amp = 0, lpf = 20000, dist = 0, dlag = 0.3, gain = 1, gfade = 0.3,
	revBus, revAmp = 0.25, gate = 1, fade = 2|
	var sig = In.ar(in, 1);
	var env = EnvGen.kr(Env.asr(fade, 1, fade, \sin), gate, doneAction: 2);
	var g = NamedControl.kr(\gains, 0 ! ~nSpk, 0.2);
	sig = DelayC.ar(sig, ~cfg.maxObjDelay, Lag.kr(dist, dlag));   // Laufzeit + Doppler
	sig = LPF.ar(LPF.ar(sig, lpf.lag(0.3)), lpf.lag(0.3));           // Luftdämpfung
	sig = sig * amp.lag(0.3) * Lag.kr(gain, gfade) * env;
	Out.ar(revBus, sig * revAmp);
	Out.ar(out, sig * g);
}).add;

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
	~revSpk.do { |ch, i| Out.ar(out + ch, x[i] * amp.lag(2)) };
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

SynthDef(\src_voice, { |out|   // Platzhalter-„Stimme“ für Tests ohne Mikro
	var syl = (LFNoise0.kr(4) > -0.3).lag(0.03);
	var f0 = LFNoise1.kr(3).range(110, 170);
	var f1 = LFNoise0.kr(6).range(300, 800).lag(0.05), f2 = LFNoise0.kr(6).range(900, 2200).lag(0.05);
	var sig = Formant.ar(f0, f1, 200, 0.5) + Formant.ar(f0, f2, 300, 0.25);
	Out.ar(out, sig * syl * 0.5);
}).add;

// feste Zeitausrichtung (Atmos + Hall), Mikroports laufen daran vorbei
SynthDef(\align, { |in|
	var sig = In.ar(in, ~nSpk);
	Out.ar(0, ~nSpk.collect { |i| DelayN.ar(sig[i], 0.25, ~alignDelays[i]) });
}).add;

// Sicherheitsbegrenzer auf allen Ausgängen (Show-Schutz) – OHNE Lookahead,
// damit keine Zusatzlatenz für die Mikroports entsteht (Limiter.ar hätte ~10 ms)
SynthDef(\master, { |ceil = -1, gain = 1|
	var sig = In.ar(0, ~nSpk) * gain.lag(0.5);
	sig = Compander.ar(sig, sig, (ceil - 4).dbamp, 1, 0.1, 0.0005, 0.15);
	ReplaceOut.ar(0, sig.clip2(ceil.dbamp));
}).add;

SynthDef(\src_mic, { |out, ch = 0| Out.ar(out, SoundIn.ar(ch)) }).add;

// ---------------------------------------------------------------- Server-Struktur
// Aufruf nach s.sync (SynthDefs müssen am Server angekommen sein): ~engineInit.()
~engineInit = {
~gSrc = Group.head(s);
~gSpat = Group.after(~gSrc);
~gRev = Group.after(~gSpat);
~revBus = Bus.audio(s, 1);
~atmosBus = Bus.audio(s, ~nSpk);

~rooms = (
	open:    (t60: 0.5, size: 1.6, damp: 2500, pre: 0.04, amp: 0.25),   // Hafen/Park
	salon:   (t60: 0.9, size: 0.45, damp: 5000, pre: 0.008, amp: 0.5),  // Dampfer-Salon, Holz
	club:    (t60: 1.4, size: 0.8, damp: 4500, pre: 0.015, amp: 0.5),   // Reform Club
	bahnhof: (t60: 3.5, size: 2.0, damp: 4000, pre: 0.03, amp: 0.6),    // Bahnhofshalle, Glas/Eisen
);
~setRoom = { |name|
	var r = ~rooms[name];
	if(r.notNil) { ~rev.set(*r.asKeyValuePairs); "Raum: %".format(name).postln } { "unbekannter Raum %".format(name).warn };
};

// ---------------------------------------------------------------- Objekte
~objects = IdentityDictionary.new;

~updateObj = { |o|
	var dm, m;
	if(o.kind == \mic) {
		m = ~micMatrix.(o.pos);
		o.spat.set(\gains, m[0], \delays, m[1]);
	} {
		dm = ~distModel.(o.pos);
		o.spat.set(\amp, dm.amp, \lpf, dm.lpf, \dist, dm.delay * o.doppler,
			\gains, ~dbap.(~panPos.(o.pos), [\main, \delay, \surr]));
	};
};

~addObj = { |id, src, pos, gainDb = 0, args, fade = 2, kind = \atmos|
	var bus = Bus.audio(s, 1);
	var o = (id: id, kind: kind, pos: pos, bus: bus, doppler: 1);
	~removeObj.(id, 0.1);
	o.src = Synth(src, [out: bus] ++ (args ? []), ~gSrc);
	o.spat = Synth(if(kind == \mic) { \spatMic } { \spatAtmos },
		[in: bus, out: ~atmosBus, revBus: ~revBus, gain: gainDb.dbamp, fade: fade], ~gSpat);
	~objects[id] = o;
	~updateObj.(o);
	o
};

~removeObj = { |id, fade = 2|
	var o = ~objects.removeAt(id);
	if(o.notNil) {
		o.mover.stop;
		o.spat.set(\fade, fade, \gate, 0);
		SystemClock.sched(fade + 0.3, { o.src.free; o.bus.free; nil });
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

~objCmd = { |id, cmd, a|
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
			"gain", { o.spat.set(\gfade, a[1] ? 0.3, \gain, a[0].dbamp) },
			"density", { o.src.set(\density, a[0]) },
			"trigger", { o.src.set(\t_trig, 1) },
			"doppler", { o.doppler = a[0]; ~updateObj.(o) },
			"remove", { ~removeObj.(id, a[0] ? 2) },
			{ "unbekannter Befehl %".format(cmd).warn }
		);
	};
};

// ---------------------------------------------------------------- Szenen
~scenes = ();
(~engineDir +/+ "../scenes/*.scd").pathMatch.do { |p| p.load };

~currentScene = nil;
~loadScene = { |name, fade = 3|
	var sc = ~scenes[name];
	if(sc.isNil) { "unbekannte Szene %".format(name).warn } {
		~objects.keys.copy.do { |id| if(~objects[id].kind != \mic) { ~removeObj.(id, fade) } };
		sc.(fade);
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
		"scene", { if(p[1] == "load") { ~loadScene.(a[0].asSymbol, a[1] ? 3) } },
		"room", { if(p[1] == "preset") { ~setRoom.(a[0].asSymbol) } },
		"obj", { ~objCmd.(p[1].asSymbol, p[2], a) },
		"mic", {
			if(p[2] == "on") {   // /mic/<n>/on <Eingang> ; -1 = Test-Stimme
				if(a[0] < 0) {
					~addObj.(~micId.(p[1]), \src_voice, 0 @ -3, 0, nil, 0.5, \mic)
				} {
					~addObj.(~micId.(p[1]), \src_mic, 0 @ -3, 0, [ch: a[0]], 0.5, \mic)
				}
			} { ~objCmd.(~micId.(p[1]), p[2], a) }
		},
		"status", {
			addr.sendMsg("/status/reply", ~currentScene ? \none, ~objects.size, s.peakCPU, s.avgCPU)
		}
	);
};
thisProcess.addOSCRecvFunc(~oscFunc);
~rev = Synth(\fdn, [in: ~revBus, out: ~atmosBus], ~gRev);
~align = Synth(\align, [in: ~atmosBus], ~gRev, \addToTail);
~master = Synth(\master, nil, ~gRev, \addToTail);
"Engine bereit – OSC auf Port %".format(NetAddr.langPort).postln;
};
)
