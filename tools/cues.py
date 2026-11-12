#!/usr/bin/env python3
"""Showrunner: Cue-Listen über der Soundscape-Engine (Vorbild QLab).

Läuft in der Brücke (tools/bridge.py) auf dem Show-Rechner – nicht im Browser. Dadurch sehen alle Bedienplätze
(Laptop, Tablet, Handy) denselben Stand, die Show läuft ohne offenen Browser weiter und ein Backup-Rechner kann mitlaufen.

Show-Datei  shows/<name>.json   {"name", "next", "settings", "cues": [...]}   (wird bei jeder Änderung gespeichert)
Cue         {"id", "type", "number", "name", "notes", "pre", "cont", "armed", "color", "group", "tc", "trig", …}
            cont:  none | continue (nächster Cue startet mit) | follow (nächster Cue startet, wenn dieser fertig ist)
Cue-Arten   audio   Klang aus der Bibliothek als Objekt im Raum      src x y gain fadeIn width
            scene   Soundscape-Szene laden                            scene fade
            fade    Pegel fahren (Ziel: Cue, Objekt oder "master")    target obj gain time stop
            stop    Cue anhalten (ohne Ziel: alle)                    target time
            engine  beliebiger Befehl an die Engine                   addr args
            seq     aufgezeichneten Ablauf starten                    seq
            osc     OSC an ein fremdes Gerät                          patch addr args
            ma3     Kommandozeile der grandMA3 (über OSC)             patch cmd
            midi    Note / Controller / Programmwechsel               kind ch d1 d2
            msc     MIDI Show Control                                 dev cmd cue list
            wait · memo · group (mode all | first) · start (target) · goto (target)
Befehle     /show/go · /show/fire id · /show/stop [id] · /show/panic · /show/playhead id · /show/next · /show/prev
            /show/op json · /show/undo · /show/open name · /show/new name · /show/saveas name · /show/delete name
Meldungen   /show/doc json · /show/state json · /show/list namen… · /show/log stufe text
"""
import asyncio, json, os, pathlib, re, shlex, time

CONT = ("none", "continue", "follow")
DEFAULTS = {
    "audio": {"src": "", "x": 0.0, "y": -4.0, "gain": 0.0, "fadeIn": 0.05, "width": 0.0},
    "scene": {"scene": "", "fade": 3.0},
    "fade": {"target": "", "obj": "", "gain": -60.0, "time": 5.0, "stop": True},
    "stop": {"target": "", "time": 2.0},
    "engine": {"addr": "", "args": ""},
    "seq": {"seq": ""},
    "osc": {"patch": "", "addr": "", "args": ""},
    "ma3": {"patch": "", "cmd": ""},
    "midi": {"kind": "note_on", "ch": 1, "d1": 60, "d2": 127},
    "msc": {"dev": 127, "cmd": "go", "cue": "", "list": ""},
    "wait": {"time": 5.0},
    "memo": {},
    "group": {"mode": "all"},
    "start": {"target": ""},
    "goto": {"target": ""},
}
COMMON = {"number": "", "name": "", "notes": "", "pre": 0.0, "cont": "none", "armed": True, "color": "", "group": "",
          "tc": "", "trig": ""}
SETTINGS = {
    "panicTime": 3.0,
    "patches": [],                       # {"id", "name", "host", "port", "prefix"}  (prefix nur für MA3: /<prefix>/cmd)
    "midiOut": "", "midiIn": "",         # Teil des Portnamens
    "oscIn": 53000,                      # Fernsteuerung per OSC (0 = aus)
    "midiMap": {"go": "", "stop": "", "panic": "", "next": "", "prev": ""},   # z. B. "note 1 60", "cc 1 20", "pc 1 5"
    "mscIn": True, "mtcIn": False,
}
NAME_RE = re.compile(r"[A-Za-z0-9_\-]{1,40}")


def parse_args(text):
    """"1 2.5 hallo 'zwei worte'" -> [1, 2.5, "hallo", "zwei worte"]"""
    out = []
    try:
        parts = shlex.split(str(text))
    except ValueError:
        parts = str(text).split()
    for p in parts:
        try:
            out.append(int(p))
        except ValueError:
            try:
                out.append(float(p))
            except ValueError:
                out.append(p)
    return out


