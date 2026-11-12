// =====================================================================
// Audio-Graph: freies Ton-Routing im selben Graph-Dokument wie der Steuergraph.
// Anschlüsse mit dem Schlüssel "snd" sind Ton (Stereo-Bus), alle anderen Steuerwerte.
//
//   Objekt "obj:<id>"  Ausgang snd = Klang der Quelle (nach der Effektkette des Objekts, vor der Verräumlichung)
//                      Eingang snd = was verräumlicht wird. Unverbunden: die eigene Quelle (wie bisher).
//                      Verbunden: NUR die Summe der verbundenen Signale (Insert: Objekt → Effekt → dasselbe Objekt).
//   "room"             Eingang snd = zusätzlich in den eingebauten Raumhall schicken
//   "out"              Eingang snd = diffus auf die Hall-Lautsprecher (links/rechts verteilt), ohne Position
//   Knoten fxchain (VST3-Kette), verb (Hall), echo (Echo), filter (Filter/Pegel): Eingang snd → Ausgang snd
//
// Mehrere Verbindungen in einen Ton-Eingang werden addiert. Ein Ausgang darf in beliebig viele Eingänge gehen.
// Struktur ändert sich nur, wenn sich Ton-Knoten oder Ton-Verbindungen ändern; Regler laufen über ~gFuncs (30 Hz).
// Geladen von engine.scd (nach control.scd und fx.scd); ~agInit läuft in ~engineInit.
// =====================================================================
(
SynthDef(\agPatch, { |in, out, mono = 0, gate = 1|
	var env = EnvGen.kr(Env.asr(0.03, 1, 0.03), gate, doneAction: 2), sig = In.ar(in, 2);
	Out.ar(out, [sig[0], Select.ar(mono, [sig[1], sig[0]])] * env);
}).add;
SynthDef(\agPatchMono, { |in, out, mono = 0, gate = 1|   // in den (einkanaligen) Raumhall
	var env = EnvGen.kr(Env.asr(0.03, 1, 0.03), gate, doneAction: 2), sig = In.ar(in, 2);
	Out.ar(out, Select.ar(mono, [sig.sum * 0.5, sig[0]]) * env);
}).add;

// Hall als Knoten: 8-Kanal-FDN wie der Raumhall, aber Stereo-Ausgang, an Ort und Stelle auf dem Knoten-Bus
SynthDef(\agVerb, { |bus, t60 = 2, size = 1, damp = 6000, pre = 0.02, mix = 1|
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
}).add;
SynthDef(\agEcho, { |bus, time = 0.35, fb = 0.4, damp = 5000, mix = 0.5, spread = 0.5|
	var dry = In.ar(bus, 2), loc = LocalIn.ar(2), d, m = mix.clip(0, 1).lag(0.2);
	var dt = (time.clip(0.02, 2).lag(0.3) * [1, 1 + (spread.clip(0, 1) * 0.15)] - ControlDur.ir).max(0.001);
	d = DelayC.ar(dry + (loc.reverse * fb.clip(0, 0.95)), 2.5, dt);   // über Kreuz zurück → Ping-Pong
	d = LPF.ar(d, damp.clip(200, 20000).lag(0.3));
	LocalOut.ar(d);
	ReplaceOut.ar(bus, (dry * (1 - m)) + (d * m));
}).add;
SynthDef(\agFilter, { |bus, gain = 0, lpf = 20000, hpf = 20|
	var sig = In.ar(bus, 2);
	sig = HPF.ar(LPF.ar(sig, lpf.clip(100, 20000).lag(0.2)), hpf.clip(20, 8000).lag(0.2));
	ReplaceOut.ar(bus, sig * gain.clip(-90, 24).lag(0.2).dbamp);
}).add;
// diffus auf die Hall-Lautsprecher: links → linke Seite, rechts → rechte Seite
SynthDef(\agDiffuse, { |in, out|
	var sig = In.ar(in, 2);
	var nl = ~revSpk.count { |i| ~spkPos[i].x <= 0 }.max(1), nr = ~revSpk.count { |i| ~spkPos[i].x >= 0 }.max(1);
	~revSpk.do { |i|
		var x = ~spkPos[i].x;
		Out.ar(out + i, (if(x <= 0) { sig[0] / nl.sqrt } { 0 }) + (if(x >= 0) { sig[1] / nr.sqrt } { 0 }));
	};
}).add;

// Regler je Knotentyp: [Schlüssel, Vorgabe] – gleiche Namen wie in ui/js/nodes.js
~agDefs = (verb: \agVerb, echo: \agEcho, filter: \agFilter, fxchain: nil);
~agKeys = (
	verb: [[\t60, 2], [\size, 1], [\damp, 6000], [\pre, 0.02], [\mix, 1]],
	echo: [[\time, 0.35], [\fb, 0.4], [\damp, 5000], [\mix, 0.5], [\spread, 0.5]],
	filter: [[\gain, 0], [\lpf, 20000], [\hpf, 20]],
	fxchain: []
);
~agIsType = { |ty| ~agKeys.includesKey(ty.asSymbol) };

~agInit = {
	~gAg = Group.after(~gFx);        // Ton-Knoten in Verarbeitungsreihenfolge
	~gAgOut = Group.after(~gAg);     // Verbindungen in Objekte, Raumhall, diffus – vor der Verräumlichung
	~agDiffBus = Bus.audio(s, 2);
	~agDiff = Synth(\agDiffuse, [in: ~agDiffBus, out: ~atmosBus], ~gRev, \addToHead);
	~ag = (nodes: IdentityDictionary.new, patches: [], sig: nil, want: (nodes: [], links: []));
};

// vom Steuergraphen (~graphSet) mit dem ganzen Dokument aufgerufen
~agSet = { |doc|
	var nodes, links, sig;
	if(~gAg.notNil) {
		nodes = (doc["nodes"] ? []).select { |d| ~agIsType.(d["type"]) }
			.collect { |d| [d["id"].asSymbol, d["type"].asSymbol, d["p"] ?? { Dictionary.new }] };
		links = (doc["links"] ? []).select { |l| l["to"][1].asString == "snd" }
			.collect { |l| [l["from"][0].asString, l["to"][0].asString] };
		sig = (nodes.collect { |d| d[0] ++ ":" ++ d[1] }.sort ++ ["|"] ++ links.collect { |l| l.join(">") }.sort).join(",");
		~ag[\want] = (nodes: nodes, links: links);
		if(sig != ~ag[\sig]) { ~ag[\sig] = sig; ~agBuild.() };
	};
};
// Objekte kamen dazu / gingen / änderten Kanalzahl → Verbindungen neu (gebündelt)
~agRefresh = {
	if(~gAg.notNil and: { ~agPending != true } and: { ~ag[\want][\links].size > 0 }) {
		~agPending = true;
		SystemClock.sched(0.05, { ~agPending = false; ~agBuild.(); nil });
	};
};

~agMake = { |id, ty, p|
	var a = (id: id, type: ty, grp: Group.tail(~gAg), bus: Bus.audio(s, 2), last: ());
	if(ty == \fxchain) {
		a[\holder] = (id: ("ag_" ++ id).asSymbol, isAg: true, bus: a[\bus], stereo: 1, fxGrp: Group.tail(a[\grp]));
	} {
		a[\synth] = Synth(~agDefs[ty], [bus: a[\bus]] ++ ~agKeys[ty].collect { |kd|
			var v = p[kd[0].asString]; [kd[0], if(v.isNumber) { v } { kd[1] }] }.flatten, a[\grp], \addToTail);
	};
	a
};
~agFxClear = { |hd|   // Plugins einer Kette entfernen, Gruppe bleibt
	~fxList.(hd).do { |f| f[\ctl] !? { |c| try { c.close } }; f[\synth] !? { |x| x.free } };
	hd[\fx] = nil; ~fxDirty = true;
};
~agFree = { |a|
	a[\holder] !? { |hd| ~agFxClear.(hd) };
	// erst nach dem Ausblenden der Verbindungen freigeben
	SystemClock.sched(0.1, { a[\grp].free; a[\bus].free; nil });
};

~agSrc = { |from|   // → [Bus, mono]
	if(from.beginsWith("obj:")) {
		~objects[from.drop(4).asSymbol] !? { |o| [o.bus, if(o.stereo > 0 or: { (o.fx ? []).size > 0 }) { 0 } { 1 }] }
	} { ~ag[\nodes][from.asSymbol] !? { |a| [a[\bus], 0] } }
};
~agPatch = { |from, to|
	var src = ~agSrc.(from), dst, grp = ~gAgOut, act = \addToTail, def = \agPatch;
	case
	{ to.beginsWith("obj:") } { ~objects[to.drop(4).asSymbol] !? { |o| dst = o[\agIn] } }
	{ to == "room" } { dst = ~revBus; def = \agPatchMono }
	{ to == "out" } { dst = ~agDiffBus }
	{ true } { ~ag[\nodes][to.asSymbol] !? { |a| dst = a[\bus]; grp = a[\grp]; act = \addToHead } };
	if(src.notNil and: { dst.notNil }) { Synth(def, [in: src[0], out: dst, mono: src[1]], grp, act) } { nil }
};

~agBuild = {
	var want = ~ag[\want], keep = IdentityDictionary.new, order = List.new, seen = IdentitySet.new, visit, old;
	// 1. Knoten behalten / anlegen / entfernen (VST-Ketten bleiben geladen, solange Kennung und Typ gleich sind)
	want[\nodes].do { |w|
		var id = w[0], ty = w[1], prev = ~ag[\nodes][id];
		if(prev.notNil and: { prev[\type] == ty }) { keep[id] = prev; ~ag[\nodes].removeAt(id) } { keep[id] = ~agMake.(id, ty, w[2]) };
	};
	~ag[\nodes].do { |a| ~agFree.(a) };
	~ag[\nodes] = keep;
	// 2. Reihenfolge: jeder Knoten nach allen Knoten, die in ihn speisen (Schleifen werden einfach aufgebrochen)
	visit = { |id|
		if(seen.includes(id).not) {
			seen.add(id);
			want[\links].do { |l| if(l[1].asSymbol == id and: { keep[l[0].asSymbol].notNil }) { visit.(l[0].asSymbol) } };
			order.add(id);
		};
	};
	keep.keys.asArray.sort.do { |id| visit.(id) };
	order.do { |id| keep[id][\grp].moveToTail(~gAg) };
	// 3. Objekte, deren Ton-Eingang verbunden ist, lesen ab jetzt ihren eigenen Eingangs-Bus
	~objects.do { |o|
		var need = o.kind != \mic and: { want[\links].any { |l| l[1] == ("obj:" ++ o.id) } }, b;
		if(need and: { o[\agIn].isNil }) { o[\agIn] = Bus.audio(s, 2); ~makeSpat.(o, 0.05); ~updateObj.(o) };
		if(need.not and: { o[\agIn].notNil }) {
			b = o[\agIn]; o[\agIn] = nil; ~makeSpat.(o, 0.05); ~updateObj.(o);
			SystemClock.sched(0.3, { b.free; nil });
		};
	};
	// 4. Verbindungen neu (kurz überblendet)
	old = ~ag[\patches];
	~ag[\patches] = want[\links].collect { |l| ~agPatch.(l[0], l[1]) }.reject(_.isNil);
	old.do { |x| x.set(\gate, 0) };
	~fxDirty = true;
};

// Regler der Ton-Knoten aus dem Steuergraphen (nur Änderungen an den Server)
~agCtl = { |id, kv|
	var a = ~ag !? { ~ag[\nodes][id] };
	if(a.notNil and: { a[\synth].notNil }) {
		kv.pairsDo { |k, v| if(v.isNumber and: { a[\last][k] != v }) { a[\last][k] = v; a[\synth].set(k, v) } };
	};
};
~agKeys.keysValuesDo { |ty, keys|
	~gFuncs[ty] = { |n, inp| ~agCtl.(n[\id], keys.collect { |kd| [kd[0], inp.(kd[0], kd[1])] }.flatten); () };
};
~gFuncs[\fxchain] = { |n, inp|   // automatisierte Plugin-Regler: Eingänge "fx.<fid>.<nr>"
	var a = ~ag !? { ~ag[\nodes][n[\id]] };
	if(a.notNil) { n[\ins].keysDo { |k|
		var q = k.asString.split($.), v;
		if(q[0] == "fx" and: { q.size == 3 }) { v = inp.(k, nil); if(v.isNumber) { ~fxParam.(a[\holder], q[1].asSymbol, q[2].asInteger, v.clip(0, 1), true) } };
	} };
	()
};

// Szenen: Plugin-Zustände der Effekt-Knoten (Graph selbst steht im Dokument)
~agFxData = { |fxDir, force = false|
	var d = ();
	(~ag !? { ~ag[\nodes] } ? ()).do { |a| a[\holder] !? { |hd| if(~fxList.(hd).size > 0) { d[a[\id]] = ~fxData.(hd, fxDir, force) } } };
	d
};
~agFxRestore = { |data|
	(~ag !? { ~ag[\nodes] } ? ()).do { |a| a[\holder] !? { |hd|
		~agFxClear.(hd);
		((data ?? { Dictionary.new })[a[\id].asString] ? []).do { |fd| ~fxRestore.(hd, fd) };
	} };
};
~agCmd = { |nid, args|   // /ag/<knoten>/fx …
	var a = ~ag !? { ~ag[\nodes][nid] };
	if(a.notNil and: { a[\holder].notNil }) { ~fxCmd.(a[\holder], args) } { "kein Effekt-Knoten %".format(nid).warn };
};
)
