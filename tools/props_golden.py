#!/usr/bin/env python3
"""Vergleichsbasis für Lok und Big Ben im Rust-Kern (core/src/props.rs):
- Lok: engine/loco.scd rechnet ein Fahrszenario mit festen Takten von 1/30 s (Befehle über ~objCmd wie vom Pult).
- Big Ben: die Läut-Routine aus engine/bigben.scd wird nicht abgespielt, sondern mit .next Schritt für Schritt
  weitergeschaltet – das ergibt die Schlagzeiten ohne Warten. Stärke ohne den Zufall (rrand 0.9–1.0) aus ~bbStrike.
Schreibt core/tests/props_golden.json.   Aufruf:  python3 tools/props_golden.py"""
import json, os, pathlib, re, subprocess

ROOT = pathlib.Path(__file__).resolve().parent.parent
OUT = ROOT / "core" / "tests" / "props_golden.json"

LOCO = [["set", "reg", 0.85], ["set", "cutoff", 0.9], ["set", "track", 1], ["tick", 300],
        ["set", "cutoff", 0.35], ["set", "reg", 0.6], ["tick", 300],
        ["set", "reg", 0], ["set", "brake", 0.35], ["tick", 200],
        ["set", "target", 12], ["tick", 200], ["set", "dir", -1], ["set", "physics", 1], ["set", "reg", 1], ["tick", 150],
        ["pos", -695, 4], ["set", "dir", 1], ["set", "track", 0], ["tick", 30], ["set", "track", 1], ["tick", 60]]
BELLS = [["probe", 12, 1], ["viertel", 12, 1], ["halb", 12, 1], ["dreiviertel", 12, 1.5], ["voll", 3, 1],
         ["voll", 12, 0.7], ["schlaege", 15, 1], ["mittag", 0, 1], ["einzel", 0, 1], ["trauer", 3, 1], ["abreise", 0, 2]]

sc = r'''
(
LOCOSRC
BBSRC
{ try {
	var res = (), lok, log, f = File(OUT, "w");
	var num = { |x| x.asFloat.asStringPrec(17) };
	// ---- Lok
	~updateObj = {}; ~objCmd = { |id, cmd, a| if(cmd == "pos") { ~objects[id].pos = a[0] @ a[1] } };
	~locoInstall.();
	lok = (id: \lok, srcDef: \src_loco, pos: -6 @ -8, src: Synth.basicNew(\x, Server.default, 99999));
	lok.loco = ~locoDefaults.(); lok.loco.trackY = lok.pos.y;
	~objects = (lok: lok);
	log = List.new;
	LOCOSTEPS.parseJSON["s"].do { |s|
		switch(s[0],
			"set", { ~objCmd.(\lok, "loco", [s[1], s[2].asFloat]) },
			"pos", { ~objCmd.(\lok, "pos", [s[1].asFloat, s[2].asFloat]) },
			"tick", { s[1].asInteger.do { ~locoStep.(lok, 1/30); log.add("[" ++ num.(lok.loco.speed) ++ "," ++ num.(lok.pos.x) ++ "," ++ num.(lok.pos.y) ++ "]") } });
	};
	f.write("{\"loco\":[" ++ log.join(",") ++ "],\"bells\":[");
	// ---- Big Ben
	BELLSTEPS.parseJSON["s"].do { |c, ci|
		var o = (id: \bb, srcDef: \src_bigben, src: Synth.basicNew(\x, Server.default, 99998)), b, t = 0, strikes = List.new, w;
		~objects = (bb: o);
		b = ~bbInit.(o); b.tempo = c[2].asFloat;
		~bbStrike = { |o, bell, vel| strikes.add("[" ++ num.(t) ++ "," ++ bell ++ "," ++ num.(vel) ++ "," ++ num.(o.bigben.muffle) ++ "]") };
		~bbPlay.(o, c[0].asSymbol, c[1].asInteger, 0);
		b.task.stop; b.task.reset;
		while { (w = b.task.next).notNil } { t = t + w };
		if(ci > 0) { f.write(",") };
		f.write("{\"strikes\":[" ++ strikes.join(",") ++ "],\"end\":" ++ num.(t) ++ ",\"muffle\":" ++ num.(b.muffle) ++ "}");
	};
	f.write("]}"); f.close;
	} { |e| e.reportError };
	0.exit;
}.value;
)
'''


def body(path):
    t = (ROOT / "engine" / path).read_text()
    return t[t.index("\n(") + 2:t.rindex(")")]


loco = body("loco.scd").replace("}.play(SystemClock);", "};")   # ohne Echtzeit-Routine
bb = body("bigben.scd").replace('~bbDir = thisProcess.nowExecutingPath.dirname;', '~bbDir = %s;' % json.dumps(str(ROOT / "engine")))
code = (sc.replace("LOCOSRC", loco).replace("BBSRC", bb).replace("OUT", json.dumps(str(OUT)))
        .replace("LOCOSTEPS", json.dumps(json.dumps({"s": LOCO}, separators=(",", ":"))))
        .replace("BELLSTEPS", json.dumps(json.dumps({"s": BELLS}, separators=(",", ":")))))
tmp = ROOT / "engine" / "_props_tmp.scd"
tmp.write_text(code)
try:
    r = subprocess.run(["sclang", str(tmp)], env={**os.environ, "QT_QPA_PLATFORM": "offscreen"},
                       capture_output=True, text=True, timeout=120)
finally:
    tmp.unlink()
try:
    d = json.loads(OUT.read_text())
except Exception:
    print("\n".join(l[:300] for l in r.stdout.splitlines() if re.search("ERROR|rror|receiver", l))[:4000])
    raise
OUT.write_text(json.dumps({"loco_steps": LOCO, "bell_cases": BELLS, **d}))
print(f"Lok {len(d['loco'])} Takte, Big Ben {len(d['bells'])} Anlässe → {OUT.relative_to(ROOT)}")
