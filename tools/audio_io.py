#!/usr/bin/env python3
"""Audio-Verkabelung der Engine: Wiedergabegeräte (Lautsprecher, Vorhören) und Eingänge wählen.

Zwei Wege, gleiche Bedienung:
  pw    PipeWire (Arbeitsplatz): Geräte und Programme über pw-dump, Verbinden mit pw-link
  jack  echter JACK-Server (Show, z. B. WING): über das Python-Modul „jack“
Einstellung in config/audio.json:
  {"manage": true,
   "main":    {"node": "<Gerät>", "offset": 0},     Lautsprecher-Ausgänge 1..n → Kanäle des Geräts ab offset ("" = keins)
   "monitor": {"node": "@default"},                 Vorhören (Ausgänge 23/24) → Gerät ("@default" = Standard-Ausgabe, "" = keins)
   "inputs":  {"1": "<Knoten>:<Port>", ...}}        Engine-Eingang n ← beliebiger Ausgang (Gerät, Programm, JACK-Client)
Die Brücke (tools/bridge.py) gleicht alle 2 s ab, damit Verbindungen nach einem Engine-Neustart oder wenn ein
Programm später startet von selbst wiederkommen. "manage": false → nichts anfassen (Verkabelung von Hand).

  audio_io.py list        Geräte/Anschlüsse anzeigen
"""
import json, os, pathlib, subprocess, sys

ROOT = pathlib.Path(__file__).resolve().parent.parent
CFG = ROOT / "config" / "audio.json"
SC = os.environ.get("SC80_JACK_NAME", "SuperCollider")
SC_EXACT = "SC80_JACK_NAME" in os.environ
MON = (23, 24)


class PW:
    name = "pw"

    def snapshot(self):
        raw = subprocess.run(["pw-dump"], capture_output=True, text=True, timeout=6).stdout
        nodes, ports, links, default = {}, {}, [], ""
        for o in json.loads(raw):
            t, info = o.get("type", ""), o.get("info") or {}
            pr = info.get("props") or {}
            if t.endswith(":Node"):
                nodes[o["id"]] = {"name": pr.get("node.name", str(o["id"])),
                                  "label": pr.get("node.description") or pr.get("node.nick") or pr.get("application.name") or pr.get("node.name", ""),
                                  "cls": pr.get("media.class", "")}
            elif t.endswith(":Port"):
                if "midi" in str(pr.get("format.dsp", "")):
                    continue
                ports[o["id"]] = {"node": pr.get("node.id"), "port": pr.get("port.name", ""),
                                  "dir": "out" if info.get("direction", pr.get("port.direction")) in ("output", "out") else "in",
                                  "monitor": str(pr.get("port.monitor", "")).lower() == "true", "pid": pr.get("port.id", 0)}
            elif t.endswith(":Link"):
                links.append((info.get("output-port-id"), info.get("input-port-id")))
            elif t.endswith(":Metadata") and (o.get("props") or {}).get("metadata.name") == "default":
                for m in o.get("metadata") or []:
                    if m.get("key") == "default.audio.sink" and isinstance(m.get("value"), dict):
                        default = m["value"].get("name", "")
        out = []
        for pid, p in sorted(ports.items(), key=lambda kv: (kv[1]["node"] or 0, kv[1]["pid"])):
            n = nodes.get(p["node"])
            if n:
                p["full"] = f'{n["name"]}:{p["port"]}'
                out.append({"id": p["full"], "node": n["name"], "label": n["label"], "cls": n["cls"], "port": p["port"],
                            "dir": p["dir"], "monitor": p["monitor"]})
        lk = [[ports[a]["full"], ports[b]["full"]] for a, b in links if a in ports and b in ports and "full" in ports[a] and "full" in ports[b]]
        return {"ports": out, "links": lk, "default": default}

    def connect(self, a, b):
        subprocess.run(["pw-link", a, b], capture_output=True, timeout=4)

    def disconnect(self, a, b):
        subprocess.run(["pw-link", "-d", a, b], capture_output=True, timeout=4)


class Jack:
    name = "jack"

    def __init__(self):
        import jack
        self.c = jack.Client("sc80-pult", no_start_server=True)

    def snapshot(self):
        out, lk = [], []
        for p in self.c.get_ports(is_audio=True):
            node, _, port = p.name.partition(":")
            out.append({"id": p.name, "node": node, "label": node, "port": port, "dir": "out" if p.is_output else "in",
                        "cls": ("Audio/Source" if p.is_output else "Audio/Sink") if p.is_physical else "", "monitor": False})
            if p.is_output:
                lk += [[p.name, q.name] for q in self.c.get_all_connections(p)]
        return {"ports": out, "links": lk, "default": "system"}

    def connect(self, a, b):
        try: self.c.connect(a, b)
        except Exception: pass

    def disconnect(self, a, b):
        try: self.c.disconnect(a, b)
        except Exception: pass


