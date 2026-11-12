// =====================================================================
// Show-Betrieb: Abläufe (aufgezeichnete Steuerbewegungen), automatische Sicherung + Wiederherstellen,
// Mitschnitt, MIDI-Fader, Neustart. Geladen von live.scd nach ~engineInit.
// =====================================================================
(
~stateDir = "SC80_STATE_DIR".getenv ?? { ~engineDir +/+ "../state" }; ~seqDir = ~engineDir +/+ "../seq";
[~stateDir, ~seqDir].do { |d| File.mkdir(d) };
~isNum = { |x| "^-?[0-9]+\\.?[0-9]*(e-?[0-9]+)?$".matchRegexp(x.asString) };

// ---------------------------------------------------------------- Abläufe
// Aufnahme: alle eingehenden Objekt-/Raum-/Szenen-/Master-Befehle mit Zeitstempel → seq/<name>.json
~seqNames = { (~seqDir +/+ "*.json").pathMatch.collect { |p| p.basename.splitext[0].asSymbol }.sort };
~seqRec = nil; ~seqRun = IdentityDictionary.new;
thisProcess.removeOSCRecvFunc(~seqTap);
~seqTap = { |msg, time, addr|
	var a = msg[0].asString;
	if(~seqRec.notNil and: {["/obj/", "/room/", "/scene/load", "/master/", "/mic/", "/add", "/tl/"].any { |p| a.beginsWith(p) } }) {
		~seqRec.steps.add([Main.elapsedTime, msg]);
	};
};
thisProcess.addOSCRecvFunc(~seqTap);
~seqStartRec = { |name| ~seqRec = (nm: name, steps: List.new); "Ablauf-Aufnahme: %".format(name).postln };
~seqStopRec = {
	var r = ~seqRec, t1;
	~seqRec = nil;
	if(r.notNil and: { r.steps.size > 0 }) {
		t1 = r.steps[0][0];
		File.use(~seqDir +/+ r.nm.asString ++ ".json", "w", { |f|
			f.write(~toJson.((steps: r.steps.collect { |st| (t: st[0] - t1, m: st[1].asArray) }.asArray)))
		});
		"Ablauf gespeichert: % (% Schritte, % s)".format(r.nm, r.steps.size, (r.steps.last[0] - t1).round(0.1)).postln;
		~onSceneList.();
	};
};
~seqStop = { |name|
	if(name.isNil) { ~seqRun.do(_.stop); ~seqRun.clear } { ~seqRun.removeAt(name) !? { |r| r.stop } };
};
~seqPlay = { |name|
	var path = ~seqDir +/+ name.asString ++ ".json", j, me = NetAddr.localAddr;
	~seqStop.(name);
	if(File.exists(path).not) { "unbekannter Ablauf %".format(name).warn } {
		j = File.readAllString(path).parseJSON;
		~seqRun[name] = Routine {
			var last = 0;
			j["steps"].do { |st|
				var t = st["t"].asFloat, m = st["m"];
				(t - last).max(0).wait; last = t;
				me.sendMsg(*([m[0]] ++ m.drop(1).collect { |x| if(~isNum.(x)) { x.asFloat } { x.asString } }));
			};
			~seqRun.removeAt(name);
		}.play(SystemClock);
	};
};

// ---------------------------------------------------------------- Sicherung / Wiederherstellen
// alle 3 s (nur bei Änderung) → state/autosave.json. Lautsprecher-Trim/Stumm werden immer wiederhergestellt,
// Objekte/Szene/Master nur nach einem Neustart im laufenden Betrieb (SC80_RESTORE=1, setzt start.sh).
~autosaveFile = ~stateDir +/+ "autosave.json"; ~autosaveLast = "";
~autosave = {
	var d = ~sceneData.(true, ~stateDir +/+ "fx"), str;
	d[\scene] = ~currentScene; d[\master] = ~masterDb ? 0;
	d[\spk] = ~speakers.collect { |sp, i| (n: sp[0], trim: ~spkTrimDb[i], mute: ~spkMute[i]) };
	str = ~toJson.(d);
	if(str != ~autosaveLast) { File.use(~autosaveFile, "w", { |f| f.write(str) }); ~autosaveLast = str };
};
~restore = {
	var j;
	if(File.exists(~autosaveFile)) {
		try {
			j = File.readAllString(~autosaveFile).parseJSON;
			(j["spk"] ? []).do { |d|
				var i = ~speakers.detectIndex { |sp| sp[0] == d["n"].asSymbol };
				if(i.notNil) { ~spkTrimDb[i] = d["trim"].asFloat; ~spkMute[i] = d["mute"].asString == "true" };
			};
			~spkApply.();
			if("SC80_RESTORE".getenv == "1") {
				~masterDb = (j["master"] ? 0).asFloat; ~master.set(\gain, ~masterDb.dbamp);
				~applyScene.(j, 1.5);
				~currentScene = j["scene"] !? { |x| x.asSymbol };
				"Zustand wiederhergestellt: % Objekte".format(~objects.size).postln;
			};
		} { |e| "Sicherung nicht lesbar: %".format(e.errorString).warn };
	};
};
~autosaveTask.stop;
~autosaveTask = Routine { 4.wait; loop { ~autosave.(); 3.wait } };

// ---------------------------------------------------------------- Mitschnitt (alle Lautsprecherkanäle)
~recOn = false;
~recCmd = { |on|
	if(on > 0 and: { ~recOn.not }) {
		s.recHeaderFormat = "wav"; s.recSampleFormat = "int24";
		s.record(~engineDir +/+ "../renders/mitschnitt_" ++ Date.getDate.format("%Y%m%d_%H%M%S") ++ ".wav", 0, ~nSpk);
		~recOn = true;
	};
	if(on <= 0 and: { ~recOn }) { s.stopRecording; ~recOn = false };
};

// ---------------------------------------------------------------- Binaural-Mitschnitt (Kopfhörer-Vorschau, Stereo)
// Nimmt genau das auf, was im Kopfhörer zu hören ist (Abhörplatz 🎧, inkl. Vorhören-Pegel). Läuft unabhängig vom Mehrkanal-Mitschnitt.
~binRec = ~binRec ?? { Recorder(s) };
~binRecOn = false;
~binRecCmd = { |on|
	if(on > 0 and: { ~binRecOn.not }) {
		~binRec.recHeaderFormat = "wav"; ~binRec.recSampleFormat = "int24";
		~binRec.record(~engineDir +/+ "../renders/binaural_" ++ Date.getDate.format("%Y%m%d_%H%M%S") ++ ".wav", ~cfg.monitorOut, 2);
		~binRecOn = true;
	};
	if(on <= 0 and: { ~binRecOn }) { ~binRec.stopRecording; ~binRecOn = false };
};

// ---------------------------------------------------------------- MIDI-Fader (config/midi.json)
// {"master": 7, "objects": [1,2,3,4,5,6,7,8]}  – CC-Nummern; Objekt-Fader in alphabetischer Reihenfolge der Objekte
~midiInit = {
	var path = ~engineDir +/+ "../config/midi.json", j, objCC, masterCC;
	if(File.exists(path)) {
		try {
			j = File.readAllString(path).parseJSON;
			masterCC = (j["master"] ? -1).asInteger; objCC = (j["objects"] ? []).collect(_.asInteger);
			MIDIClient.init(verbose: false); MIDIIn.connectAll;
			MIDIdef.cc(\pult, { |val, num|
				var ids, k = objCC.indexOf(num);
				if(num == masterCC) {
					~masterDb = if(val == 0) { -90 } { val.linlin(1, 127, -50, 6).round(0.5) };
					~master.set(\gain, ~masterDb.dbamp);
				};
				if(k.notNil) {
					ids = ~objects.values.select { |o| o.kind != \mic }.collect(_.id).asArray.sort;
					if(k < ids.size) { ~objCmd.(ids[k], "gain", [if(val == 0) { -90 } { val.linlin(1, 127, -50, 10).round(0.5) }, 0.05]) };
				};
			});
			"MIDI: % Eingänge, Master CC %, Objekte CC %".format(MIDIClient.sources.size, masterCC, objCC).postln;
		} { |e| "MIDI nicht verfügbar: %".format(e.errorString).warn };
	};
};

// ---------------------------------------------------------------- Neustart / Überwachung
// start.sh startet die Engine neu, sobald sclang endet; der Zustand kommt aus der Sicherung zurück.
~engineRestart = { ~autosave.(); "Neustart …".postln; s.quit; SystemClock.sched(0.8, { 0.exit; nil }) };
~watchTask.stop;
~watchTask = Routine { 5.wait; loop { if(s.serverRunning.not) { "Server weg – Neustart".postln; 1.exit }; 1.wait } };

thisProcess.removeOSCRecvFunc(~showFunc);
~showFunc = { |msg, time, addr|
	var p = msg[0].asString.split($/).reject(_.isEmpty), a = msg[1..];
	switch(p[0],
		"seq", { switch(p[1],
			"rec", { if(a[0].asString == "stop") { ~seqStopRec.() } { ~seqStartRec.(a[0].asSymbol) } },   // /seq/rec <name> | stop
			"run", { ~seqPlay.(a[0].asSymbol) },
			"stop", { ~seqStop.(a[0] !? { |x| x.asSymbol }) },
			"delete", { File.delete(~seqDir +/+ a[0].asString ++ ".json"); ~onSceneList.() })
		},
		"rec", { if(a[0].asString == "bin") { ~binRecCmd.(if(p[1] == "start") { 1 } { 0 }) } { ~recCmd.(if(p[1] == "start") { 1 } { 0 }) } },   // /rec/start [bin]
		"engine", { if(p[1] == "restart") { ~engineRestart.() } }
	);
};
thisProcess.addOSCRecvFunc(~showFunc);

~showState = {
	~toUi.("/state/show", ~recOn.binaryValue + (2 * ~binRecOn.binaryValue),   // Bit 0 Mehrkanal, Bit 1 binaural
		 if(~seqRec.notNil) { ~seqRec.nm } { "" }, *~seqRun.keys.asArray);
};
~showStart = { ~restore.(); ~midiInit.(); ~autosaveTask.reset.play(SystemClock); ~watchTask.reset.play(SystemClock) };
)
