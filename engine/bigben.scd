// =====================================================================
// Big Ben – Westminster-Viertelschläge + Stundenschlag (Glocken seit 1859 → epochentreu 1872)
// Viertelglocken G#4 F#4 E4 B3, Große Glocke E3. Klang v3: Glockenmodell aus einer sauberen Aufnahme
// (tools/bigben_model.py → engine/bigben_model.scd + samples/bigben). Drei Klangarten:
//   sampler – Einzelschlag je Glocke aus der Aufnahme, mit vollem Ausklang (25–37 s); Schläge überlagern sich
//             wie bei der echten Glocke, nichts wird abgeschnitten
//   hybrid  – echter Hammerschlag (Aufnahme ohne Teiltöne, ~0.5 s) + Modalsynthese mit den gemessenen Teiltönen
//   synth   – nur Modalsynthese (gemessene Teiltöne, Schwebungspaare, Anschlag als Rauschimpuls)
// Geladen von live.scd (nach engine.scd). Steuerung:
//   /obj/<id>/bigben play <anlass> [stunde] [minute]   Anlässe siehe ~bbAnlaesse
//   /obj/<id>/bigben stop                 Läutwerk anhalten (Glocken klingen aus)
//   /obj/<id>/bigben damp                 anhalten und Glocken abdämpfen (~1 s)
//   /obj/<id>/bigben strike <glocke 0..4> [stärke]     einzelne Glocke von Hand
//   /obj/<id>/bigben muffle 0..1     /obj/<id>/bigben tempo 0.5..2
//   /obj/<id>/bigben mode sampler|hybrid|synth
//   /obj/<id>/bigben split 0|1            Glocken getrennt: jede der 5 Glocken wird eigenes Objekt (frei platzierbar)
//   /obj/<id>/bigben orbit 0|1 [radius m] [°/s]   getrennte Glocken kreisen um das Big-Ben-Objekt (Tempo < 0 = andersherum)
//   /obj/<id>/trigger                → letzten Anlass erneut läuten
// =====================================================================
(
~bb = (
	gain: [1, 1, 1, 1, 1],                                // Pegel je Glocke (Verhältnis stammt aus der Aufnahme)
	level: 1.0,                                           // Gesamtpegel aller Klangarten
	changes: [[0, 1, 2, 3], [2, 0, 1, 3], [2, 1, 0, 2], [0, 2, 1, 3], [3, 1, 0, 2]],   // Westminster-Folgen
	quarters: [nil, [0], [1, 2], [3, 4, 0], [1, 2, 3, 4]],
	// gemessene Abstände (s) nach jedem Schlag je Folge – das Schlagwerk läuft nicht gleichmäßig
	// (Folgen 1–4 aus Freesound 833107, Folge 0 gemittelt); letzter Wert = Pause bis zur nächsten Folge
	ioi: [[0.70, 0.68, 0.72, 1.40], [0.66, 0.88, 0.69, 1.50], [0.66, 0.61, 0.77, 1.19], [0.75, 0.67, 0.66, 1.43], [0.74, 0.59, 0.70, 1.40]],
	hourGap: 8.8,                                         // zusätzliche Pause vor dem ersten Stundenschlag (gemessen 10.2 s nach dem letzten Viertelschlag)
	hourBeat: 4.2,                                        // Abstand der Stundenschläge
);

// Ersatzmodell, falls bigben_model.scd fehlt: typische Teiltöne einer englischen Glocke [Hz, Amplitude, T60 s]
~bbModel = { |f, ring = 1|
	var r = [0.5, 1, 1.2, 1.5, 2, 2.5, 2.67, 3.0, 3.35, 4.0, 4.55, 5.15, 5.85, 6.6, 7.35, 8.2, 9.1, 10.05, 11.1, 12.3];
	var a = [0.55, 0.42, 0.75, 0.22, 1, 0.5, 0.35, 0.55, 0.25, 0.4, 0.22, 0.2, 0.15, 0.13, 0.1, 0.08, 0.07, 0.05, 0.04, 0.03];
	r.collect { |x, k| [x * f, a[k] * 0.06, (if(k == 0) { 16 } { 13 / x }) * ring] }
};
~bb.modes = [[415.30, 0.9], [369.99, 0.95], [329.63, 1.0], [246.94, 1.15], [164.81, 1.9]].collect { |x| ~bbModel.(*x) };
~bb.smpFiles = nil; ~bb.resFiles = nil; ~bb.resRms = 0.02 ! 5; ~bb.bufs = nil; ~bb.resBufs = nil;
~bbDir = thisProcess.nowExecutingPath.dirname;
if(File.exists(~bbDir +/+ "bigben_model.scd")) { (~bbDir +/+ "bigben_model.scd").load } { "Big Ben: bigben_model.scd fehlt → Ersatzmodell (tools/bigben_model.py ausführen)".postln };

// Dauerklinger: Modalsynthese aller fünf Glocken. Jeder Teilton ist ein Resonator; ein Einheitsimpuls ergibt
// genau die gemessene Amplitude. Weicher Schlag / Lederkappe = Tiefpass auf dem Impuls (Hammer bleibt länger am Metall).
// Die Teiltöne werden in 8 Gruppen um 0–4.6 ms versetzt angestoßen: sonst starten alle phasengleich (harter Klick,
// doppelte Pegelspitze) – bei der echten Glocke kommen sie nicht gleichzeitig am Ohr an.
SynthDef(\src_bigben, { |out, muffle = 0, t_trig = 0, clang = 1, damp = 1|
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
}).add;

// stumme Quelle der Glocken-Objekte (der Klang kommt über deren Bus von der Big-Ben-Quelle bzw. den Einzelschlägen)
SynthDef(\src_bbpart, { |out| Out.ar(out, Silent.ar(2)) }).add;

// Einzelschlag aus der Aufnahme (ganzer Ausklang) bzw. nur der Anschlag (Hybrid); endet von selbst.
// dbus: Steuerbus des Objekts, > 0 = abdämpfen
SynthDef(\bb_smp, { |out, buf, amp = 1, muffle = 0, dbus|
	var env = EnvGen.kr(Env.cutoff(1.0, 1, -3), 1 - (In.kr(dbus) > 0), doneAction: 2);
	var sig = PlayBuf.ar(1, buf, BufRateScale.ir(buf), doneAction: 2);
	sig = LPF.ar(sig, muffle.linexp(0, 1, 18000, 900));
	Out.ar(out, sig * env * amp * ~bb.level);
}).add;

~bbLoadSamples = {
	var s = Server.default, dir = ~bbDir +/+ "../samples/bigben";
	if(~bb.smpFiles.notNil and: { s.serverRunning } and: { File.exists(dir +/+ ~bb.smpFiles[4]) }) {
		(~bb.bufs ++ ~bb.resBufs).do(_.free);
		~bb.bufs = ~bb.smpFiles.collect { |f| Buffer.read(s, dir +/+ f) };
		~bb.resBufs = ~bb.resFiles.collect { |f| Buffer.read(s, dir +/+ f) };
		"Big Ben: Einzelschläge der 5 Glocken geladen".postln;
	};
};
~bbLoadSamples.();

// ------------------------------------------------ Anlässe
// [key, Name, braucht Stunde?, Minute?]
~bbAnlaesse = [
	[\jetzt,       "Jetzt (aktuelle Uhrzeit)", 0, 0],
	[\viertel,     "Viertel nach", 0, 0],
	[\halb,        "Halb", 0, 0],
	[\dreiviertel, "Dreiviertel", 0, 0],
	[\voll,        "Volle Stunde (mit Schlägen)", 1, 0],
	[\schlaege,    "Nur Stundenschläge", 1, 0],
	[\abreise,     "Foggs Abreise · 2. Okt. 1872, 20:45", 0, 0],
	[\ankunft,     "Rückkehr Reform Club · 21. Dez. 1872, 20:45", 0, 0],
	[\mittag,      "Mittag (12 Uhr)", 0, 0],
	[\mitternacht, "Mitternacht / Neujahr", 0, 0],
	[\uhr,         "Uhr läuft (Showzeit ab Stunde:Minute)", 1, 1],
	[\trauer,      "Totengeläut (gedämpft, Große Glocke)", 1, 0],
	[\einzel,      "Einzelschlag Große Glocke", 0, 0],
	[\probe,       "Glockenprobe (alle 5 einzeln)", 0, 0],
];

// Ziel einer Glocke: bei getrennten Glocken deren eigenes Objekt (falls noch vorhanden), sonst das Big-Ben-Objekt
~bbTarget = { |o, bell| var id = o.bigben.parts !? { |p| p[bell] }; (id !? { ~objects[id] }) ? o };
// Ausgänge der Synthese auf die Glocken-Busse legen (0 = Standard-Ausgang)
~bbRoute = { |o|
	5.do { |i| var t = ~bbTarget.(o, i); o.src.set(("o" ++ i).asSymbol, if(t === o) { 0 } { t.bus.index }) };
};
~bbSplit = { |o, on|
	var b = o.bigben;
	if(on and: { b.parts.isNil }) {
		b.parts = 5.collect { |i|
			var id = (o.id.asString ++ "_glocke" ++ (i + 1)).asSymbol;
			~addObj.(id, \src_bbpart, o.pos + ((i - 2) * 3 @ 0), o.gainDb, [], 0.1);
			id
		};
		SystemClock.sched(0.3, { ~bbRoute.(o); nil });
	};
	if(on.not and: { b.parts.notNil }) {
		var ps = b.parts; b.orbit.on = 0; b.orbitTask.stop; b.parts = nil; ~bbRoute.(o);
		ps.do { |id| ~removeObj.(id, 0.5) };
	};
};
// Kreisen: die fünf Glocken-Objekte laufen im Kreis um die Position des Big-Ben-Objekts (Mittelpunkt folgt ihm)
~bbOrbit = { |o, on, r, v|
	var b = o.bigben, ob = b.orbit;
	r !? { ob.r = r.clip(0.5, 100) }; v !? { ob.v = v.clip(-360, 360) };
	b.orbitTask.stop;
	if(on and: { b.parts.isNil }) { ~bbSplit.(o, true) };
	ob.on = (on and: { b.parts.notNil }).binaryValue;
	if(ob.on > 0) {
		b.orbitTask = Routine {
			var dt = 0.05;
			while { ~objects[o.id] === o and: { b.parts.notNil } and: { ob.on > 0 } } {
				ob.a = (ob.a + (ob.v * dt)) % 360;
				b.parts.do { |id, i|
					~objects[id] !? { |c| var a = (ob.a + (i * 72)).degrad;
						c.mover.stop; c.pos = o.pos + ((ob.r * sin(a)) @ (ob.r * cos(a).neg)); ~updateObj.(c) } };
				dt.wait;
			};
		}.play(SystemClock);
	};
};
~bbStrike = { |o, bell, vel = 1|
	var b = o.bigben, m = b.mode, v = vel * rrand(0.9, 1.0);
	var t = ~bbTarget.(o, bell);   // Glocken-Objekt (getrennt) oder das Big-Ben-Objekt selbst
	var smp = { |buf| Synth.before(t.spat ? t.src, \bb_smp, [out: t.bus, buf: buf, amp: v * ~bb.gain[bell], muffle: b.muffle, dbus: b.dbus]) };
	if(~objects[o.id] === o) {
		if(~bb.bufs.isNil) { m = \synth };
		if(m == \sampler) { smp.(~bb.bufs[bell]) } {
			o.src.set(("b" ++ bell).asSymbol, v);
			if(m == \hybrid) { smp.(~bb.resBufs[bell]) };
		};
		~toUi !? { ~toUi.("/bigben/strike", o.id, bell) };
	} { b.task.stop };
};
~bbSetMode = { |o, m|
	o.bigben.mode = if([\sampler, \hybrid, \synth].includes(m)) { m } { \sampler };
	o.src.set(\clang, if(o.bigben.mode == \hybrid) { 0 } { 1 });   // im Hybrid kommt der Anschlag aus der Aufnahme
};
// Läutwerk anhalten und alles Klingende in ~1 s abdämpfen
~bbDamp = { |o|
	var b = o.bigben;
	b.task.stop; b.running = 0;
	b.dbus.set(1); o.src.set(\damp, 0.03);
	SystemClock.sched(1.2, { b.dbus.set(0); if(~objects[o.id] === o) { o.src.set(\damp, 1, \muffle, b.muffle) }; nil });
};

// spielt Viertel q (1..4) und bei q == 4 h Stundenschläge; läuft in einer Routine (blockiert mit .wait)
~bbChime = { |o, q, h|
	var b = o.bigben;
	~bb.quarters[q].do { |c|
		~bb.changes[c].do { |bell, k|
			~bbStrike.(o, bell, [0.9, 0.85, 0.9, 1][k]);
			(~bb.ioi[c][k] / b.tempo).wait;
		};
	};
	if(h > 0) { ~bbHours.(o, h, ~bb.hourGap / b.tempo) };
};
~bbHours = { |o, h, pre = 0|
	pre.wait;
	h.do { ~bbStrike.(o, 4, 1); (~bb.hourBeat / o.bigben.tempo).wait };
};
~bbH12 = { |h| var x = h.asInteger % 12; if(x == 0) { 12 } { x } };

~bbPlay = { |o, anlass, h, m|
	var b = o.bigben;
	b.task.stop;
	b.anlass = anlass; b.h = h; b.m = m;
	b.task = Routine {
		b.running = 1;
		switch(anlass,
			\jetzt, { var d = Date.getDate, q = (d.minute / 15).floor.asInteger;
				if(q == 0) { ~bbChime.(o, 4, ~bbH12.(d.hour)) } { ~bbChime.(o, q, 0) } },
			\viertel, { ~bbChime.(o, 1, 0) },
			\halb, { ~bbChime.(o, 2, 0) },
			\dreiviertel, { ~bbChime.(o, 3, 0) },
			\abreise, { ~bbChime.(o, 3, 0) },
			\ankunft, { ~bbChime.(o, 3, 0) },
			\voll, { ~bbChime.(o, 4, ~bbH12.(h)) },
			\schlaege, { ~bbHours.(o, ~bbH12.(h)) },
			\mittag, { ~bbChime.(o, 4, 12) },
			\mitternacht, { ~bbChime.(o, 4, 12) },
			\einzel, { ~bbStrike.(o, 4, 1); 4.wait },
			\probe, { 5.do { |i| ~bbStrike.(o, i, 0.95); 3.wait } },
			\trauer, { var m0 = b.muffle, i = 0;   // Anzahl = Stunde (0 = bis Stopp), Abstand 15 s
				b.muffle = 1; o.src.set(\muffle, 1);
				while { h <= 0 or: { i < h } } { ~bbStrike.(o, 4, 0.9); i = i + 1; (15 / b.tempo).wait };
				b.muffle = m0; o.src.set(\muffle, m0) },
			\uhr, { // virtuelle Uhr ab h:m, läutet zu jeder Viertelstunde
				var t0 = Main.elapsedTime, start = (h * 3600) + (m * 60), last = nil;
				loop {
					var now = start + (Main.elapsedTime - t0), mins = (now / 60).floor.asInteger, q;
					b.clock = now;
					if(mins % 15 == 0 and: { mins != last } and: { (now % 60) < 2 }) {
						last = mins; q = ((mins % 60) / 15).asInteger;
						if(q == 0) { ~bbChime.(o, 4, ~bbH12.(mins div: 60)) } { ~bbChime.(o, q, 0) };
					};
					0.25.wait;
				}
			}
		);
		6.wait;   // Ausklingen
		b.running = 0;
	}.play(SystemClock);
};

~bbInit = { |o|
	o.bigben ?? {
		o.bigben = (anlass: \jetzt, h: 12, m: 0, muffle: 0, tempo: 1, running: 0, clock: 0, mode: \sampler, parts: nil, orbit: (on: 0, r: 8, v: 20, a: 0), dbus: Bus.control(Server.default, 1));
		o.bigben.dbus.set(0);
		~bbSetMode.(o, if(~bb.bufs.notNil) { \sampler } { \synth });
	};
	o.bigben
};

~bigbenState = {
	~objects.do { |o|
		if(o.srcDef == \src_bigben) {
			var b = ~bbInit.(o), c = b.clock.asInteger;
			~toUi.("/state/bigben", o.id, b.anlass, b.h, b.m, b.muffle, b.tempo, b.running,
				if(b.anlass == \uhr and: { b.running > 0 }) {
					"%:%:%".format(((c div: 3600) % 24).asString.padLeft(2, "0"),
						((c div: 60) % 60).asString.padLeft(2, "0"), (c % 60).asString.padLeft(2, "0")) } { "" }, b.mode,
					~bb.bufs.notNil.binaryValue, (b.parts.notNil).binaryValue, b.orbit.on, b.orbit.r, b.orbit.v);
		}
	}
};

// nach ~locoInstall aufrufen (verkettet ~objCmd)
~bigbenInstall = {
	~removeObjBB = ~removeObj;
	~removeObj = { |id, fade = 2|
		var o = ~objects[id];
		o !? { o.bigben !? { |b| b.parts !? { |ps| b.parts = nil; ps.do { |pid| ~removeObjBB.(pid, fade) } } } };
		~removeObjBB.(id, fade)
	};
	~objCmdBB = ~objCmd;
	~objCmd = { |id, cmd, a, msgPath|
		var o = ~objects[id];
		case
		{ o.notNil and: { o.srcDef == \src_bigben } and: { cmd == "bigben" } } {
			var b = ~bbInit.(o), k = a[0].asSymbol;
			switch(k,
				\play, { ~bbPlay.(o, a[1].asSymbol, (a[2] ? b.h).asInteger, (a[3] ? b.m).asInteger) },
				\stop, { b.task.stop; b.running = 0; o.src.set(\muffle, b.muffle) },
				\muffle, { b.muffle = a[1]; o.src.set(\muffle, a[1]) },
				\tempo, { b.tempo = a[1].clip(0.5, 2) },
				\mode, { ~bbSetMode.(o, a[1].asSymbol) },
				\split, { ~bbSplit.(o, a[1] > 0) },
				\orbit, { ~bbOrbit.(o, a[1] > 0, a[2], a[3]) },
					\damp, { ~bbDamp.(o) },
					\strike, { ~bbStrike.(o, a[1].asInteger.clip(0, 4), (a[2] ? 1).asFloat.clip(0.2, 1)) }
			);
		}
		{ o.notNil and: { o.srcDef == \src_bigben } and: { cmd == "trigger" } } {
			var b = ~bbInit.(o); ~bbPlay.(o, b.anlass, b.h, b.m)
		}
		{ true } { ~objCmdBB.(id, cmd, a, msgPath) };
	};
};
)
