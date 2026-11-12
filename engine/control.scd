// =====================================================================
// Steuergraph + Timeline: Knoten rechnen 30-mal pro Sekunde Werte (Zahl / Position / Auslöser) aus und
// treiben damit Objekt-Parameter, Hall und Master. Die Szene ist eine Endlosschleife der Länge ~tl[\len].
//
// Dokument (JSON, kommt vom Pult per /graph/set, steht in der Szenen-Datei unter "graph"):
//   {"len": 60, "nodes": [{"id": "n1", "type": "path", "p": {...}, "ux": .., "uy": ..}],
//    "links": [{"from": ["n1", "pos"], "to": ["obj:moewen1", "pos"]}], "ui": {...}}
// Ton-Anschlüsse ("snd") und Ton-Knoten: engine/audiograph.scd
// Ziele: "obj:<id>" (pos gain density width rev lpf hpf pitch lfe trigger, fx.<fid>.<nr>), "room" (t60 size damp pre amp),
//        "master" (gain) – oder ein anderer Knoten (Eingang).
// Knotentypen: siehe ~gFuncs unten; dieselbe Liste mit Beschriftung steht in ui/js/nodes.js.
// Geladen von engine.scd.
// =====================================================================
(
~isNum = { |x| "^-?[0-9]+\\.?[0-9]*(e-?[0-9]+)?$".matchRegexp(x.asString) };
// parseJSON liefert Zahlen als Zeichenketten → hier in Zahlen wandeln
~jconv = { |v|
	case
	{ v.isKindOf(Dictionary) } { v.keysValuesChange { |k, x| ~jconv.(x) } }
	{ v.isKindOf(String) } { if(~isNum.(v)) { v.asFloat } { v } }
	{ v.isKindOf(SequenceableCollection) } { v.collect { |x| ~jconv.(x) } }
	{ true } { v }
};

~tl = (len: 60.0, t: 0.0, playing: true);
~graphEmpty = { var d = Dictionary.new; d["len"] = ~tl[\len]; d["nodes"] = []; d["links"] = []; d };
~graphDoc = nil; ~graphTag = "";  ~graphDirty = false;
~gNodes = IdentityDictionary.new; ~gOrder = []; ~gTargets = [];

~tlSetLen = { |sec|
	~tl[\len] = sec.asFloat.clip(2, 3600);
	~tl[\t] = ~tl[\t] % ~tl[\len];
	~graphDoc !? { |d| d["len"] = ~tl[\len] };
	~graphDirty = true;
};

~graphSet = { |doc, tag|
	var old = ~gNodes, nodes = IdentityDictionary.new, order = List.new, seen = IdentitySet.new, visit, links;
	doc = doc ?? { ~graphEmpty.() };
	(doc["nodes"] ? []).do { |d|
		var id = d["id"].asSymbol, ty = d["type"].asSymbol, p = IdentityDictionary.new, prev = old[id];
		(d["p"] ?? { Dictionary.new }).keysValuesDo { |k, v| p[k.asSymbol] = v };
		prev = if(prev.notNil and: { prev[\type] == ty }) { prev } { nil };
		nodes[id] = (id: id, type: ty, p: p, ins: IdentityDictionary.new,
			st: if(prev.notNil) { prev[\st] } { IdentityDictionary.new },
			out: if(prev.notNil) { prev[\out] } { IdentityDictionary.new });
	};
	links = (doc["links"] ? []).collect { |l|
		(fn: l["from"][0].asSymbol, fo: l["from"][1].asSymbol, tn: l["to"][0].asString, ti: l["to"][1].asSymbol)
	}.select { |l| nodes[l[\fn]].notNil and: { l[\ti] != \snd } };   // Ton-Verbindungen: engine/audiograph.scd
	links.do { |l| nodes[l[\tn].asSymbol] !? { |t| t[\ins][l[\ti]] = [l[\fn], l[\fo]] } };
	visit = { |id|
		if(seen.includes(id).not) {
			seen.add(id);
			nodes[id][\ins].do { |src| visit.(src[0]) };
			order.add(id);
		};
	};
	nodes.keys.asArray.sort.do { |id| visit.(id) };
	~gTargets = links.select { |l| nodes[l[\tn].asSymbol].isNil };
	~gNodes = nodes; ~gOrder = order.asArray;
	doc["len"] !? { |l| if(l.isNumber) { ~tl[\len] = l.clip(2, 3600); ~tl[\t] = ~tl[\t] % ~tl[\len] } };
	doc["len"] = ~tl[\len];
	~graphDoc = doc; ~graphTag = (tag ? "").asString; ~graphDirty = true;
	~agSet !? { ~agSet.(doc) };
};

// ---------------------------------------------------------------- Hilfen
~curveEval = { |keys, tt, len, wrap = true|
	var n = keys.size, i, a, b, ta, tb, f, edge = false;
	case
	{ n == 0 } { 0 }
	{ n == 1 } { keys[0][1] }
	{ true } {
		i = keys.detectIndex { |k| k[0] > tt };
		case
		{ i.isNil } { a = keys.last; b = keys[0]; ta = a[0]; tb = b[0] + len; edge = true }
		{ i == 0 } { a = keys.last; b = keys[0]; ta = a[0] - len; tb = b[0]; edge = true }
		{ true } { a = keys[i - 1]; b = keys[i]; ta = a[0]; tb = b[0] };
		if(edge and: { wrap.not }) { if(i.isNil) { a[1] } { b[1] } } {
			f = ((tt - ta) / max(tb - ta, 1e-6)).clip(0, 1);
			switch((a[2] ? "lin").asString,
				"hold", { a[1] },
				"smooth", { a[1] + ((b[1] - a[1]) * (0.5 - (0.5 * cos(pi * f)))) },
				{ a[1] + ((b[1] - a[1]) * f) })
		}
	}
};

// Pfad: Stützpunkte → fein unterteilter Linienzug mit Bogenlängen (im Knoten zwischengespeichert)
~pathBuild = { |pts, closed, smooth|
	var p = pts.collect { |q| q[0] @ q[1] }, n = p.size, out = List.new, cum, at, segs;
	if(n < 2) { (pts: p, cum: [0], total: 0) } {
		at = { |i| if(closed) { p.wrapAt(i) } { p.clipAt(i) } };
		segs = if(closed) { n } { n - 1 };
		segs.do { |i|
			if(smooth) {
				var p0 = at.(i - 1), p1 = at.(i), p2 = at.(i + 1), p3 = at.(i + 2);
				12.do { |k|
					var t = k / 12, t2 = t * t, t3 = t2 * t;   // Catmull-Rom
					out.add(((p1 * 2) + ((p2 - p0) * t) + (((p0 * 2) - (p1 * 5) + (p2 * 4) - p3) * t2)
						+ ((p3 - p0 + ((p1 - p2) * 3)) * t3)) * 0.5);
				};
			} { out.add(p[i]) };
		};
		out.add(if(closed) { p[0] } { p.last });
		cum = [0] ++ (out.size - 1).collect { |i| (out[i + 1] - out[i]).rho }.integrate;
		(pts: out.asArray, cum: cum, total: cum.last)
	}
};
~pathAt = { |pb, u|
	var d = u.clip(0, 1) * pb[\total], i;
	if(pb[\pts].size < 2 or: { pb[\total] <= 0 }) { pb[\pts][0] ?? { 0 @ 0 } } {
		i = (pb[\cum].indexOfGreaterThan(d) ? pb[\cum].size - 1).clip(1, pb[\cum].size - 1);
		pb[\pts][i - 1] + ((pb[\pts][i] - pb[\pts][i - 1]) * ((d - pb[\cum][i - 1]) / max(pb[\cum][i] - pb[\cum][i - 1], 1e-9)))
	}
};
~gTimer = { |st, key, dt, interval, jitter|   // true, wenn die (unregelmäßige) Wartezeit abgelaufen ist
	st[key] = (st[key] ? 0) - dt;
	if(st[key] <= 0) { st[key] = max(0.05, interval * (1 + (jitter.clip(0, 1) * rrand(-1.0, 1.0)))); true } { false }
};
~gPoint = { |v, def| if(v.isKindOf(Point)) { v } { def } };
~gArea = { |p, c|   // zufälliger Punkt in der Fläche (Rechteck oder Ellipse) um c
	var w = (p[\w] ? 20).asFloat / 2, h = (p[\h] ? 20).asFloat / 2, a, r;
	if((p[\shape] ? "rect").asString == "circle") {
		a = rrand(0, 2pi); r = 1.0.rand.sqrt; c + ((r * w * cos(a)) @ (r * h * sin(a)))
	} { c + (rrand(w.neg, w) @ rrand(h.neg, h)) }
};

// ---------------------------------------------------------------- Knoten:  f.(n, inp, t, dt, len) → Ausgänge
// inp.(\name, Vorgabe): Wert vom verbundenen Knoten, sonst der Parameter des Knotens
~gFuncs = (
	time: { |n, inp, t, dt, len| (t: t, phase: t / len) },
	num: { |n, inp| (val: inp.(\value, 0)) },
	curve: { |n, inp, t, dt, len|
		var ph = n[\ins][\phase] !? { inp.(\phase, 0) };
		(val: ~curveEval.(n[\p][\keys] ? [], if(ph.notNil) { ph.clip(0, 1) * len } { t }, len, (n[\p][\wrap] ? true) != false))
	},
	lfo: { |n, inp, t, dt|
		var st = n[\st], ph, u, lo = inp.(\min, 0), hi = inp.(\max, 1);
		st[\ph] = ((st[\ph] ? 0) + (dt / inp.(\period, 10).max(0.05))) % 1;
		ph = (st[\ph] + (n[\p][\phase] ? 0)) % 1;
		u = switch((n[\p][\shape] ? "sine").asString,
			"tri", { 1 - ((ph * 2) - 1).abs }, "saw", { ph }, "square", { if(ph < 0.5) { 1 } { 0 } },
			{ 0.5 - (0.5 * cos(2pi * ph)) });
		(val: lo + ((hi - lo) * u))
	},
	noise: { |n, inp, t, dt|
		var st = n[\st], lo = inp.(\min, 0), hi = inp.(\max, 1), f;
		st[\a] = st[\a] ?? { 1.0.rand }; st[\b] = st[\b] ?? { 1.0.rand };
		st[\ph] = (st[\ph] ? 0) + (dt / inp.(\period, 5).max(0.05));
		if(st[\ph] >= 1) { st[\ph] = st[\ph] % 1; st[\a] = st[\b]; st[\b] = 1.0.rand };
		f = 0.5 - (0.5 * cos(pi * st[\ph]));
		(val: lo + ((hi - lo) * (st[\a] + ((st[\b] - st[\a]) * f))))
	},
	rand: { |n, inp, t, dt|
		var st = n[\st], lo = inp.(\min, 0).asFloat, hi = inp.(\max, 1).asFloat, glide = inp.(\glide, 0), fire;
		fire = if(n[\ins][\trig].notNil) { inp.(\trig, false) == true } { ~gTimer.(st, \wait, dt, inp.(\interval, 5), n[\p][\jitter] ? 0.3) };
		st[\cur] = st[\cur] ?? { rrand(lo, hi) }; st[\to] = st[\to] ? st[\cur];
		if(fire) { st[\to] = rrand(lo, hi); st[\rate] = (st[\to] - st[\cur]).abs / max(glide, 1e-3) };
		if(glide <= 0) { st[\cur] = st[\to] } {
			st[\cur] = st[\cur] + (st[\to] - st[\cur]).clip2((st[\rate] ? 1e9) * dt) };
		(val: st[\cur], trig: fire)
	},
	clock: { |n, inp, t, dt| (trig: ~gTimer.(n[\st], \wait, dt, inp.(\interval, 5), n[\p][\jitter] ? 0)) },
	math: { |n, inp|
		var a = inp.(\a, 0), b = inp.(\b, 0);
		(val: switch((n[\p][\op] ? "add").asString,
			"sub", { a - b }, "mul", { a * b }, "div", { if(b == 0) { 0 } { a / b } }, "min", { min(a, b) }, "max", { max(a, b) },
			"pow", { a.abs.pow(b) }, "mod", { if(b == 0) { 0 } { a % b } }, "gt", { if(a > b) { 1 } { 0 } },
			{ a + b }))
	},
	map: { |n, inp|
		var v = inp.(\val, 0), i0 = inp.(\inMin, 0), i1 = inp.(\inMax, 1), f;
		f = (v - i0) / (if((i1 - i0).abs < 1e-9) { 1e-9 } { i1 - i0 });
		if((n[\p][\clamp] ? true) != false) { f = f.clip(0, 1) };
		(val: inp.(\outMin, 0) + ((inp.(\outMax, 1) - inp.(\outMin, 0)) * f))
	},
	xy: { |n, inp| (pos: inp.(\x, 0) @ inp.(\y, 0)) },
	split: { |n, inp| var v = ~gPoint.(inp.(\pos, nil), 0 @ 0); (x: v.x, y: v.y) },
	path: { |n, inp, t, dt, len|
		var st = n[\st], p = n[\p], pts = p[\pts] ? [], u, mode = (p[\mode] ? "loop").asString;
		if(st[\src] !== pts or: { st[\key] != [p[\closed], p[\smooth]] }) {
			st[\src] = pts; st[\key] = [p[\closed], p[\smooth]];
			st[\pb] = ~pathBuild.(pts, (p[\closed] ? false) == true, (p[\smooth] ? true) != false);
		};
		u = if(n[\ins][\phase].notNil) { inp.(\phase, 0) } {
			st[\ph] = (st[\ph] ? 0) + (dt / (p[\dur] ? 20).max(0.2));
			if(mode == "once") { st[\ph] = st[\ph].min(1) } { st[\ph] = st[\ph] % (if(mode == "pingpong") { 2 } { 1 }) };
			st[\ph]
		};
		if(mode == "pingpong") { u = u % 2; if(u > 1) { u = 2 - u } } { if(mode != "once" and: { u > 1 }) { u = u % 1 } };
		(pos: ~pathAt.(st[\pb], u), phase: u)
	},
	orbit: { |n, inp, t, dt|
		var st = n[\st], p = n[\p], c = ~gPoint.(inp.(\center, nil), (p[\cx] ? 0) @ (p[\cy] ? 0)), a;
		st[\ph] = ((st[\ph] ? 0) + (dt / inp.(\period, 20).max(0.2) * (p[\dir] ? 1).sign)) % 1;
		a = 2pi * (st[\ph] + (p[\phase] ? 0));
		(pos: c + ((inp.(\rx, 10) * sin(a)) @ (inp.(\ry, 10) * cos(a).neg)))
	},
	randpos: { |n, inp, t, dt|
		var st = n[\st], p = n[\p], c = ~gPoint.(inp.(\center, nil), (p[\cx] ? 0) @ (p[\cy] ? 0)), glide = inp.(\glide, 0), fire, d;
		fire = if(n[\ins][\trig].notNil) { inp.(\trig, false) == true } { ~gTimer.(st, \wait, dt, inp.(\interval, 8), p[\jitter] ? 0.3) };
		st[\cur] = st[\cur] ?? { ~gArea.(p, c) }; st[\to] = st[\to] ? st[\cur];
		if(fire) { st[\to] = ~gArea.(p, c); st[\rate] = (st[\to] - st[\cur]).rho / max(glide, 1e-3) };
		if(glide <= 0) { st[\cur] = st[\to] } {
			d = st[\to] - st[\cur];
			st[\cur] = if(d.rho <= ((st[\rate] ? 1e9) * dt)) { st[\to] } { st[\cur] + (d * ((st[\rate] * dt) / d.rho)) };
		};
		(pos: st[\cur], trig: fire)
	},
	wander: { |n, inp, t, dt|
		var st = n[\st], p = n[\p], c = ~gPoint.(inp.(\center, nil), (p[\cx] ? 0) @ (p[\cy] ? 0)), f, new;
		new = { var a = rrand(0, 2pi), r = 1.0.rand.sqrt * inp.(\radius, 10).asFloat; (r * cos(a)) @ (r * sin(a)) };
		st[\a] = st[\a] ?? new; st[\b] = st[\b] ?? new;
		st[\ph] = (st[\ph] ? 0) + (dt / inp.(\period, 8).max(0.2));
		if(st[\ph] >= 1) { st[\ph] = st[\ph] % 1; st[\a] = st[\b]; st[\b] = new.() };
		f = 0.5 - (0.5 * cos(pi * st[\ph]));
		(pos: c + st[\a] + ((st[\b] - st[\a]) * f))
	},
	offset: { |n, inp|
		var v = ~gPoint.(inp.(\pos, nil), 0 @ 0), r = inp.(\rot, 0).degrad, s = inp.(\scale, 1);
		v = ((v.x * cos(r)) - (v.y * sin(r))) @ ((v.x * sin(r)) + (v.y * cos(r)));
		(pos: (v * s) + (inp.(\dx, 0) @ inp.(\dy, 0)))
	},
	follow: { |n, inp, t, dt|
		var st = n[\st], o = ~objects[(n[\p][\target] ? "").asSymbol], lag = inp.(\lag, 0.5);
		if(o.notNil) { st[\cur] = if(st[\cur].isNil or: { lag <= 0 }) { o.pos } { st[\cur] + ((o.pos - st[\cur]) * (dt / lag).min(1)) } };
		(pos: st[\cur])
	},
);

// ---------------------------------------------------------------- Anwenden auf Ziele
~gObjCur = { |o, k| switch(k, \gain, { o.gainDb }, \density, { o.density }, \width, { o.width }, \rev, { o.rev },
	\lpf, { o.lpf }, \hpf, { o.hpf }, \pitch, { o.pitch }, \lfe, { o.lfe }, { nil }) };
~gApply = { |tn, ti, v|
	case
	{ tn.beginsWith("obj:") } {
		var o = ~objects[tn.drop(4).asSymbol], cur, key = ti.asString;
		if(o.notNil) {
			case
			{ ti == \pos } {
				if(v.isKindOf(Point) and: { (v - o.pos).rho > 0.005 }) {
					o.mover.stop; o.pos = v; o.loco !? { |lc| lc.trackY = v.y }; ~updateObj.(o) } }
			{ ti == \trigger } { if(v == true) { ~objCmd.(o.id, "trigger", []) } }
			{ key.beginsWith("fx.") } { if(v.isNumber) { var q = key.split($.); ~fxParam.(o, q[1].asSymbol, q[2].asInteger, v.clip(0, 1), true) } }
			{ v.isNumber } {
				cur = ~gObjCur.(o, ti);
				if(cur.notNil and: { (cur - v).abs > 1e-4 }) { ~objCmd.(o.id, key, [v, 0.1]) } };
		};
	}
	{ tn == "room" } { ~roomSet.(ti, v) }
	{ tn == "master" } {
		if(ti == \gain and: { v.isNumber } and: { ((~masterDb ? 0) - v).abs > 0.01 }) { ~masterDb = v.clip(-90, 6); ~master.set(\gain, ~masterDb.dbamp) } };
};

~graphTick = { |dt|
	var t, len = ~tl[\len];
	if(~tl[\playing]) { ~tl[\t] = (~tl[\t] + dt) % len } { dt = 0 };
	t = ~tl[\t];
	~gOrder.do { |id|
		var n = ~gNodes[id], f = ~gFuncs[n[\type]];
		if(f.notNil) {
			var inp = { |k, def|
				var l = n[\ins][k], v;
				v = if(l.notNil) { ~gNodes[l[0]][\out][l[1]] } { n[\p][k] };
				v ? def
			};
			n[\out] = f.(n, inp, t, dt, len);
		};
	};
	~gTargets.do { |l|
		var v = ~gNodes[l[\fn]][\out][l[\fo]];
		if(v.notNil) { ~gApply.(l[\tn], l[\ti], v) };
	};
};

~graphTask.stop;
~graphTask = Routine {
	var last = Main.elapsedTime, now;
	loop {
		(1 / 30).wait;
		now = Main.elapsedTime;
		try { ~graphTick.((now - last).clip(0, 0.2)) } { |e| "Graph: %".format(e.errorString).warn; 1.wait };
		last = now;
	}
};
)
