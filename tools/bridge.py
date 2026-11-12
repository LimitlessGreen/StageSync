#!/usr/bin/env python3
"""Brücke Browser-Pult <-> SuperCollider-Engine.

HTTP  :8080  liefert ui/ (index.html, js/, classic.html = altes Pult)
             GET  /cfg                                WebSocket-Port, PIN nötig?
             GET  /layout · POST /layout (JSON)       Lautsprecher, Zonen (Bühne/Publikum/Gelände), Hörbezugspunkt;
                                                      die Engine übernimmt live oder startet neu (andere Lautsprecherzahl)
             GET  /audio · POST /audio (JSON)         Wiedergabegeräte und Eingänge (tools/audio_io.py)
             GET  /lib/index.json, /lib/<id>/NN.wav   Klangbibliothek (Vorhören im Pult)
             POST /upload?name=..&mode=..&slice=0|1   Rohdatei im Body -> Import (tools/soundlib.py) -> Engine lädt nach
             POST /libdel?id=..                       Klang aus der Bibliothek entfernen
Zugang: standardmäßig nur von diesem Rechner (127.0.0.1). Im Netz: PULT_HOST=0.0.0.0, dazu PULT_PIN=…
Tracking: PSN-Empfang, wenn config/tracking.json "enabled": true (siehe tools/psn.py)
WS    :8765  JSON {"addr": "/obj/x/gain", "args": [-6, 0.3]}  in beide Richtungen
OSC   -> Engine 127.0.0.1:57120 ; Rückkanal von der Engine auf :57130
Ports über Umgebungsvariablen änderbar (Zweitinstanz zum Testen): SC80_ENGINE_PORT, SC80_BACK_PORT, SC80_WS_PORT,
SC80_HTTP_PORT; SC80_AUDIO = pw | jack | off (Verkabelung)

Showrunner (tools/cues.py, tools/showio.py): Nachrichten /show/… gehen an die Cue-Ebene statt an die Engine.
Backup-Rechner: SHOW_ROLE=backup SHOW_PRIMARY=<Hauptrechner>[:8765] – verbindet sich mit dem Hauptrechner, übernimmt die
Show-Datei, führt jeden Befehl mit aus (eigene Engine, eigene Tonausgabe) und schickt nichts an fremde Geräte. Antwortet
der Hauptrechner nicht mehr, übernimmt das Backup (SHOW_TAKEOVER Sekunden, Vorgabe 2.5).
             GET  /midiports                          MIDI-Ein-/Ausgänge dieses Rechners
"""
import asyncio, functools, http.server, json, os, pathlib, re, shutil, sys, threading, urllib.parse

import websockets
from pythonosc.dispatcher import Dispatcher
from pythonosc.osc_server import AsyncIOOSCUDPServer
from pythonosc.udp_client import SimpleUDPClient

sys.path.insert(0, str(pathlib.Path(__file__).resolve().parent))
import soundlib, psn, audio_io, cues, showio

ROOT = pathlib.Path(__file__).resolve().parent.parent
MAX_UPLOAD = 600 * 1024 * 1024
import_lock = threading.Lock()
HOST = os.environ.get("PULT_HOST", "127.0.0.1")
PIN = os.environ.get("PULT_PIN", "")
ROLES = ("main", "ff", "delay", "surr", "sub")


DEFAULT_ZONES = [
    {"id": "area", "kind": "area", "name": "Gelände", "x": -12.5, "y": -10, "w": 25, "h": 57},
    {"id": "stage", "kind": "stage", "name": "Bühne", "x": -10, "y": -8, "w": 20, "h": 8},
    {"id": "aud", "kind": "audience", "name": "Publikum", "x": -12, "y": 2, "w": 24, "h": 45},
]
LAYOUT = ROOT / "config" / "layout.json"


def read_layout():
    d = json.loads(LAYOUT.read_text()) if LAYOUT.exists() else {"speakers": []}
    d.setdefault("listener", [0, 24])
    d.setdefault("zones", DEFAULT_ZONES)
    return d


