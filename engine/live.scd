// =====================================================================
// Live-Betrieb mit Steuerpult (ui/index.html über tools/bridge.py)
// Ausgänge 1..n = Lautsprecher (config/layout.json), 23/24 = Kopfhörer-Vorschau (Abhörposition wählbar)
// Start: ./start.sh   (oder: sclang engine/live.scd)
// =====================================================================
(
// Zweitinstanz zum Testen: SC80_SCSYNTH_PORT (Server), SC80_OSC_PORT (zusätzlicher OSC-Eingang), SC80_STATE_DIR
"SC80_SCSYNTH_PORT".getenv !? { |p| s = Server(\sc80test, NetAddr("127.0.0.1", p.asInteger)); Server.default = s };
"SC80_OSC_PORT".getenv !? { |p| thisProcess.openUDPPort(p.asInteger) };
s.options.numOutputBusChannels = 24;
s.options.numInputBusChannels = 12;
s.options.sampleRate = 48000;
s.options.blockSize = 64;
s.options.protocol = \tcp;
s.options.memSize = 2 ** 19;   // 512 MB: Laufzeit-Speicher je Objekt ~2 MB
s.waitForBoot {
	"engine.scd".loadRelative;
	"loco.scd".loadRelative;
	"bigben.scd".loadRelative;
	s.sync;

	// ------------------------------------------------ Kopfhörer-Vorschau
	// Jeder Lautsprecher wird von der Abhörposition aus "gehört": Laufzeit, Pegel 1/r,
	// Richtung als Pegel-/Laufzeitdifferenz zwischen den Ohren, hinten leicht dumpfer.
	SynthDef(\monitor, { |gain = 0.5, on = 1|
		var sig = In.ar(0, ~nSpk);
		var d = NamedControl.kr(\d, 0 ! ~nSpk, 0.3), a = NamedControl.kr(\a, 0 ! ~nSpk, 0.3);
		var gl = NamedControl.kr(\gl, 0 ! ~nSpk, 0.3), gr = NamedControl.kr(\gr, 0 ! ~nSpk, 0.3);
		var dl = NamedControl.kr(\dl, 0 ! ~nSpk, 0.3), dr = NamedControl.kr(\dr, 0 ! ~nSpk, 0.3);
		var lp = NamedControl.kr(\lp, 20000 ! ~nSpk, 0.3);
		var l = 0, r = 0;
		SendPeakRMS.kr(sig, 10, 3, '/meters');
		~nSpk.do { |i|
			var x = LPF.ar(DelayC.ar(sig[i], 0.25, d[i]) * a[i], lp[i]);
			l = l + (DelayC.ar(x, 0.002, dl[i]) * gl[i]);
			r = r + (DelayC.ar(x, 0.002, dr[i]) * gr[i]);
		};
		Out.ar(~cfg.monitorOut, [l, r] * gain.lag(0.2) * on.lag(0.1));
	}).add;
	s.sync;

	~engineInit.();
	s.sync;
	(~engineDir +/+ "show.scd").load;

	~monPos = 0 @ 15;
	~setMonitor = { |pos|
		var d, a, gl, gr, dl, dr, lp;
		~monPos = pos;
		#d, a, gl, gr, dl, dr, lp = ~spkPos.collect { |sp|
			var v = sp - pos, r = max(v.rho, 1);
			var az = atan2(v.x, v.y.neg);          // 0 = Richtung Bühne, + = rechts
			var p = sin(az);
			[r / ~cfg.c, (8 / r).min(1.5),
			 ((1 - p) / 2).sqrt, ((1 + p) / 2).sqrt,
			 p.max(0) * 0.0006, p.neg.max(0) * 0.0006,
			 if(cos(az) < 0) { 20000 - (cos(az).neg * 14000) } { 20000 }]
		}.flop;
		d = d - d.minItem;
		~mon.set(\d, d, \a, a, \gl, gl, \gr, gr, \dl, dl, \dr, dr, \lp, lp);
	};
	~locoInstall.();
	~locoLoadSamples.();
	~bigbenInstall.();
	~mon = Synth(\monitor, nil, ~gRev, \addToTail);
	~setMonitor.(~monPos);

	// ------------------------------------------------ Zustand fürs Pult
	~setRoom.(\open);
	~masterDb = 0; ~monDb = -6; ~mon.set(\gain, ~monDb.dbamp);
	~uiClients = Set.new;
	~synthSources = [
		[\src_loco, "Dampflok (Simulation)"], [\src_bigben, "Big Ben"], [\src_engine, "Dampfmaschine (synth.)"], [\src_waves, "Wellen (synth.)"],
		[\src_gulls, "Möwen (synth.)"], [\src_bell, "Schiffsglocke (synth.)"], [\src_whistle, "Dampfpfeife (synth.)"]
	];
	// [Quelle, Name, Modus] – erst die importierten Aufnahmen, dann die synthetischen Platzhalter
	~sources = {
		~lib.values.asArray.sort { |a, b| a.label <= b.label }.collect { |e| ["lib:" ++ e.id, e.label, e.smode] }
		++ ~synthSources.collect { |x| x ++ [\synth] }
	};
	~triggerable = (src_bell: 1, src_whistle: 1, src_bigben: 1);
	~canTrigger = { |o| if((~triggerable[o.srcDef] ? 0) > 0 or: { [\oneshot, \scatter].includes(o.smode) }) { 1 } { 0 } };

	~toUi = { |...msg| ~uiClients.do { |c| c.sendMsg(*msg) } };
	~sendSetup = { |c|
		c.sendMsg("/setup/speakers", *~speakers.collect { |sp| [sp[0], sp[1], sp[2], sp[3]] }.flatten);
		c.sendMsg("/setup/sources", *~sources.().flatten);
		c.sendMsg("/setup/scenes", *~sceneNames.());
		c.sendMsg("/setup/seqs", *~seqNames.());
		c.sendMsg("/setup/rooms", *~rooms.keys.asArray.sort);
		c.sendMsg("/setup/inputs", s.options.numInputBusChannels, ~fxAvailable.binaryValue);
		c.sendMsg("/setup/plugins", ~toJson.(~plugins));
	};
	~stateTask = Routine {
		loop {
			if(~uiClients.size > 0) {
				var objs = ~objects.values.asArray.sort { |a, b| a.id <= b.id };
				~toUi.("/state/objs", *objs.collect { |o|
					[o.id, o.srcDef, o.kind, o.pos.x.round(0.01), o.pos.y.round(0.01), o.gainDb,
					 o.density, o.mute.binaryValue, ~canTrigger.(o),
					 o.width, o.rev, o.lpf, o.hpf, o.pitch, o.lfe, o.smode, o.doppler]
				}.flatten);
				~toUi.("/state/spk", *(~spkTrimDb ++ ~spkMute.collect(_.binaryValue) ++ ~spkTest));
				~toUi.("/state/meta", ~currentScene ? \none, ~currentRoom, ~masterDb, ~monDb,
					~monPos.x, ~monPos.y, s.avgCPU.round(0.1));
				~locoState.(); ~bigbenState.(); ~showState.();
				~toUi.("/state/tl", ~tl[\t].round(0.01), ~tl[\len], ~tl[\playing].binaryValue);
				if(~graphDirty) { ~graphDirty = false; ~toUi.("/graph/state", ~toJson.(~graphDoc ?? { ~graphEmpty.() }), ~graphTag) };
				if(~fxDirty) { ~fxDirty = false; ~toUi.("/state/fx", ~toJson.(~fxState.())) };
				if(~roomDirty == true) { ~roomDirty = false; ~toUi.("/state/room", ~toJson.((name: ~currentRoom, p: ~roomCur))) };
				if(~pluginsDirty) { ~pluginsDirty = false; ~toUi.("/setup/plugins", ~toJson.(~plugins)) };
			};
			0.1.wait;
		}
	}.play(SystemClock);

	OSCdef(\meters, { |msg| ~toUi.("/meters", *msg[3..].clump(2).collect(_[0])) }, '/meters');

	~onLibChange = { ~uiClients.do { |c| ~sendSetup.(c) } };
	~onLayout = { ~setMonitor.(~monPos); ~onLibChange.() };
	~onSceneList = ~onLibChange;

	~newId = { |src|
		var base = src.asString.replace("src_", "").replace("lib:", "").replace("in:", "eingang").replace("+", "_").replace("ki_", ""), n = 1;
		if(base.last.isDecDigit) { base = base ++ "_" };
		while { ~objects[(base ++ n).asSymbol].notNil } { n = n + 1 };
		(base ++ n).asSymbol
	};

	thisProcess.removeOSCRecvFunc(~liveFunc);
	~liveFunc = { |msg, time, addr|
		var p = msg[0].asString.split($/).reject(_.isEmpty), a = msg[1..];
		switch(p[0],
			"ui", { if(p[1] == "hello") {
				var c = NetAddr(addr.ip, a[0].asInteger);
				if(~uiClients.any { |x| x == c }.not) { ~uiClients.add(c); "Pult verbunden: %".format(c).postln;
					~graphDirty = true; ~fxDirty = true; ~roomDirty = true };
				~sendSetup.(c);
			};
			if(p[1] == "sync") { ~graphDirty = true; ~fxDirty = true; ~roomDirty = true } },
			"add", {   // /add <src> x y gainDb
				var src = a[0].asSymbol, id = ~newId.(src);
				~addObj.(id, src, a[1] @ a[2], a[3] ? 0, [density: 0.5], 1);
			},
			"master", { if(p[1] == "gain") { ~masterDb = a[0]; ~master.set(\gain, a[0].dbamp) } },
			"monitor", { switch(p[1],
				"pos", { ~setMonitor.(a[0] @ a[1]) },
				"gain", { ~monDb = a[0]; ~mon.set(\gain, a[0].dbamp) })
			},
			"cue", { if(p[1] == "add") {   // /cue/add <id> <src> x y gainDb fadeIn breite – Audio-Cue des Showrunners (tools/cues.py)
				var id = a[0].asSymbol, o = ~addObj.(id, a[1].asSymbol, a[2] @ a[3], a[4] ? 0, [density: 0.5, width: a[6] ? 0], a[5] ? 0.05);
				if(o.notNil) {
					if(o.smode == \oneshot) {   // Einzelton: einmal ganz durchspielen, ohne Zufall in Pegel und Tonhöhe
						var b = o.lib.bufs[0];
						Synth(\smp_shot, [out: o.bus, bufL: b[0], bufR: b[1], rate: 1, amp: o.lib.amp, pan: 0], o.src);
					};
					if(o.lib.isNil and: { (~triggerable[o.srcDef] ? 0) > 0 }) { SystemClock.sched(0.15, { o.src.set(\t_trig, 1); nil }) };
				};
			} },
			"panic", {   // /panic <fadeSec> [mikrosBehalten 0/1]
				~objects.keys.copy.do { |id| if((a[1] ? 0) <= 0 or: { ~objects[id].kind != \mic }) { ~removeObj.(id, a[0] ? 2) } }; ~currentScene = nil;
				~graphSet.(~graphEmpty.());
				~spkTest = 0 ! ~nSpk; ~spkApply.();
			},
		);
	};
	thisProcess.addOSCRecvFunc(~liveFunc);
	~showStart.();
	~graphTask.reset.play(SystemClock);
	~fxScan.(false);
	"LIVE bereit – Pult: http://localhost:8080".postln;
};
)
