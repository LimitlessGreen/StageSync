#!/usr/bin/env python3
"""Vergleichsbasis für den Rust-Kern: spielt core/tests/scenario.json durch die Python-Cue-Maschine (tools/cues.py)
und schreibt alle Ausgaben nach core/tests/golden.json. Der Rust-Test (core/tests/show_golden.rs) muss dieselbe Folge liefern.
Aufruf:  .venv/bin/python tools/show_golden.py"""
import asyncio, json, pathlib, shutil, sys, tempfile

sys.path.insert(0, str(pathlib.Path(__file__).resolve().parent))
import cues, showio

ROOT = pathlib.Path(__file__).resolve().parent.parent
TESTS = ROOT / "core" / "tests"
trace = []


class Client:
    def __init__(self, p):
        self.p = p

    def send_message(self, addr, args):
        trace.append(["osc", self.p["host"], self.p["port"], addr, list(args)])


class Outputs(showio.Outputs):
    """Echte Prüfungen aus showio, aber statt zu senden wird mitgeschrieben."""
    def _client(self, pid):
        p = self.patches.get(pid)
        if not p:
            raise ValueError("Ziel nicht eingerichtet")
        return Client(p), p

    def _send(self, msg):
        trace.append(["midi", msg.bytes()])


async def main():
    tmp = pathlib.Path(tempfile.mkdtemp())
    (tmp / "samples").mkdir()
    (tmp / "samples" / "lib").symlink_to(ROOT / "samples" / "lib")

    def said(addr, args):
        if addr == "/show/log":
            trace.append(["log", args[0]])

    r = cues.Runner(tmp, lambda a, b: trace.append(["eng", a, list(b)]), Outputs(lambda t, level="info": None), said)
    asyncio.get_running_loop().create_task(r.loop())
    library = {}
    for sid in ("brandung_strand", "lok_auspuffschlag"):
        mode, dur = r._sound("lib:" + sid)
        library[sid] = {"mode": mode, "seconds": dur}

    for step in json.loads((TESTS / "scenario.json").read_text()):
        if "op" in step:
            r.command("/show/op", [json.dumps(step["op"])])
        elif "cmd" in step:
            r.command(step["cmd"][0], step["cmd"][1])
        elif "mirrored" in step:
            r.command(step["mirrored"][0], step["mirrored"][1], mirrored=True)
        elif "sleep" in step:
            await asyncio.sleep(step["sleep"])
        elif "standby" in step:
            r.standby = step["standby"]
        elif "remote" in step:
            r.on_remote(*step["remote"])
        elif "osc" in step:
            showio.Inputs(r, None)._osc(step["osc"])
        elif "trigger" in step:
            r.on_trigger(step["trigger"])
        elif "tc" in step:
            r.on_timecode(*step["tc"])
        elif "snap" in step:
            await asyncio.sleep(0)
            trace.append(["snap", step["snap"], {
                "playhead": r.playhead, "active": sorted(r.active), "tc": r.tc, "undo": len(r.undo),
                "ids": [c["id"] for c in r.doc["cues"]], "numbers": [c["number"] for c in r.doc["cues"]],
                "groups": [c["group"] for c in r.doc["cues"]]}])
    out = {"library": {"sounds": library}, "doc": r.doc, "trace": trace}
    (TESTS / "golden.json").write_text(json.dumps(out, indent=1, ensure_ascii=False))
    shutil.rmtree(tmp)
    print(f"{len(trace)} Einträge → core/tests/golden.json")


asyncio.run(main())