def check_zones(zs):
    out, ids = [], set()
    if not isinstance(zs, list) or len(zs) > 40:
        raise ValueError("Zonen: Liste erwartet")
    for i, z in enumerate(zs):
        if z.get("kind") not in ("stage", "audience", "area"):
            raise ValueError("Zone: Art unbekannt")
        zid = re.sub(r"[^A-Za-z0-9_]", "", str(z.get("id") or f"z{i}")) or f"z{i}"
        while zid in ids:
            zid += "x"
        ids.add(zid)
        w, h = abs(float(z["w"])), abs(float(z["h"]))
        if w < 0.5 or h < 0.5:
            raise ValueError("Zone zu klein (mind. 0,5 m)")
        out.append({"id": zid, "kind": z["kind"], "name": str(z.get("name", ""))[:30],
                    "x": round(float(z["x"]), 2), "y": round(float(z["y"]), 2), "w": round(w, 2), "h": round(h, 2)})
    return out


def check_layout(d):
    spk = d.get("speakers")
    if not isinstance(spk, list) or not 1 <= len(spk) <= 22:
        raise ValueError("1 bis 22 Lautsprecher erwartet")
    out, names = [], set()
    for sp in spk:
        n = str(sp.get("name", ""))
        if not re.fullmatch(r"[A-Za-z][A-Za-z0-9_]{0,7}", n) or n in names:
            raise ValueError(f"Name „{n}“ ungültig oder doppelt (Buchstabe + max. 7 Zeichen)")
        if sp.get("role") not in ROLES:
            raise ValueError(f"{n}: Rolle unbekannt")
        names.add(n)
        out.append({"name": n, "x": round(float(sp["x"]), 2), "y": round(float(sp["y"]), 2), "role": sp["role"]})
    if not any(sp["role"] in ("main", "delay", "surr") for sp in out):
        raise ValueError("mindestens ein Lautsprecher mit Rolle main/delay/surr nötig")
    lis = d.get("listener", [0, 24])
    return {"listener": [round(float(lis[0]), 2), round(float(lis[1]), 2)], "speakers": out,
            "zones": check_zones(d.get("zones", DEFAULT_ZONES))}
env = lambda k, d: int(os.environ.get(k, d))
ENGINE = ("127.0.0.1", env("SC80_ENGINE_PORT", 57120))
BACK_PORT, WS_PORT, HTTP_PORT = env("SC80_BACK_PORT", 57130), env("SC80_WS_PORT", 8765), env("SC80_HTTP_PORT", 8080)
AUDIO_MODE = os.environ.get("SC80_AUDIO", "pw")
audio_lock = threading.Lock()
audio_be = None
CACHED = ("/setup/", "/graph/state", "/state/fx", "/state/room")     # letzter Stand für neu verbundene Browser


def audio_backend():
    global audio_be
    if audio_be is None and AUDIO_MODE in ("pw", "jack"):
        audio_be = audio_io.backend(AUDIO_MODE)
    return audio_be


def audio_view():
    be = audio_backend()
    if be is None:
        return {"backend": "off", "cfg": audio_io.load_cfg(AUDIO_MODE), "sinks": [], "sources": [], "engine": False, "links": [], "default": ""}
    with audio_lock:
        v = audio_io.view(be.snapshot())
    return {"backend": be.name, "cfg": audio_io.load_cfg(AUDIO_MODE), "speakers": len(read_layout()["speakers"]), **v}


def audio_loop():
    import time
    while True:
        try:
            be = audio_backend()
            if be is not None:
                with audio_lock:
                    audio_io.apply(be, audio_io.load_cfg(AUDIO_MODE), len(read_layout()["speakers"]))
        except Exception as ex:
            print("Audio-Verkabelung:", ex)
        time.sleep(2)

sc = SimpleUDPClient(*ENGINE)
ROLE = "backup" if os.environ.get("SHOW_ROLE", "main") == "backup" else "main"
PRIMARY = os.environ.get("SHOW_PRIMARY", "")
if PRIMARY and ":" not in PRIMARY:
    PRIMARY += ":8765"
TAKEOVER = float(os.environ.get("SHOW_TAKEOVER", "2.5"))
runner = None                   # cues.Runner
inputs = None                   # showio.Inputs
mirrors: dict = {}              # Backup-Rechner (WebSocket -> Adresse seines Pults)
clients: set = set()
setup_cache: dict = {}          # letzte /setup/*-Nachrichten für neue Browser