def tc_frames(text, fps=25):
    """"hh:mm:ss:ff" -> Frames (oder None)"""
    m = re.fullmatch(r"\s*(\d+):(\d+):(\d+)[:;.](\d+)\s*", str(text or ""))
    if not m:
        return None
    h, mi, s, f = map(int, m.groups())
    return ((h * 60 + mi) * 60 + s) * fps + f


def clean_cue(c):
    """Unbekannte Felder verwerfen, Typen richten. Wirft ValueError."""
    t = c.get("type")
    if t not in DEFAULTS:
        raise ValueError(f"Cue-Art unbekannt: {t}")
    out = {"id": str(c["id"]), "type": t}
    for k, d in {**COMMON, **DEFAULTS[t]}.items():
        v = c.get(k, d)
        if isinstance(d, bool):
            v = bool(v)
        elif isinstance(d, int):
            v = int(float(v or 0))
        elif isinstance(d, float):
            v = float(v or 0)
        else:
            v = str(v if v is not None else "")[:2000]
        out[k] = v
    if out["cont"] not in CONT:
        out["cont"] = "none"
    out["pre"] = max(0.0, out["pre"])
    return out


class Runner:
    def __init__(self, root, send_engine, outputs, broadcast):
        self.root = pathlib.Path(root)
        self.dir = pathlib.Path(os.environ.get("SHOW_DIR") or self.root / "shows")      # SHOW_DIR: Zweitinstanz zum Testen
        self.dir.mkdir(parents=True, exist_ok=True)
        self.send_engine = send_engine          # (addr, args)
        self.out = outputs                      # showio.Outputs
        self.broadcast = broadcast              # (addr, args) -> an alle Bedienplätze
        self.on_command = lambda addr, args: None    # Spiegelung zum Backup
        self.on_doc = lambda: None
        self.doc = None
        self.playhead = ""
        self.active = {}                        # id -> {"state", "t0", "pre", "dur", "task"}
        self.undo = []
        self.standby = False                    # Backup im Mitlauf: keine Ausgabe an fremde Geräte
        self.role = "main"
        self.peers = []
        self.master = 0.0
        self.tc = ""
        self._tc_last = None
        self._save_h = None
        self._dur_cache = {}
        self._aux = {}                          # Nebenaufgaben laufender Cues (Master-Fade)
        self._state_dirty = True
        cur = self.dir / ".current"
        name = "show"
        if cur.exists():
            try:
                name = json.loads(cur.read_text()).get("current", name)
            except Exception:
                pass
        self.open(name, create=True)

    # ------------------------------------------------------------ Datei
    def names(self):
        return sorted(p.stem for p in self.dir.glob("*.json"))

    def path(self, name):
        if not NAME_RE.fullmatch(name):
            raise ValueError("Name: nur Buchstaben, Ziffern, _ und - (max. 40)")
        return self.dir / f"{name}.json"

    def open(self, name, create=False):
        p = self.path(name)
        if p.exists():
            d = json.loads(p.read_text())
        elif create:
            d = {}
        else:
            raise ValueError(f"Show „{name}“ gibt es nicht")
        self.stop_all(0.1)
        self.doc = self._normalize(d, name)
        self.playhead = self.doc["cues"][0]["id"] if self.doc["cues"] else ""
        self.undo.clear()
        (self.dir / ".current").write_text(json.dumps({"current": name}))
        self._changed(save=not p.exists())

    def _normalize(self, d, name):
        s = {**SETTINGS, **(d.get("settings") or {})}
        s["midiMap"] = {**SETTINGS["midiMap"], **(s.get("midiMap") or {})}
        cues, seen = [], set()
        for c in d.get("cues", []):
            try:
                c = clean_cue(c)
            except (ValueError, KeyError):
                continue
            if c["id"] not in seen:
                seen.add(c["id"]); cues.append(c)
        return {"name": name, "next": int(d.get("next", len(cues) + 1)), "settings": s, "cues": cues}

    def load_doc(self, d):
        """Stand vom Hauptrechner übernehmen (Backup)."""
        name = d.get("name", "show")
        keep = self.playhead
        self.doc = self._normalize(d, name)
        self.playhead = keep if self.cue(keep) else (self.doc["cues"][0]["id"] if self.doc["cues"] else "")
        self._changed()

    def _changed(self, save=True):
        self.out.configure(self.doc["settings"])
        self.broadcast("/show/doc", [json.dumps(self.doc, ensure_ascii=False)])
        self.broadcast("/show/list", self.names() or [self.doc["name"]])
        self._state_dirty = True
        self.on_doc()
        if save:
            self._save_soon()

    def _save_soon(self):
        try:
            loop = asyncio.get_running_loop()
        except RuntimeError:
            return self.save()
        if self._save_h:
            self._save_h.cancel()
        self._save_h = loop.call_later(0.4, self.save)

    def save(self):
        self._save_h = None
        p = self.path(self.doc["name"])
        tmp = p.with_suffix(".tmp")
        tmp.write_text(json.dumps(self.doc, indent=1, ensure_ascii=False))
        tmp.replace(p)

    # ------------------------------------------------------------ Zugriff
    def cue(self, cid):
        return next((c for c in self.doc["cues"] if c["id"] == cid), None)

    def by_number(self, num):
        return next((c for c in self.doc["cues"] if c["number"] == str(num)), None)

    def index(self, cid):
        return next((i for i, c in enumerate(self.doc["cues"]) if c["id"] == cid), -1)

    def children(self, gid):
        return [c for c in self.doc["cues"] if c["group"] == gid]

    def _in_all_group(self, c):
        g = self.cue(c["group"]) if c["group"] else None
        return bool(g and g["type"] == "group" and g["mode"] == "all")

    def next_after(self, cid):
        """Nächster Cue in Listenreihenfolge; Kinder einer „alle zugleich“-Gruppe werden übersprungen."""
        cues = self.doc["cues"]
        i = self.index(cid)
        if i < 0:
            return None
        for c in cues[i + 1:]:
            if not self._in_all_group(c):
                return c
        return None

    def prev_before(self, cid):
        cues = self.doc["cues"]
        i = self.index(cid)
        for c in reversed(cues[:max(i, 0)]):
            if not self._in_all_group(c):
                return c
        return None

    def log(self, text, level="info"):
        print(f"[show] {text}")
        self.broadcast("/show/log", [level, text])

    # ------------------------------------------------------------ Bearbeiten
    def op(self, o):
        before = json.dumps(self.doc, ensure_ascii=False)
        cues = self.doc["cues"]
        kind = o.get("op")
        if kind == "add":
            c = dict(o.get("cue") or {})
            c["id"] = f"c{self.doc['next']}"
            self.doc["next"] += 1
            if not c.get("number"):
                nums = [float(x["number"]) for x in cues if re.fullmatch(r"\d+(\.\d+)?", x["number"])]
                c["number"] = str(int(max(nums, default=0)) + 1)
            c = clean_cue(c)
            i = self.index(o.get("after", ""))
            if i >= 0 and not c["group"]:          # hinter einer Gruppe: hinein, sonst auf die Ebene des Vorgängers
                c["group"] = cues[i]["id"] if cues[i]["type"] == "group" else cues[i]["group"]
            cues.insert(i + 1 if i >= 0 else len(cues), c)
            if not self.playhead:
                self.playhead = c["id"]
            self.broadcast("/show/added", [c["id"], str(o.get("tag", ""))])
        elif kind == "set":
            c = self.cue(o.get("id", ""))
            if not c:
                raise ValueError("Cue gibt es nicht mehr")
            new = clean_cue({**c, **(o.get("patch") or {}), "id": c["id"], "type": c["type"]})
            if new["group"] == new["id"] or (new["group"] and not self.cue(new["group"])):
                new["group"] = ""
            c.clear(); c.update(new)
        elif kind == "del":
            ids = set(o.get("ids") or [])
            for cid in ids:
                self.stop(cid, 0.3)
            if self.playhead in ids:
                nx = self.next_after(self.playhead)
                while nx and nx["id"] in ids:
                    nx = self.next_after(nx["id"])
                self.playhead = nx["id"] if nx else ""
            self.doc["cues"] = [c for c in cues if c["id"] not in ids]
            for c in self.doc["cues"]:
                if c["group"] in ids:
                    c["group"] = ""
        elif kind == "move":                     # {"ids": [...], "before": id | ""}  ("" = ans Ende)
            ids = [i for i in (o.get("ids") or []) if self.cue(i)]
            for gid in list(ids):                # Gruppe nimmt ihre Kinder mit
                ids += [c["id"] for c in self.children(gid) if c["id"] not in ids]
            if o.get("before") in ids:
                return
            moving = [c for c in cues if c["id"] in ids]
            rest = [c for c in cues if c["id"] not in ids]
            i = next((k for k, c in enumerate(rest) if c["id"] == o.get("before")), len(rest))
            if "group" in o:
                top = [c for c in moving if c["group"] not in ids]
                for c in top:
                    c["group"] = o["group"] if (self.cue(o["group"]) and o["group"] not in ids) else ""
            self.doc["cues"] = rest[:i] + moving + rest[i:]
        elif kind == "settings":
            s = {**self.doc["settings"], **(o.get("patch") or {})}
            s["panicTime"] = max(0.0, float(s["panicTime"]))
            s["oscIn"] = int(s["oscIn"] or 0)
            pats = []
            for p in s.get("patches") or []:
                pid = re.sub(r"[^A-Za-z0-9_]", "", str(p.get("id", ""))) or f"p{len(pats) + 1}"
                pats.append({"id": pid, "name": str(p.get("name", pid))[:40], "host": str(p.get("host", "127.0.0.1"))[:80],
                             "port": int(p.get("port") or 8000), "prefix": str(p.get("prefix", "")).strip("/")[:40]})
            s["patches"] = pats
            s["midiMap"] = {k: str((s.get("midiMap") or {}).get(k, ""))[:30] for k in SETTINGS["midiMap"]}
            self.doc["settings"] = s
        elif kind == "renumber":
            n = 1
            for c in cues:
                if not self._in_all_group(c):
                    c["number"] = str(n); n += 1
        else:
            raise ValueError(f"unbekannte Änderung {kind}")
        self.undo.append(before)
        del self.undo[:-60]
        self._changed()

    def undo_last(self):
        if not self.undo:
            return
        d = json.loads(self.undo.pop())
        self.doc = self._normalize(d, self.doc["name"])
        if not self.cue(self.playhead):
            self.playhead = self.doc["cues"][0]["id"] if self.doc["cues"] else ""
        self._changed()

    # ------------------------------------------------------------ Befehle (von Bedienplätzen, OSC, MIDI, Hauptrechner)
    TRANSPORT = ("/show/go", "/show/fire", "/show/stop", "/show/panic", "/show/playhead", "/show/next", "/show/prev")

    def command(self, addr, args, mirrored=False):
        if addr in self.TRANSPORT:
            if self.standby and not mirrored:
                return self.log("Backup läuft im Mitlauf – Bedienung am Hauptrechner (oder „Übernehmen“)", "warn")
            if not mirrored:
                self.on_command(addr, args)
            a0 = str(args[0]) if args else ""
            if addr == "/show/go":
                self.go()
            elif addr == "/show/fire":
                self.fire(a0)
            elif addr == "/show/stop":
                self.stop(a0, float(args[1]) if len(args) > 1 else 0.3) if a0 else self.stop_all()
            elif addr == "/show/panic":
                self.panic(float(args[0]) if args else None)
            elif addr == "/show/playhead":
                if self.cue(a0):
                    self.playhead = a0
            elif addr == "/show/next":
                nx = self.next_after(self.playhead)
                if nx:
                    self.playhead = nx["id"]
            elif addr == "/show/prev":
                top = [c for c in self.doc["cues"] if not self._in_all_group(c)]
                pv = self.prev_before(self.playhead) if self.playhead else (top[-1] if top else None)   # vom Listenende zurück
                if pv:
                    self.playhead = pv["id"]
            self._state_dirty = True
            return
        if self.standby and not mirrored:
            return self.log("Backup im Mitlauf: Änderungen bitte am Hauptrechner", "warn")
        try:
            if addr == "/show/op":
                self.op(json.loads(args[0]))
            elif addr == "/show/undo":
                self.undo_last()
            elif addr == "/show/open":
                self.open(str(args[0]))
            elif addr == "/show/new":
                if self.path(str(args[0])).exists():
                    raise ValueError("Diese Show gibt es schon")
                self.save(); self.open(str(args[0]), create=True)
            elif addr == "/show/saveas":
                self.path(str(args[0]))
                self.save(); self.doc["name"] = str(args[0]); self.save()
                self.open(str(args[0]))
            elif addr == "/show/delete":
                n = str(args[0])
                if n == self.doc["name"]:
                    raise ValueError("Die geöffnete Show kann nicht gelöscht werden")
                p = self.path(n)
                if p.exists():
                    p.replace(p.with_suffix(".geloescht"))
                self.broadcast("/show/list", self.names())
        except (ValueError, KeyError, IndexError, json.JSONDecodeError) as ex:
            self.log(str(ex) or "Fehler", "err")

    # ------------------------------------------------------------ Abspielen
    def go(self):
        c = self.cue(self.playhead)
        if not c:
            return
        self.fire(c["id"])
        last = c
        if c["type"] == "group" and c["mode"] == "first":
            kids = self.children(c["id"])
            if kids:
                last = kids[0]
        if c["type"] == "goto":
            return
        nx = self.next_after(last["id"])
        while nx and last["cont"] != "none":      # Kette aus „weiter“/„folgt“ überspringen
            last = nx
            nx = self.next_after(last["id"])
        self.playhead = nx["id"] if nx else ""
        self._state_dirty = True

    def fire(self, cid, chain=True):
        c = self.cue(cid)
        if not c:
            return
        if cid in self.active:                    # erneut auslösen = neu starten
            self.stop(cid, 0.05)
        a = {"state": "pre" if c["pre"] > 0 else "run", "t0": time.monotonic(), "pre": c["pre"], "dur": 0.0, "task": None}
        self.active[cid] = a
        a["task"] = asyncio.get_running_loop().create_task(self._run(dict(c), a, chain))
        self._state_dirty = True

    async def _run(self, c, a, chain):
        cid = c["id"]
        try:
            if c["pre"] > 0:
                await asyncio.sleep(c["pre"])
            a["state"], a["t0"] = "run", time.monotonic()
            dur, after = (0.0, None)
            if c["armed"]:
                dur, after = self._action(c)
            a["dur"] = -1.0 if dur is None else dur
            self._state_dirty = True
            if chain and c["cont"] == "continue":
                self._chain(c)
            if dur is None:
                await asyncio.Event().wait()      # läuft, bis jemand anhält
            if dur > 0:
                await asyncio.sleep(dur)
            if after:
                after()
        except asyncio.CancelledError:
            return
        except Exception as ex:                   # ein kaputter Cue darf die Show nicht anhalten
            self.log(f"Cue {c['number']} „{c['name']}“: {ex}", "err")
        if self.active.get(cid) is a:
            del self.active[cid]
        self._state_dirty = True
        if chain and c["cont"] == "follow":
            self._chain(c)

    def _chain(self, c):
        if self._in_all_group(c):
            return
        nx = self.next_after(c["id"])
        if nx:
            self.fire(nx["id"])

    def obj_of(self, cid):
        return f"cue_{cid}"

    def _sound(self, src):
        """(Modus, Dauer in s) eines Klangs aus der Bibliothek."""
        if not src.startswith("lib:"):
            return "synth", None
        sid = src[4:]
        try:
            e = json.loads((self.root / "samples" / "lib" / "index.json").read_text())["sounds"][sid]
        except Exception:
            raise ValueError(f"Klang „{sid}“ fehlt in der Bibliothek")
        key = (sid, e.get("stamp"))
        if key not in self._dur_cache:
            dur = float(e.get("seconds") or 0)
            try:
                import soundfile
                dur = soundfile.info(str(self.root / "samples" / "lib" / e["files"][0])).duration
            except Exception:
                pass
            self._dur_cache[key] = dur
        return e.get("mode", "loop"), self._dur_cache[key]

    def _target_obj(self, c):
        if c.get("obj"):
            return c["obj"]
        t = self.cue(c.get("target", ""))
        if t and t["type"] == "audio":
            return self.obj_of(t["id"])
        return ""

    def _action(self, c):
        """Führt den Cue aus. Rückgabe (Dauer | None = offen, Funktion für danach | None)."""
        t, eng = c["type"], self.send_engine
        if t == "audio":
            if not c["src"]:
                raise ValueError("kein Klang gewählt")
            mode, dur = self._sound(c["src"])
            obj = self.obj_of(c["id"])
            eng("/cue/add", [obj, c["src"], c["x"], c["y"], c["gain"], c["fadeIn"], c["width"]])
            if mode == "oneshot":
                return dur, lambda: eng(f"/obj/{obj}/remove", [0.2])
            return None, None
        if t == "scene":
            if not c["scene"]:
                raise ValueError("keine Szene gewählt")
            eng("/scene/load", [c["scene"], c["fade"]])
            return c["fade"], None
        if t == "fade":
            obj = self._target_obj(c)
            if obj == "master":
                self._aux[c["id"]] = asyncio.get_running_loop().create_task(self._fade_master(c["gain"], c["time"]))
                return c["time"], None
            if not obj:
                raise ValueError("Fade ohne Ziel")
            eng(f"/obj/{obj}/gain", [c["gain"], c["time"]])
            tgt = c.get("target", "")

            def done():
                if c["stop"]:
                    if tgt and tgt in self.active:
                        self.stop(tgt, 0.2)
                    elif c.get("obj"):
                        eng(f"/obj/{obj}/remove", [0.2])
            return c["time"], done
        if t == "stop":
            if c["target"]:
                self.stop(c["target"], c["time"])
            else:
                for cid in [k for k in self.active if k != c["id"]]:
                    self.stop(cid, c["time"])
            return 0.0, None
        if t == "engine":
            if not c["addr"].startswith("/"):
                raise ValueError("Adresse muss mit / beginnen")
            eng(c["addr"], parse_args(c["args"]))
            return 0.0, None
        if t == "seq":
            eng("/seq/run", [c["seq"]])
            return 0.0, None
        if t == "osc":
            self._ext(lambda: self.out.osc(c["patch"], c["addr"], parse_args(c["args"])))
            return 0.0, None
        if t == "ma3":
            self._ext(lambda: self.out.ma3(c["patch"], c["cmd"]))
            return 0.0, None
        if t == "midi":
            self._ext(lambda: self.out.midi(c["kind"], c["ch"], c["d1"], c["d2"]))
            return 0.0, None
        if t == "msc":
            self._ext(lambda: self.out.msc(c["dev"], c["cmd"], c["cue"], c["list"]))
            return 0.0, None
        if t == "wait":
            return c["time"], None
        if t == "group":
            kids = self.children(c["id"])
            if c["mode"] == "first":
                if kids:
                    self.fire(kids[0]["id"])
                return 0.0, None
            for k in kids:
                self.fire(k["id"], chain=False)
            return self._group_wait(kids)
        if t == "start":
            if self.cue(c["target"]):
                self.fire(c["target"])
            return 0.0, None
        if t == "goto":
            if self.cue(c["target"]):
                self.playhead = c["target"]
            return 0.0, None
        return 0.0, None

    def _group_wait(self, kids):
        total = 0.0
        for k in kids:
            d = {"wait": k.get("time"), "fade": k.get("time"), "scene": k.get("fade")}.get(k["type"], 0.0)
            if k["type"] == "audio" and k["armed"]:
                try:
                    mode, sd = self._sound(k["src"])
                except ValueError:
                    mode, sd = "oneshot", 0.0
                if mode != "oneshot":
                    return None, None
                d = sd
            total = max(total, k["pre"] + (d or 0.0))
        return total, None

    def _ext(self, fn):
        """Ausgabe an fremde Geräte – im Mitlauf (Backup) unterdrückt, damit nichts doppelt ankommt."""
        if self.standby:
            return
        fn()

    async def _fade_master(self, to, sec):
        frm, steps = self.master, max(1, int(sec * 20))
        for i in range(steps):
            self.send_engine("/master/gain", [round(frm + (to - frm) * (i + 1) / steps, 2)])
            await asyncio.sleep(sec / steps)

    def stop(self, cid, fade=0.3):
        a = self.active.pop(cid, None)
        if not a:
            return
        a["task"].cancel()
        aux = self._aux.pop(cid, None)
        if aux:
            aux.cancel()
        c = self.cue(cid)
        if c:
            if c["type"] == "audio":
                self.send_engine(f"/obj/{self.obj_of(cid)}/remove", [max(0.02, fade)])
            elif c["type"] == "seq":
                self.send_engine("/seq/stop", [c["seq"]])
            elif c["type"] == "group":
                for k in self.children(cid):
                    self.stop(k["id"], fade)
        self._state_dirty = True

    def stop_all(self, fade=None):
        """Alle Cues anhalten; die Soundscape-Szene bleibt stehen."""
        if self.doc is None:
            return
        fade = self.doc["settings"]["panicTime"] if fade is None else fade
        for cid in list(self.active):
            self.stop(cid, fade)

    def panic(self, fade=None):
        """Alles aus: Cues, Abläufe und Szene ausblenden – die Mikroports bleiben offen."""
        fade = self.doc["settings"]["panicTime"] if fade is None else fade
        self.stop_all(fade)
        self.send_engine("/seq/stop", [])
        self.send_engine("/panic", [fade, 1])

    # ------------------------------------------------------------ Eingänge
    def on_engine(self, addr, args):
        if addr == "/state/meta" and len(args) > 2:
            try:
                self.master = float(args[2])
            except (TypeError, ValueError):
                pass

    def on_remote(self, what, arg=""):
        """Fernsteuerung (OSC, MIDI, MSC): go stop panic next prev · start/stopcue/playhead <Cue-Nummer>"""
        if what in ("go", "stop", "panic", "next", "prev"):
            return self.command("/show/" + what, [])
        c = self.by_number(arg)
        if not c:
            return self.log(f"Fernsteuerung: Cue {arg} gibt es nicht", "warn")
        self.command({"start": "/show/fire", "stopcue": "/show/stop", "playhead": "/show/playhead"}[what], [c["id"]])

    def on_trigger(self, key):
        """MIDI-Auslöser eines einzelnen Cues, z. B. "note 1 60"."""
        for c in self.doc["cues"]:
            if c["trig"] and " ".join(c["trig"].split()).lower() == key:
                self.command("/show/fire", [c["id"]])

    def on_timecode(self, frames, text):
        """Eingehender Timecode: Cues mit Timecode-Marke starten, sobald die Marke überschritten wird."""
        last, self._tc_last, self.tc = self._tc_last, frames, text
        self._state_dirty = True
        if last is None or frames < last or frames - last > 50:      # Sprung/Neustart: nichts nachholen
            return
        for c in self.doc["cues"]:
            f = tc_frames(c["tc"])
            if f is not None and last < f <= frames:
                self.command("/show/fire", [c["id"]])

    # ------------------------------------------------------------ Stand für die Bedienplätze
    def state(self):
        now = time.monotonic()
        act = [{"id": k, "state": a["state"], "el": round(now - a["t0"], 2), "pre": a["pre"], "dur": a["dur"]}
               for k, a in self.active.items()]
        return {"playhead": self.playhead, "active": act, "standby": self.standby, "role": self.role,
                "peers": self.peers, "tc": self.tc, "undo": len(self.undo), "out": self.out.status()}

    def hello(self):
        """Nachrichten für einen neu verbundenen Bedienplatz."""
        return [("/show/doc", [json.dumps(self.doc, ensure_ascii=False)]), ("/show/list", self.names()),
                ("/show/state", [json.dumps(self.state())])]

    async def loop(self):
        n = 0
        while True:
            n += 1
            if self._state_dirty or (self.active and n % 2 == 0) or n % 10 == 0:
                self._state_dirty = False
                self.broadcast("/show/state", [json.dumps(self.state())])
            await asyncio.sleep(0.1)
