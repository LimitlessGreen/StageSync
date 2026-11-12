// =====================================================================
// Dampflok – Prinzip wie im Zugsimulator: Zustand (Regler, Füllung, Tempo) steuert
// Einzelschichten; Auspuffschläge sitzen exakt auf der Radumdrehung (4 Schläge/Umdr.).
// Echte Aufnahmen: WAVs nach samples/loco/chuff/ legen (je ein Schlag, mono) → werden
// automatisch statt der synthetischen Schläge benutzt (Regler "Sample-Anteil").
// Geladen von live.scd (nach engine.scd).
// =====================================================================
(
~loco = (
	wheelD: 1.75,          // Treibraddurchmesser (m), Schnellzuglok um 1870
	railLen: 9.0,          // Schienenlänge (m) → Schienenstöße
	mass: 1.0, vmax: 25,   // m/s (≈ 90 km/h)
	trackLen: 700,         // Strecke läuft von x = -trackLen .. +trackLen
);
~locoAxles = [0, 2.3, 4.6, 7.8, 10.0, 14, 19.5, 25.5, 31, 37, 42.5];   // Lok, Tender, 3 Wagen
~locoAxleAmp = [1, 1, 0.9, 0.7, 0.7, 0.5, 0.5, 0.45, 0.45, 0.4, 0.4];

SynthDef(\src_loco, { |out, speed = 0, reg = 0, cutoff = 0.6, brake = 0, cocks = 0, safety = 0,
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
}).add;

// ------------------------------------------------ Samples (optional)
~locoBufs = [];
~locoLoadSamples = {
	var files = (~engineDir +/+ "../samples/loco/chuff/*.wav").pathMatch.keep(8);
	~locoBufs.do(_.free);
	~locoBufs = files.collect { |p| Buffer.readChannel(s, p, channels: [0]) };
	"Lok-Samples: % Schläge geladen".format(files.size).postln;
};

// ------------------------------------------------ Zustand + Physik (30 Hz)
~locoDefaults = { (speed: 0, target: 0, reg: 0, cutoff: 0.6, brake: 0, cocks: 0, safety: 0, injector: 0,
	physics: 1, track: 0, dir: 1, trackY: nil, sampleMix: 1, whistle: 0) };

~locoStep = { |o, dt|
	var lc = o.loco, a, v = lc.speed;
	if(lc.physics > 0) {
		// Zugkraft fällt mit Tempo, Widerstand + Bremse
		a = (0.8 * lc.reg * (0.35 + (0.65 * lc.cutoff)) * (1 - (v / ~loco.vmax)).max(0))
			- 0.015 - (0.0004 * v.squared) - (1.2 * lc.brake);
		v = (v + (a * dt)).max(0);
	} {
		v = v + ((lc.target - v).clip(-1.5 * dt, 1.5 * dt));   // manuell: sanft auf Sollwert
	};
	lc.speed = v;
	if(lc.track > 0) {
		var x = o.pos.x + (v * lc.dir * dt);
		if(x.abs > ~loco.trackLen) { x = ~loco.trackLen.neg * lc.dir };   // Strecke von vorn
		o.pos = x @ (lc.trackY ? o.pos.y);
		~updateObj.(o);
	};
	o.src.set(\speed, v, \reg, lc.reg, \cutoff, lc.cutoff, \brake, lc.brake, \cocks, lc.cocks,
		\safety, lc.safety, \injector, lc.injector, \sampleMix, lc.sampleMix);
};

~locoTask.stop;
~locoTask = Routine {
	var dt = 1 / 30;
	loop {
		~objects.do { |o|
			if(o.srcDef == \src_loco) {
				if(o.loco.isNil) {
					o.loco = ~locoDefaults.();
					o.loco.trackY = o.pos.y;
					if(~locoBufs.size > 0) { o.src.set(\bufs, ~locoBufs.collect(_.bufnum).extend(8, ~locoBufs[0].bufnum), \nbufs, ~locoBufs.size) };
				};
				~locoStep.(o, dt);
			};
		};
		dt.wait;
	}
}.play(SystemClock);

// /obj/<id>/loco <param> <wert>   param: reg cutoff brake cocks safety injector physics track dir target sampleMix
// /obj/<id>/whistle 1|0  (halten)
// nach ~engineInit aufrufen (engineInit definiert ~objCmd neu)
~locoInstall = {
~objCmdBase = ~objCmd;
~objCmd = { |id, cmd, a|
	var o = ~objects[id];
	case
	{ o.notNil and: { o.loco.notNil } and: { cmd == "loco" } } {
		var k = a[0].asSymbol, val = a[1];
		o.loco[k] = val;
		if(k == \track and: { val > 0 }) { o.loco.trackY = o.pos.y };
		if(k == \physics and: { val > 0 }) { o.loco.target = o.loco.speed };
		if(k == \target and: { o.loco.physics > 0 }) { o.loco.physics = 0 };
	}
	{ o.notNil and: { o.loco.notNil } and: { cmd == "pos" or: { cmd == "move" } } } { o.loco.trackY = a[1]; ~objCmdBase.(id, cmd, a) }
	{ o.notNil and: { cmd == "whistle" } } { o.loco !? { o.loco.whistle = a[0] }; o.src.set(\whistle, a[0]) }
	{ true } { ~objCmdBase.(id, cmd, a) };
};
};

// Zustand ans Pult (wird in live.scd im State-Takt aufgerufen)
~locoState = {
	~objects.do { |o|
		var lc = o.loco;
		if(lc.notNil) {
			~toUi.("/state/loco", o.id, lc.speed.round(0.01), lc.reg, lc.cutoff, lc.brake, lc.cocks, lc.safety,
				lc.injector, lc.physics, lc.track, lc.dir, lc.target, lc.sampleMix, ~locoBufs.size);
		}
	}
};
)