class Handler(http.server.SimpleHTTPRequestHandler):
    def log_message(self, *a):
        pass

    def translate_path(self, path):
        clean = urllib.parse.unquote(path.split("?", 1)[0])
        if clean.startswith("/lib/"):                       # Bibliothek liegt außerhalb von ui/
            rel = pathlib.PurePosixPath(clean[5:])
            if ".." in rel.parts:
                return str(ROOT / "ui" / "404")
            return str(soundlib.LIB / rel)
        return super().translate_path(path)

    def end_headers(self):
        self.send_header("Cache-Control", "no-store")
        self.send_header("Access-Control-Allow-Origin", "*")       # Bedienplätze fragen den anderen Rechner nach /cfg
        super().end_headers()

    def reply(self, code, obj):
        body = json.dumps(obj, ensure_ascii=False).encode()
        self.send_response(code)
        self.send_header("Content-Type", "application/json; charset=utf-8")
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)

    def do_GET(self):
        path = self.path.split("?", 1)[0]
        try:
            if path == "/cfg":
                return self.reply(200, {"ws": WS_PORT, "pin": bool(PIN), "role": ROLE,
                                        "standby": bool(runner and runner.standby), "peers": runner.peers if runner else []})
            if path == "/midiports":
                return self.reply(200, showio.port_names())
            if path == "/layout":
                return self.reply(200, read_layout())
            if path == "/audio":
                return self.reply(200, audio_view())
        except Exception as ex:
            return self.reply(500, {"error": str(ex)})
        super().do_GET()

    def do_POST(self):
        url = urllib.parse.urlparse(self.path)
        q = {k: v[0] for k, v in urllib.parse.parse_qs(url.query).items()}
        if PIN and q.get("pin") != PIN:
            return self.reply(403, {"error": "PIN fehlt oder falsch"})
        try:
            if url.path == "/layout":
                n = int(self.headers.get("Content-Length", 0))
                lay = check_layout(json.loads(self.rfile.read(min(n, 200000))))
                old = read_layout()
                sig = lambda d: [(sp["name"], sp["role"]) for sp in d["speakers"]]
                if LAYOUT.exists() and sig(old) != sig(lay):          # Strukturänderung: alte Fassung aufheben
                    shutil.copy(LAYOUT, LAYOUT.with_suffix(".bak.json"))
                LAYOUT.write_text(json.dumps(lay, indent=1, ensure_ascii=False))
                sc.send_message("/layout/reload", [])                 # Engine: live übernehmen oder Neustart
                return self.reply(200, {"ok": True, "restart": sig(old) != sig(lay), "layout": lay})
            if url.path == "/audio":
                n = int(self.headers.get("Content-Length", 0))
                cfg = audio_io.save_cfg(json.loads(self.rfile.read(min(n, 100000))))
                be = audio_backend()
                if be is not None:
                    with audio_lock:
                        audio_io.apply(be, cfg, len(read_layout()["speakers"]))
                return self.reply(200, audio_view())
            if url.path == "/upload":
                n = int(self.headers.get("Content-Length", 0))
                if not 0 < n <= MAX_UPLOAD:
                    return self.reply(413, {"error": "Datei fehlt oder ist zu groß"})
                fname = re.sub(r"[^\w.\-]+", "_", pathlib.PurePosixPath(q.get("file", "upload.wav")).name) or "upload.wav"
                raw = ROOT / "samples" / "raw"
                raw.mkdir(parents=True, exist_ok=True)
                dst = raw / fname
                with open(dst, "wb") as f:
                    left = n
                    while left > 0:
                        chunk = self.rfile.read(min(left, 1 << 20))
                        if not chunk:
                            break
                        f.write(chunk); left -= len(chunk)
                name = q.get("name") or pathlib.Path(fname).stem
                try:
                    with import_lock:
                        sid, e = soundlib.add([dst], name, q.get("mode", "loop"), q.get("slice") == "1",
                                              meta={"license": q.get("license", ""), "author": q.get("author", ""),
                                                    "source": q.get("source", "")})
                except Exception:
                    dst.unlink(missing_ok=True)              # Unbrauchbares nicht in samples/raw liegen lassen
                    raise
                sc.send_message("/lib/rescan", [])
                return self.reply(200, {"id": sid, "src": "lib:" + sid, **e})
            if url.path == "/libdel":
                with import_lock:
                    idx = soundlib.load_index()
                    if idx["sounds"].pop(q.get("id", ""), None) is None:
                        return self.reply(404, {"error": "unbekannt"})
                    shutil.rmtree(soundlib.LIB / q["id"], ignore_errors=True)
                    soundlib.save_index(idx)
                sc.send_message("/lib/rescan", [])
                return self.reply(200, {"ok": True})
            self.reply(404, {"error": "unbekannter Pfad"})
        except Exception as ex:                              # Importfehler lesbar ans Pult
            self.reply(400, {"error": str(ex)})


