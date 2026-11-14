// VST3-Teil von fx.scd – wird nur geladen, wenn die Klasse VSTPlugin vorhanden ist.
(
// Objekt-Effekt: verarbeitet den Objekt-Bus an Ort und Stelle (mono-Quellen werden vorher verdoppelt)
SynthDef(\fxVst, { |bus, bypass = 0, mix = 1, mono = 0, gate = 1|
	var dry = In.ar(bus, 2), env = EnvGen.kr(Env.asr(0.08, 1, 0.08), gate, doneAction: 2), wet;
	dry = [dry[0], Select.ar(mono, [dry[1], dry[0]])];
	wet = VSTPlugin.ar(dry, 2, bypass * 2, id: \vst);
	ReplaceOut.ar(bus, XFade2.ar(dry, wet, (mix.lag(0.1) * env * 2) - 1));
}).add;
// Hall-Plugin: bekommt die Hall-Summe, Ausgang links/rechts auf die Hall-Lautsprecher der jeweiligen Seite
SynthDef(\fxRoomVst, { |in, out, bypass = 0, mix = 1, gate = 1|
	var src = In.ar(in, 1), env = EnvGen.kr(Env.asr(0.3, 1, 0.3), gate, doneAction: 2);
	var wet = VSTPlugin.ar(src ! 2, 2, bypass * 2, id: \vst) * mix.lag(0.1) * env * (1 - bypass);
	var nl = ~revSpk.count { |i| ~spkPos[i].x <= 0 }.max(1), nr = ~revSpk.count { |i| ~spkPos[i].x >= 0 }.max(1);
	~revSpk.do { |i|
		var x = ~spkPos[i].x;
		Out.ar(out + i, (if(x <= 0) { wet[0] / nl.sqrt } { 0 }) + (if(x >= 0) { wet[1] / nr.sqrt } { 0 }));
	};
}).add;

~fxScan = { |force = false|
	fork {
		if(force) { VSTPlugin.clear(s) };
		VSTPlugin.search(s, verbose: false, action: {
			~plugins = VSTPlugin.pluginList(s, true).select { |d| d.synth.not }.collect { |d|
				(key: d.key, name: d.name, vendor: d.vendor, category: d.category, editor: d.editor)
			};
			"VST: % Effekt-Plugins gefunden".format(~plugins.size).postln;
			~pluginsDirty = true;
		});
	};
};

~fxRefresh = { |f| f[\ctl].getn(0, -1, { |v| f[\vals] = v.asArray; ~fxDirty = true }) };

~fxAdd = { |o, key, fid, mix = 1, bypass = 0, preset|
	var room = o[\isRoom] == true, f;
	if(fid.isNil) { ~fxCount = ~fxCount + 1; fid = ("f" ++ ~fxCount).asSymbol;
		while { ~fxFind.(o, fid).notNil } { ~fxCount = ~fxCount + 1; fid = ("f" ++ ~fxCount).asSymbol } };
	f = (fid: fid, key: key.asString, mix: mix, bypass: bypass, ready: false);
	if(room) {
		f[\synth] = Synth(\fxRoomVst, [in: ~revBus, out: ~atmosBus, mix: mix, bypass: bypass], ~gRoomFx, \addToTail);
	} {
		o[\fxGrp] = o[\fxGrp] ?? { Group(~gFx) };
		f[\synth] = Synth(\fxVst, [bus: o.bus, mix: mix, bypass: bypass, mono: if(o.stereo > 0) { 0 } { 1 }], o[\fxGrp], \addToTail);
	};
	o[\fx] = ~fxList.(o) ++ [f];
	if(room.not and: { o[\isAg] != true }) { ~updateObj.(o); ~agRefresh.() };   // ab jetzt zweikanalig verräumlichen
	f[\ctl] = VSTPluginController(f[\synth], \vst, SynthDescLib.global[if(room) { \fxRoomVst } { \fxVst }].def);
	f[\ctl].open(f[\key], editor: true, verbose: false, action: { |ctl, ok|
		if(ok) {
			f[\ready] = true; f[\name] = ctl.info.name; f[\hasEditor] = ctl.info.editor;
			f[\names] = ctl.info.parameters.collect { |p| p[\name].asString };
			f[\vals] = 0 ! f[\names].size;
			ctl.parameterAutomated = { |i, v| if(i < f[\vals].size) { f[\vals][i] = v }; f[\dirty] = true; ~fxDirty = true };
			if(preset.notNil and: { File.exists(preset) }) { ctl.readProgram(preset, { ~fxRefresh.(f) }) } { ~fxRefresh.(f) };
			"Effekt % auf %: %".format(fid, o[\id], f[\name]).postln;
		} { f[\failed] = true; "Plugin % ließ sich nicht öffnen".format(key).warn };
		~fxDirty = true;
	});
	~fxDirty = true;
	f
};

~fxRemove = { |o, fid|
	var f = ~fxFind.(o, fid);
	if(f.notNil) {
		o[\fx] = ~fxList.(o).reject { |x| x === f };
		try { f[\ctl].close };
		f[\synth].set(\gate, 0);
		if(o[\isRoom] != true and: { o[\isAg] != true }) { ~updateObj.(o); ~agRefresh.() };
		~fxDirty = true;
	};
};

~fxParam = { |o, fid, idx, val, quiet = false|
	var f = ~fxFind.(o, fid);
	if(f.notNil and: { f[\ready] == true } and: { idx < f[\vals].size }) {
		if(quiet.not or: { (f[\vals][idx] - val).abs > 1e-4 }) {
			f[\ctl].set(idx, val); f[\vals][idx] = val; f[\dirty] = true; ~fxDirty = true;
		};
	};
};

~fxRestore = { |o, d|   // aus Szenen-Datei / Sicherung
	~fxAdd.(o, d["key"], d["fid"].asSymbol, (d["mix"] ? 1).asFloat, (d["bypass"] ? 0).asFloat, d["preset"]);
};

// a = [Befehl, fid/Plugin, Werte …]
~fxCmd = { |o, a|
	var cmd = a[0].asString, fid = a[1] !? { |x| x.asSymbol }, f = ~fxFind.(o, fid);
	switch(cmd,
		"add", { ~fxAdd.(o, a[1].asString) },
		"remove", { ~fxRemove.(o, fid) },
		"bypass", { f !? { f[\bypass] = a[2].clip(0, 1); f[\synth].set(\bypass, f[\bypass]); ~fxDirty = true } },
		"mix", { f !? { f[\mix] = a[2].clip(0, 1); f[\synth].set(\mix, f[\mix]); ~fxDirty = true } },
		"param", { ~fxParam.(o, fid, a[2].asInteger, a[3].clip(0, 1)) },
		"editor", { f !? { if(f[\ready] == true) { f[\ctl].editor(a[2] > 0) } } },
		"refresh", { f !? { if(f[\ready] == true) { ~fxRefresh.(f) } } },
		"up", {   // in der Kette eins nach vorn
			var l = ~fxList.(o), i = l.indexOf(f);
			if(i.notNil and: { i > 0 } and: { o[\isRoom] != true }) {
				f[\synth].moveBefore(l[i - 1][\synth]); o[\fx] = l.copy.swap(i, i - 1); ~fxDirty = true };
		},
		{ "unbekannter Effekt-Befehl %".format(cmd).warn }
	);
};
)
