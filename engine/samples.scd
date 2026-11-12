// =====================================================================
// Klangbibliothek: importierte Aufnahmen (samples/lib/index.json, erzeugt von tools/soundlib.py)
// Quelle im Objekt: 'lib:<id>'.  Modi:
//   loop    – nahtlose Schleife (Atmo), zufälliger Einstieg
//   textur  – Granular-Teppich aus der Datei (endlos, wiederholt sich nicht), Dichte = Körnung
//   scatter – Einzelereignisse aus einem Pool, zufällig gestreut (Dichte = Häufigkeit), verteilt über die Breite
//   oneshot – Einzelereignis auf Auslösen
// Geladen von engine.scd.
// =====================================================================
(
SynthDef(\smp_loop, { |out, bufL, bufR, rate = 1, amp = 1|
	var r = rate.lag(0.5);
	var start = Rand(0, 1) * BufFrames.ir(bufL);
	var drift = LFNoise2.kr(0.07).range(-1.5, 1.5).dbamp;   // langsames Atmen gegen statische Schleifen
	Out.ar(out, [PlayBuf.ar(1, bufL, BufRateScale.kr(bufL) * r, 1, start, 1),
		PlayBuf.ar(1, bufR, BufRateScale.kr(bufR) * r, 1, start, 1)] * amp * drift);
}).add;

SynthDef(\smp_grain, { |out, bufL, bufR, rate = 1, amp = 1, density = 0.5|
	var n = density.lag(1).linlin(0, 1, 3, 14), gdur = 1.6;
	var sig = [bufL, bufR].collect { |b|
		var t = Dust.kr(n);
		GrainBuf.ar(1, t, gdur * TRand.kr(0.7, 1.3, t), b, BufRateScale.kr(b) * rate.lag(0.5) * TRand.kr(0.97, 1.03, t),
			TRand.kr(0.03, 0.85, t), 4)
	};
	Out.ar(out, sig * amp * (2 / (n * gdur)).sqrt);
}).add;

SynthDef(\smp_shot, { |out, bufL, bufR, rate = 1, amp = 1, pan = 0|
	var dur = BufDur.kr(bufL) / rate;
	var env = EnvGen.kr(Env.linen(0.004, (dur - 0.05).max(0.01), 0.04), doneAction: 2);
	var sig = Balance2.ar(PlayBuf.ar(1, bufL, BufRateScale.kr(bufL) * rate), PlayBuf.ar(1, bufR, BufRateScale.kr(bufR) * rate), pan);
	Out.ar(out, sig * env * amp);
}).add;

~libDir = ~engineDir +/+ "../samples/lib";
~lib = IdentityDictionary.new;
~onLibChange = nil; ~onSceneList = nil;

~libEntry = { |src|
	var str = src.asString;
	if(str.beginsWith("lib:")) { ~lib[str.drop(4).asSymbol] } { nil }
};

// in einer Routine aufrufen (s.sync)
~libLoad = {
	var path = ~libDir +/+ "index.json", j, seen = Set.new;
	if(File.exists(path)) {
		j = File.readAllString(path).parseJSON;
		(j["sounds"] ? ()).keysValuesDo { |id, d|
			var key = id.asSymbol;
			var sig = d["files"].join("|") ++ d["mode"] ++ d["gain_db"] ++ d["stamp"];
			seen.add(key);
			if(~lib[key].isNil or: { ~lib[key].sig != sig }) {
				var st = d["channels"].asInteger > 1;
				var bufs = d["files"].collect { |f|
					var p = ~libDir +/+ f, l = Buffer.readChannel(s, p, channels: [0]);
					[l, if(st) { Buffer.readChannel(s, p, channels: [1]) } { l }]
				};
				~lib[key] !? { |old| old.bufs.flat.asSet.do(_.free) };
				~lib[key] = (id: key, label: d["name"], smode: d["mode"].asSymbol, stereo: st, bufs: bufs,
					amp: (d["gain_db"] ? "0").asFloat.dbamp, sig: sig);
			};
		};
	};
	~lib.keys.copy.do { |k| if(seen.includes(k).not) { ~lib[k].bufs.flat.asSet.do(_.free); ~lib.removeAt(k) } };
	s.sync;
	"Bibliothek: % Klänge".format(~lib.size).postln;
	~onLibChange.();
};

// Einzelereignis in den Objekt-Bus; spread = zufällige Lage innerhalb der Breite, vary = Zufall Pegel/Tonhöhe
~smpShot = { |o, spread = 1, vary = 1|
	var ent = o.lib, b = ent.bufs.choose;
	if(ent.bufs.size > 1) { while { b === o.lastBuf } { b = ent.bufs.choose } };
	o.lastBuf = b;
	Synth(\smp_shot, [out: o.bus, bufL: b[0], bufR: b[1],
		rate: o.pitch * exprand(0.95, 1.05),
		amp: ent.amp * if(vary > 0) { rrand(-7.0, 0).dbamp } { 1 },
		pan: rrand(-1.0, 1.0) * spread], o.src);
};

~smpStart = { |o, ent|
	var grp = Group(~gSrc), b = ent.bufs.choose;
	o.lib = ent; o.smode = ent.smode;
	o.stereo = if(ent.smode == \loop) { ent.stereo.binaryValue } { 1 };
	switch(ent.smode,
		\loop, { Synth(\smp_loop, [out: o.bus, bufL: b[0], bufR: b[1], amp: ent.amp], grp) },
		\textur, { Synth(\smp_grain, [out: o.bus, bufL: b[0], bufR: b[1], amp: ent.amp, density: o.density], grp) },
		\scatter, {
			o.task = Routine {
				rrand(0.1, 1.5).wait;
				loop {
					var perSec = o.density.clip(0, 1).linexp(0, 1, 0.02, 3);
					if(o.density > 0.005) { ~smpShot.(o, 1, 1) };
					(perSec.reciprocal * rrand(0.001, 1.0).log.neg.clip(0.15, 3)).wait;   // unregelmäßig (Poisson-artig)
				}
			}.play(SystemClock);
		},
		\oneshot, { }
	);
	grp
};
)
