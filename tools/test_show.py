#!/usr/bin/env python3
"""Test der Cue-Ebene ohne Engine:  .venv/bin/python tools/test_show.py
Engine und fremde Geräte sind Attrappen (Listen bzw. ein lokaler OSC-Empfänger); MIDI läuft über einen virtuellen Port."""
import asyncio, json, pathlib, shutil, sys, tempfile, time

sys.path.insert(0, str(pathlib.Path(__file__).resolve().parent))
import cues, showio
from pythonosc.dispatcher import Dispatcher
from pythonosc.osc_server import AsyncIOOSCUDPServer
from pythonosc.udp_client import SimpleUDPClient

ROOT = pathlib.Path(__file__).resolve().parent.parent
ok = 0


def check(cond, what):
    global ok
    if not cond:
        raise AssertionError(what)
    ok += 1


async def main():
    loop = asyncio.get_running_loop()
    tmp = pathlib.Path(tempfile.mkdtemp())
    (tmp / "samples").mkdir()
    (tmp / "samples" / "lib").symlink_to(ROOT / "samples" / "lib")
    eng, said, ext = [], [], []
    out = showio.Outputs(lambda t, level="info": said.append(("/show/log", [level, t])))
    r = cues.Runner(tmp, lambda a, b: eng.append((a, list(b))), out, lambda a, b: said.append((a, b)))
    loop.create_task(r.loop())

    # fremdes Gerät (steht für die MA3)
    d = Dispatcher(); d.set_default_handler(lambda a, *x: ext.append((a, list(x))))
    tr, _ = await AsyncIOOSCUDPServer(("127.0.0.1", 18765), d, loop).create_serve_endpoint()
    op = lambda **o: r.command("/show/op", [json.dumps(o)])
    op(op="settings", patch={"patches": [{"id": "ma", "name": "MA3", "host": "127.0.0.1", "port": 18765, "prefix": "gma3"}],
                             "oscIn": 18766, "panicTime": 0.5})

    def add(**c):
        op(op="add", cue=c)
        return r.doc["cues"][-1]["id"]

    idx = json.loads((ROOT / "samples" / "lib" / "index.json").read_text())["sounds"]
    shot = next(k for k, v in idx.items() if v["mode"] == "oneshot")
    loopsnd = next(k for k, v in idx.items() if v["mode"] == "loop")

    a1 = add(type="scene", name="Hafen", scene="hafen", fade=0.2, cont="continue")
    a2 = add(type="ma3", name="Licht 1", patch="ma", cmd="Go+ Sequence 1")
    a3 = add(type="audio", name="Atmo", src="lib:" + loopsnd, gain=-6)
    a4 = add(type="fade", name="Atmo raus", target=a3, gain=-60, time=0.3, stop=True)
    a5 = add(type="wait", name="Pause", time=0.2, cont="follow")
    a6 = add(type="osc", name="OSC", patch="ma", addr="/test/x", args="1 2.5 'zwei worte'")
    g = add(type="group", name="Gruppe", mode="all")
    k1 = add(type="engine", name="Kind 1", addr="/obj/a/gain", args="-3 1", group=g)
    k2 = add(type="audio", name="Kind 2", src="lib:" + shot, group=g, pre=0.1)
    a7 = add(type="memo", name="Ende")
    check([c["number"] for c in r.doc["cues"]] == [str(i) for i in range(1, 11)], "Nummern 1..10")
    check(r.playhead == a1, "Playhead am Anfang")

    # GO 1: Szene + (weiter) MA3-Befehl, Playhead springt hinter die Kette
    r.command("/show/go", [])
    await asyncio.sleep(0.1)
    check(("/scene/load", ["hafen", 0.2]) in eng, "Szene geladen")
    check(ext == [("/gma3/cmd", ["Go+ Sequence 1"])], f"MA3-Befehl per OSC: {ext}")
    check(r.playhead == a3, "Playhead hinter weiter-Kette")

    # GO 2: Audio (Schleife) bleibt aktiv; GO 3: Fade + Stopp des Ziels
    r.command("/show/go", [])
    await asyncio.sleep(0.05)
    check(eng[-1][0] == "/cue/add" and eng[-1][1][0] == f"cue_{a3}", "Audio-Cue angelegt")
    check(a3 in r.active and r.active[a3]["dur"] == -1.0, "Schleife läuft offen")
    r.command("/show/go", [])
    await asyncio.sleep(0.05)
    check((f"/obj/cue_{a3}/gain", [-60.0, 0.3]) in eng, "Fade gesendet")
    await asyncio.sleep(0.45)
    check(a3 not in r.active and a4 not in r.active, "Fade beendet und Ziel angehalten")
    check(any(a == f"/obj/cue_{a3}/remove" for a, _ in eng), "Objekt entfernt")

    # GO 4: Warten, danach folgt OSC von selbst
    ext.clear()
    r.command("/show/go", [])
    check(r.playhead == g, "Playhead hinter folgt-Kette")
    await asyncio.sleep(0.1)
    check(ext == [], "OSC noch nicht")
    await asyncio.sleep(0.25)
    check(ext == [("/test/x", [1, 2.5, "zwei worte"])], f"OSC nach dem Warten: {ext}")

    # GO 5: Gruppe – Kinder zugleich, Einzelton endet von selbst
    r.command("/show/go", [])
    await asyncio.sleep(0.2)
    check(("/obj/a/gain", [-3, 1]) in eng, "Kind 1")
    check(k2 in r.active and g in r.active, "Kind 2 und Gruppe laufen")
    check(r.playhead == a7, "Playhead hinter der Gruppe")
    dur = r.active[k2]["dur"]
    check(dur > 0, "Einzelton hat eine Länge")
    r.command("/show/stop", [g])
    check(k2 not in r.active and g not in r.active, "Gruppe anhalten hält die Kinder an")

    # Alles aus: Mikros bleiben
    r.command("/show/fire", [a3])
    await asyncio.sleep(0.05)
    r.command("/show/panic", [])
    check(not r.active and eng[-1] == ("/panic", [0.5, 1]), f"Panic: {eng[-1]}")

    # Fernsteuerung per OSC (wie QLab)
    await showio.Inputs(r, loop, "127.0.0.1").configure(r.doc["settings"])
    rc = SimpleUDPClient("127.0.0.1", 18766)
    ext.clear()
    rc.send_message("/cue/2/start", [])
    rc.send_message("/playhead/6", [])
    await asyncio.sleep(0.1)
    check(ext == [("/gma3/cmd", ["Go+ Sequence 1"])], "OSC-Fernsteuerung startet Cue 2")
    check(r.playhead == a6, "OSC-Fernsteuerung setzt den Playhead")
    rc.send_message("/go", [])
    await asyncio.sleep(0.1)
    check(ext[-1] == ("/test/x", [1, 2.5, "zwei worte"]), "OSC /go")

    # Bearbeiten: verschieben, löschen, rückgängig
    n = len(r.doc["cues"])
    op(op="move", ids=[g], before=a1)
    check([c["id"] for c in r.doc["cues"]][:3] == [g, k1, k2], "Gruppe zieht mit Kindern um")
    op(op="del", ids=[a7])
    check(len(r.doc["cues"]) == n - 1, "gelöscht")
    r.command("/show/undo", []); r.command("/show/undo", [])
    check([c["id"] for c in r.doc["cues"]][0] == a1 and len(r.doc["cues"]) == n, "zweimal rückgängig")
    op(op="set", id=a2, patch={"cmd": "Off Sequence 1", "type": "audio", "quatsch": 1})
    check(r.cue(a2)["cmd"] == "Off Sequence 1" and r.cue(a2)["type"] == "ma3" and "quatsch" not in r.cue(a2), "set prüft Felder")

    # Fehler halten die Show nicht an
    bad = add(type="osc", name="kaputt", patch="gibtsnicht", addr="/x", cont="continue")
    nxt = add(type="engine", name="danach", addr="/danach")
    r.command("/show/fire", [bad])
    await asyncio.sleep(0.1)
    check(any(a == "/show/log" and b[0] == "err" for a, b in said), "Fehler wird gemeldet")
    check(not r.active, "kaputter Cue bleibt nicht hängen")

    # Backup im Mitlauf: Engine ja, fremde Geräte nein, eigene Bedienung gesperrt
    r.standby = True
    ext.clear(); eng.clear()
    r.command("/show/fire", [a2])
    await asyncio.sleep(0.1)
    check(ext == [], "Mitlauf: eigene Bedienung gesperrt")
    r.command("/show/fire", [a2], mirrored=True); r.command("/show/fire", [a1], mirrored=True)
    await asyncio.sleep(0.1)
    check(ext == [] and ("/scene/load", ["hafen", 0.2]) in eng, "Mitlauf: Engine spielt, MA3 bekommt nichts")
    r.standby = False
    r.command("/show/stop", [])

    # MIDI / MSC über einen virtuellen Port
    if showio.mido:
        try:
            got = []
            vin = showio.mido.open_input("sc80test", virtual=True, callback=got.append)
        except Exception as ex:
            print("MIDI-Test übersprungen:", ex)
        else:
            op(op="settings", patch={"midiOut": "sc80test"})
            m1 = add(type="midi", kind="note_on", ch=2, d1=64, d2=100)
            m2 = add(type="msc", dev=1, cmd="go", cue="12.5", list="3")
            r.command("/show/fire", [m1]); r.command("/show/fire", [m2])
            await asyncio.sleep(0.3)
            check(len(got) == 2 and got[0].type == "note_on" and got[0].channel == 1 and got[0].note == 64, f"MIDI-Note: {got}")
            check(list(got[1].data) == [0x7F, 1, 2, 1, 1] + list(b"12.5") + [0] + list(b"3"), "MSC-Bytes")
            check(showio.msc_parse(got[1].data) == ("go", "12.5"), "MSC lesen")
            vin.close()
    # Eingänge: MIDI-Belegung, Auslöser, MSC, Timecode
    inp = showio.Inputs(r, loop)
    inp.map, inp.mtc_on = {"note 1 60": "go"}, True
    r.command("/show/playhead", [a2]); ext.clear()
    M = showio.mido.Message
    inp.midi_in(M("note_on", channel=0, note=60, velocity=90))
    await asyncio.sleep(0.1)
    check(ext == [("/gma3/cmd", ["Off Sequence 1"])], "MIDI-Note löst GO aus")
    op(op="set", id=a6, patch={"trig": "cc 1 20", "tc": "00:00:10:00"})
    ext.clear()
    inp.midi_in(M("control_change", channel=0, control=20, value=127))
    inp.midi_in(M("sysex", data=showio.msc_bytes(127, "go", "2")))
    await asyncio.sleep(0.1)
    check(sorted(a for a, _ in ext) == ["/gma3/cmd", "/test/x"], f"Cue-Auslöser und MSC GO: {ext}")
    ext.clear()
    for f in (248, 249, 250, 251):
        inp.midi_in(M("sysex", data=[0x7F, 0x7F, 1, 1, 0x20, 0, f // 25, f % 25]))
    await asyncio.sleep(0.1)
    check(ext == [("/test/x", [1, 2.5, "zwei worte"])] and r.tc == "00:00:10:01", f"Timecode-Marke: {ext} {r.tc}")

    # Datei: gespeichert und wieder lesbar
    r.save()
    saved = json.loads((tmp / "shows" / "show.json").read_text())
    check(len(saved["cues"]) == len(r.doc["cues"]) and saved["settings"]["patches"][0]["prefix"] == "gma3", "Show-Datei")
    r2 = cues.Runner(tmp, lambda a, b: None, showio.Outputs(), lambda a, b: None)
    check([c["id"] for c in r2.doc["cues"]] == [c["id"] for c in r.doc["cues"]], "Show wieder geöffnet")
    tr.close()
    shutil.rmtree(tmp)
    print(f"alles in Ordnung ({ok} Prüfungen)")


asyncio.run(main())