def backend(mode):
    if mode == "jack":
        return Jack()
    if mode == "pw":
        return PW()
    return None


def load_cfg(mode):
    if CFG.exists():
        try:
            return json.loads(CFG.read_text())
        except Exception:
            pass
    return {"manage": mode == "pw", "main": {"node": "", "offset": 0}, "monitor": {"node": "@default" if mode == "pw" else ""}, "inputs": {}}


def save_cfg(d):
    cfg = {"manage": bool(d.get("manage", True)),
           "main": {"node": str((d.get("main") or {}).get("node", "")), "offset": max(0, int((d.get("main") or {}).get("offset", 0)))},
           "monitor": {"node": str((d.get("monitor") or {}).get("node", ""))},
           "inputs": {str(int(k)): str(v) for k, v in (d.get("inputs") or {}).items() if v}}
    CFG.write_text(json.dumps(cfg, indent=1, ensure_ascii=False))
    return cfg


def find_sc(snap):
    """Name des Engine-Clients: „SuperCollider“ oder – nach Neustarts/bei Zweitinstanzen – „SuperCollider-NN“ (der jüngste)."""
    global SC
    if not SC_EXACT:
        names = [p["node"] for p in snap["ports"] if p["node"].startswith("SuperCollider") and p["port"] == f"out_{MON[1]}"]
        if names:
            SC = names[-1]
    return SC


def view(snap):
    """Für das Pult: Geräte (Senken) und Quellen gruppiert."""
    find_sc(snap)
    sinks, sources = {}, {}
    for p in snap["ports"]:
        if p["node"].startswith("SuperCollider"):
            continue
        if p["dir"] == "in" and p["cls"] == "Audio/Sink":
            sinks.setdefault(p["node"], {"node": p["node"], "label": p["label"], "ports": []})["ports"].append(p["id"])
        if p["dir"] == "out" and not p["monitor"]:
            kind = "Gerät" if p["cls"] == "Audio/Source" else "Programm"
            sources.setdefault(p["node"], {"node": p["node"], "label": p["label"], "kind": kind, "ports": []})["ports"].append(p["id"])
    return {"sinks": list(sinks.values()), "sources": list(sources.values()), "default": snap["default"],
            "engine": any(p["node"] == SC for p in snap["ports"]),
            "links": [l for l in snap["links"] if l[0].startswith(SC + ":") or l[1].startswith(SC + ":")]}


def desired(cfg, snap, n_spk):
    sinks = {s["node"]: s for s in view(snap)["sinks"]}
    want = []
    main = sinks.get((cfg.get("main") or {}).get("node", ""))
    if main:
        off = int(cfg["main"].get("offset", 0))
        for k, port in enumerate(main["ports"][off:off + n_spk]):
            want.append([f"{SC}:out_{k + 1}", port])
    mn = (cfg.get("monitor") or {}).get("node", "")
    mon = sinks.get(snap["default"] if mn == "@default" else mn)
    if mon and mon["ports"]:
        want.append([f"{SC}:out_{MON[0]}", mon["ports"][0]])
        want.append([f"{SC}:out_{MON[1]}", mon["ports"][min(1, len(mon["ports"]) - 1)]])
    have = {p["id"] for p in snap["ports"]}
    for n, src in (cfg.get("inputs") or {}).items():
        if src in have:
            want.append([src, f"{SC}:in_{n}"])
    return want


def apply(be, cfg, n_spk):
    """Soll/Ist abgleichen. Gibt die Zahl der Änderungen zurück."""
    snap = be.snapshot()
    find_sc(snap)
    if not cfg.get("manage", True) or not any(p["node"] == SC for p in snap["ports"]):
        return 0
    want = desired(cfg, snap, n_spk)
    have = [l for l in snap["links"] if l[0].startswith(SC + ":") or l[1].startswith(SC + ":")]
    n = 0
    for l in have:
        if l not in want:
            be.disconnect(*l); n += 1
    for l in want:
        if l not in have:
            be.connect(*l); n += 1
    return n


if __name__ == "__main__":
    be = backend(sys.argv[2] if len(sys.argv) > 2 else "pw")
    v = view(be.snapshot())
    print("Wiedergabegeräte:")
    for s in v["sinks"]:
        print(f'  {s["label"]}  [{s["node"]}]  {len(s["ports"])} Kanäle' + ("  (Standard)" if s["node"] == v["default"] else ""))
    print("Quellen:")
    for s in v["sources"]:
        print(f'  {s["kind"]}: {s["label"]}  [{s["node"]}]  {", ".join(p.split(":", 1)[1] for p in s["ports"])}')
    print("Engine läuft:", v["engine"], "· Verbindungen:", v["links"])
