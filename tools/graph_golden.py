#!/usr/bin/env python3
"""Vergleichsbasis für den Steuergraphen des Rust-Kerns: spielt ein Szenario mit allen Knoten ohne Zufall durch
engine/control.scd (sclang, feste Takte von 1/30 s) und schreibt alle Zielwerte je Takt nach core/tests/graph_golden.json.
Der Rust-Test (core/tests/graph_golden.rs) muss dieselben Werte liefern.

Berichtigt wird dabei ~pathAt (siehe unten). Schalter (closed, smooth, wrap, clamp) bleiben auf ihren Voreinstellungen: sclang liest JSON-Wahrheitswerte als
Zeichenketten, deshalb wirkten sie im alten Pult nicht – der Kern setzt sie um wie gemeint.
Aufruf:  python3 tools/graph_golden.py"""
import json, os, pathlib, subprocess

ROOT = pathlib.Path(__file__).resolve().parent.parent
OUT = ROOT / "core" / "tests" / "graph_golden.json"


def node(id, ty, **p):
    return {"id": id, "type": ty, "p": p}


def link(f, fo, t, ti):
    return {"from": [f, fo], "to": [t, ti]}


KEYS = [[1, 0, "lin"], [4, 10, "smooth"], [7, -5, "hold"]]
PTS = [[0, 0], [10, 0], [10, 8], [-4, 6]]
nodes = [
    node("tm", "time"),
    node("k", "num", value=3.5),
    node("c1", "curve", keys=KEYS),
    node("c3", "curve", keys=KEYS),
    node("one", "curve", keys=[[2, 4]]),
    node("ls", "lfo", shape="sine", period=3, min=-1, max=2),
    node("lt", "lfo", shape="tri", period=2.5, phase=0.25),
    node("lq", "lfo", shape="square", period=1.7),
    node("lw", "lfo", shape="saw", period=2),
    node("map1", "map", inMin=0, inMax=10, outMin=100, outMax=200),
    node("xy1", "xy"),
    node("sp", "split"),
    node("p1", "path", pts=PTS, dur=5),
    node("p2", "path", pts=PTS, dur=3, mode="pingpong"),
    node("p3", "path", pts=PTS, dur=4, mode="once"),
    node("p4", "path", pts=PTS),
    node("o1", "orbit", cx=1, cy=2, rx=5, ry=3, period=4, dir=-1, phase=0.1),
    node("o2", "orbit", rx=2, ry=2, period=1.5),
    node("off", "offset", rot=30, scale=1.5, dx=2, dy=-1),
]
links = [
    link("tm", "t", "obj:a", "t"), link("tm", "phase", "obj:a", "phase"),
    link("k", "val", "obj:a", "k"),
    link("c1", "val", "obj:a", "c1"),
    link("lw", "val", "c3", "phase"), link("c3", "val", "obj:a", "c3"),
    link("one", "val", "obj:a", "one"),
    link("ls", "val", "obj:a", "ls"), link("lt", "val", "obj:a", "lt"),
    link("lq", "val", "obj:a", "lq"), link("lw", "val", "obj:a", "lw"),
    link("c1", "val", "map1", "val"), link("map1", "val", "obj:a", "map"),
    link("ls", "val", "xy1", "x"), link("c1", "val", "xy1", "y"), link("xy1", "pos", "sp", "pos"),
    link("sp", "x", "obj:a", "sx"), link("sp", "y", "obj:a", "sy"),
    link("p1", "pos", "obj:b", "pos"), link("p1", "phase", "obj:b", "ph1"),
    link("p2", "pos", "obj:b", "p2"), link("p3", "pos", "obj:b", "p3"),
    link("lw", "val", "p4", "phase"), link("p4", "pos", "obj:b", "p4"),
    link("o1", "pos", "obj:c", "pos"),
    link("p1", "pos", "o2", "center"), link("o2", "pos", "obj:c", "o2"),
    link("o1", "pos", "off", "pos"), link("ls", "val", "off", "rot"), link("off", "pos", "obj:c", "off"),
    link("tm", "t", "room", "t60"), link("ls", "val", "master", "gain"),
]
for op in ["add", "sub", "mul", "div", "min", "max", "pow", "mod", "gt"]:
    nodes.append(node("m_" + op, "math", op=op, b=0.7))
    links.append(link("ls", "val", "m_" + op, "a"))
    links.append(link("m_" + op, "val", "obj:m", op))