def serve_http():
    handler = functools.partial(Handler, directory=str(ROOT / "ui"))
    http.server.ThreadingHTTPServer((HOST, HTTP_PORT), handler).serve_forever()


async def broadcast(text):
    for ws in list(clients):
        try:
            await ws.send(text)
        except Exception:
            clients.discard(ws)


def from_engine(loop, addr, *args):
    args = [a.decode() if isinstance(a, bytes) else a for a in args]
    text = json.dumps({"addr": addr, "args": args})
    if addr.startswith(CACHED):
        setup_cache[addr] = text
    if runner:
        runner.on_engine(addr, args)
    loop.create_task(broadcast(text))


async def ws_handler(ws):
    if PIN:                                   # erste Nachricht muss die PIN sein
        try:
            ok = json.loads(await asyncio.wait_for(ws.recv(), 10)).get("pin") == PIN
        except Exception:
            ok = False
        await ws.send(json.dumps({"addr": "/auth/ok" if ok else "/auth/fail", "args": []}))
        if not ok:
            return
    clients.add(ws)
    for text in setup_cache.values():
        await ws.send(text)
    for addr, args in runner.hello():
        await ws.send(json.dumps({"addr": addr, "args": args}))
    sc.send_message("/ui/hello", BACK_PORT)
    try:
        async for raw in ws:
            m = json.loads(raw)
            addr, args = m["addr"], m.get("args", [])
            if addr == "/mirror/hello":                       # ein Backup-Rechner meldet sich an
                clients.discard(ws)
                mirrors[ws] = f"http://{ws.remote_address[0]}:{int(args[0]) if args else HTTP_PORT}"
                set_peers()
                print(f"Backup-Rechner verbunden: {mirrors[ws]}")
                await ws.send(json.dumps({"addr": "/mirror/doc", "args": [json.dumps(runner.doc)]}))
            elif addr == "/show/takeover":
                if ROLE == "backup" and runner.standby:
                    takeover("von Hand übernommen")
            elif addr == "/show/standby":
                if ROLE == "backup" and not runner.standby and PRIMARY:
                    runner.standby = True
                    runner.log("Backup wieder im Mitlauf")
                    asyncio.get_running_loop().create_task(mirror_client())
            elif addr.startswith("/show/"):
                runner.command(addr, args)
            elif not runner.standby:                          # im Mitlauf bedient nur der Hauptrechner
                sc.send_message(addr, args)
                to_mirrors("/mirror/eng", [addr, json.dumps(args)])
    except websockets.ConnectionClosed:
        pass
    finally:
        clients.discard(ws)
        if mirrors.pop(ws, None):
            set_peers()
            runner.log("Backup-Rechner getrennt", "warn")


# ---------------------------------------------------------------- Hauptrechner <-> Backup
def set_peers():
    runner.peers = sorted(set(mirrors.values()))
    runner._state_dirty = True


def to_mirrors(addr, args):
    if not mirrors:
        return
    text = json.dumps({"addr": addr, "args": args})
    loop = asyncio.get_running_loop()
    for ws in list(mirrors):
        loop.create_task(mirror_send(ws, text))


async def mirror_send(ws, text):
    try:
        await ws.send(text)
    except Exception:
        pass


async def mirror_beat():
    while True:
        to_mirrors("/mirror/hb", [runner.playhead])
        await asyncio.sleep(0.5)


def takeover(why):
    runner.standby = False
    runner._state_dirty = True
    runner.log(f"BACKUP AKTIV – {why}", "err")


