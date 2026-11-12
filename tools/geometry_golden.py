#!/usr/bin/env python3
"""Vergleichsbasis für die Geometrie des Rust-Kerns: lässt die Funktionen aus engine/engine.scd (Zeilen bis zu den
SynthDefs) in sclang für einige Positionen rechnen und schreibt core/tests/geometry_golden.json.
Aufruf:  python3 tools/geometry_golden.py"""
import json, os, pathlib, re, subprocess

ROOT = pathlib.Path(__file__).resolve().parent.parent
src = (ROOT / "engine" / "engine.scd").read_text().splitlines()
start = next(i for i, l in enumerate(src) if l.startswith("~engineDir"))
end = next(i for i, l in enumerate(src) if "SynthDefs" in l and l.startswith("// ---"))
POINTS = [[0, -4], [-25, -12], [25, -8], [5, 75], [-15, -30], [80, -250], [-400, -700], [0, 24], [0.5, 23.5], [-9, 0], [13, 46]]
WIDTHS = [2, 6, 40]
out = ROOT / "core" / "tests" / "geometry_golden.json"
dump = r'''
var pts = %s.collect { |p| p[0] @ p[1] };
var arr = { |a| "[" ++ a.collect { |x| x.asFloat.asStringPrec(17) }.join(",") ++ "]" };
var res = pts.collect { |p|
	var dm = ~distModel.(p), mm = ~micMatrix.(p), pp = ~panPos.(p);
	"{\"p\":" ++ arr.([p.x, p.y]) ++ ",\"dbap\":" ++ arr.(~dbap.(p, [\main, \delay, \surr]))
	++ ",\"pan\":" ++ arr.([pp.x, pp.y]) ++ ",\"sdel\":" ++ arr.(~srcDelays.(p))
	++ ",\"dist\":" ++ arr.([dm.amp, dm.lpf, dm.delay])
	++ ",\"micg\":" ++ arr.(mm[0]) ++ ",\"micd\":" ++ arr.(mm[1])
	++ ",\"width\":[" ++ %s.collect { |w| arr.(~widthPts.(p, w).collect { |q| [q.x, q.y] }.flatten) }.join(",") ++ "]}"
};
File.use("%s", "w", { |f| f.write("{\"widths\":%s,\"align\":" ++ arr.(~alignDelays) ++ ",\"points\":[" ++ res.join(",") ++ "]}") });
0.exit;
''' % (json.dumps(POINTS), json.dumps(WIDTHS), out, json.dumps(WIDTHS))
# sclang verlangt alle var-Deklarationen am Blockanfang → eigene Funktion
code = "(\n" + "\n".join(src[start:end]) + "\n{\n" + dump + "\n}.value;\n)\n"
tmp = ROOT / "engine" / "_geometry_tmp.scd"
tmp.write_text(code)
try:
    r = subprocess.run(["sclang", str(tmp)], env={**os.environ, "QT_QPA_PLATFORM": "offscreen"}, capture_output=True, text=True, timeout=120)
finally:
    tmp.unlink()
d = json.loads(out.read_text())
d["layout"] = json.loads((ROOT / "config" / "layout.json").read_text())
out.write_text(json.dumps(d, indent=1))
print(f"{len(d['points'])} Positionen → {out.relative_to(ROOT)}")