doc = {"len": 10, "nodes": nodes, "links": links}
doc2 = json.loads(json.dumps(doc))
doc2["len"] = 8
next(n for n in doc2["nodes"] if n["id"] == "p1")["p"]["pts"] = [[0, 0], [5, 5], [0, 10]]

steps = [["set", doc], ["tick", 200], ["seek", 2.5], ["tick", 30], ["play", 0], ["tick", 10], ["play", 1],
         ["len", 6], ["tick", 100], ["set", doc2], ["tick", 60]]

sc = r'''
(
~graphTask = nil;
CONTROL
{ try {
	var res = List.new, f = File(OUT, "w");
	var enc = { |v| case
		{ v.isKindOf(Point) } { "[" ++ v.x.asFloat.asStringPrec(17) ++ "," ++ v.y.asFloat.asStringPrec(17) ++ "]" }
		{ v.isKindOf(Boolean) } { v.asString }
		{ true } { v.asFloat.asStringPrec(17) } };
	var tickOut = List.new;
	~gApply = { |tn, ti, v| tickOut.add("[\"" ++ tn ++ "\",\"" ++ ti ++ "\"," ++ enc.(v) ++ "]") };
	STEPS.parseJSON["s"].do { |s|
		switch(s[0],
			"set", { ~graphSet.(~jconv.(s[1])) },
			"seek", { ~tl[\t] = s[1].asFloat.clip(0, ~tl[\len]) },
			"play", { ~tl[\playing] = s[1].asFloat > 0 },
			"len", { ~tlSetLen.(s[1].asFloat) },
			"tick", { s[1].asInteger.do {
				tickOut = List.new; ~graphTick.(1/30); res.add("[" ++ tickOut.join(",") ++ "]") } });
	};
	f.write("{\"steps\":" ++ STEPSRAW ++ ",\"ticks\":[" ++ res.join(",\n") ++ "]}");
	f.close;
	} { |e| e.reportError };
	0.exit;
}.value;
)
'''
steps_json = json.dumps({"s": steps}, separators=(",", ":"))
# Fehler im alten Pult: sclang rechnet Operatoren von links nach rechts, `x ? n - 1` ist dort `(x ? n) - 1` –
# ~pathAt nahm deshalb das vorherige Teilstück und rechnete über dessen Ende hinaus. Der Kern rechnet richtig;
# hier wird nur die Kopie für den Vergleich berichtigt, engine/control.scd bleibt unverändert.
control = (ROOT / "engine" / "control.scd").read_text()
BUG = "(pb[\\cum].indexOfGreaterThan(d) ? pb[\\cum].size - 1)"
assert BUG in control, "Stelle in ~pathAt nicht gefunden"
control = control.replace(BUG, "(pb[\\cum].indexOfGreaterThan(d) ? (pb[\\cum].size - 1))")
code = (sc.replace("CONTROL", control[control.index("\n(") + 2:control.rindex(")")]).replace("ROOT", json.dumps(str(ROOT))).replace("OUT", json.dumps(str(OUT)))
        .replace("STEPSRAW", json.dumps(steps_json)).replace("STEPS", json.dumps(steps_json)))
tmp = ROOT / "engine" / "_graph_tmp.scd"
tmp.write_text(code)
try:
    r = subprocess.run(["sclang", str(tmp)], env={**os.environ, "QT_QPA_PLATFORM": "offscreen"},
                       capture_output=True, text=True, timeout=120)
except subprocess.TimeoutExpired as e:
    print((e.stdout or b"")[-3000:].decode() if isinstance(e.stdout, bytes) else e.stdout)
    raise
finally:
    tmp.unlink()
try:
    d = json.loads(OUT.read_text())
except Exception:
    import re; print("\n".join(l[:300] for l in r.stdout.splitlines() if re.search("ERROR|rror|WARN|receiver|line", l))[:4000])
    raise
OUT.write_text(json.dumps({"steps": steps, "ticks": d["ticks"]}))
print(f"{len(d['ticks'])} Takte → {OUT.relative_to(ROOT)}")