async def mirror_client():
    """Backup: hängt am Hauptrechner, führt alles mit aus und übernimmt, wenn er verstummt."""
    url, seen = f"ws://{PRIMARY}", False
    host = PRIMARY.rsplit(":", 1)[0]
    runner.peers = [f"http://{host}:{os.environ.get('SHOW_PRIMARY_HTTP', HTTP_PORT)}"]     # Pult des Hauptrechners
    while runner.standby:
        try:
            async with websockets.connect(url, open_timeout=2, max_size=None) as ws:
                if PIN:
                    await ws.send(json.dumps({"pin": PIN}))
                await ws.send(json.dumps({"addr": "/mirror/hello", "args": [HTTP_PORT]}))
                if not seen:
                    runner.log(f"Backup im Mitlauf am Hauptrechner {host}")
                while runner.standby:
                    m = json.loads(await asyncio.wait_for(ws.recv(), TAKEOVER))
                    addr, args = m["addr"], m.get("args", [])
                    if addr == "/mirror/doc":
                        seen = True
                        runner.load_doc(json.loads(args[0]))
                    elif addr == "/mirror/cmd":
                        runner.command(args[0], json.loads(args[1]), mirrored=True)
                    elif addr == "/mirror/eng":
                        sc.send_message(args[0], json.loads(args[1]))
                    elif addr == "/mirror/hb":
                        if not runner.active and args and args[0] != runner.playhead and runner.cue(args[0]):
                            runner.playhead = args[0]; runner._state_dirty = True
                    elif addr == "/auth/fail":
                        runner.log("Backup: PIN stimmt nicht mit dem Hauptrechner überein", "err")
                        await asyncio.sleep(5)
                        break
        except (asyncio.TimeoutError, OSError, websockets.WebSocketException):
            pass
        if not runner.standby:
            return
        if seen:                                              # Verbindung verloren: ein kurzer Versuch, dann übernehmen
            try:
                async with websockets.connect(url, open_timeout=TAKEOVER):
                    continue
            except (asyncio.TimeoutError, OSError, websockets.WebSocketException):
                return takeover("Hauptrechner antwortet nicht")
        await asyncio.sleep(1)


async def hello_loop():
    while True:                 # meldet sich regelmäßig an (Engine-Neustart)
        sc.send_message("/ui/hello", BACK_PORT)
        await asyncio.sleep(2)


async def main():
    loop = asyncio.get_running_loop()
    disp = Dispatcher()
    disp.set_default_handler(functools.partial(from_engine, loop))
    server = AsyncIOOSCUDPServer(("127.0.0.1", BACK_PORT), disp, loop)
    await server.create_serve_endpoint()
    global runner, inputs
    say = lambda addr, args: loop.create_task(broadcast(json.dumps({"addr": addr, "args": args})))
    out = showio.Outputs(lambda text, level="info": runner.log(text, level) if runner else print(text))
    runner = cues.Runner(ROOT, lambda addr, args: sc.send_message(addr, args), out, say)
    runner.role, runner.standby = ROLE, ROLE == "backup" and bool(PRIMARY)
    inputs = showio.Inputs(runner, loop, "127.0.0.1" if HOST == "127.0.0.1" else "0.0.0.0")
    await inputs.configure(runner.doc["settings"])

    def doc_changed():
        loop.create_task(inputs.configure(runner.doc["settings"]))
        to_mirrors("/mirror/doc", [json.dumps(runner.doc)])
    runner.on_doc = doc_changed
    runner.on_command = lambda addr, args: to_mirrors("/mirror/cmd", [addr, json.dumps(args)])
    loop.create_task(runner.loop())
    loop.create_task(mirror_client() if runner.standby else mirror_beat())
    threading.Thread(target=serve_http, daemon=True).start()
    threading.Thread(target=audio_loop, daemon=True).start()
    tcfg = ROOT / "config" / "tracking.json"
    if tcfg.exists():
        cfg = json.loads(tcfg.read_text())
        if cfg.get("enabled"):
            psn.Listener(cfg, lambda mic, x, y: sc.send_message(f"/mic/{mic}/pos", [x, y])).start()
            print(f"Tracking: PSN {cfg.get('group', psn.GROUP)}:{cfg.get('port', psn.PORT)}, Tracker {cfg.get('trackers')}")
    async with websockets.serve(ws_handler, HOST, WS_PORT):
        print(f"Pult: http://{'localhost' if HOST == '127.0.0.1' else HOST}:{HTTP_PORT}" + ("  (PIN aktiv)" if PIN else "")
              + (f"  ·  BACKUP von {PRIMARY}" if runner.standby else ""))
        if HOST != "127.0.0.1":
            import socket
            try:
                with socket.socket(socket.AF_INET, socket.SOCK_DGRAM) as so:
                    so.connect(("10.255.255.255", 1)); ip = so.getsockname()[0]
                print(f"Im Netz: http://{ip}:{HTTP_PORT}   ·   Handy/Tablet: http://{ip}:{HTTP_PORT}/remote.html")
            except OSError:
                pass
        await hello_loop()


if __name__ == "__main__":
    asyncio.run(main())
