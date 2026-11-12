#!/usr/bin/env python3
"""Showrunner: Verbindungen zu fremden Geräten.

Ausgänge  OSC (Patches aus den Show-Einstellungen) · grandMA3-Kommandozeile über OSC (/<prefix>/cmd "Go+ Sequence 1")
          MIDI (Note, Controller, Programmwechsel) · MIDI Show Control
Eingänge  OSC-Fernsteuerung (Port aus den Einstellungen, Vorgabe 53000 – Adressen wie bei QLab):
            /go · /stop · /panic · /next · /prev · /cue/<nr>/start · /cue/<nr>/stop · /playhead/<nr>
          MIDI: Belegung für GO/Stopp/… und Auslöser je Cue ("note 1 60", "cc 1 20", "pc 1 5")
          MIDI Show Control (GO, STOP, ALL_OFF) · MIDI-Timecode (Cues mit Timecode-Marke)
"""
import asyncio

from pythonosc.dispatcher import Dispatcher
from pythonosc.osc_server import AsyncIOOSCUDPServer
from pythonosc.udp_client import SimpleUDPClient

try:
    import mido
except Exception:                                   # ohne MIDI weiterlaufen
    mido = None

MSC_CMD = {"go": 1, "stop": 2, "resume": 3, "timed_go": 4, "load": 5, "set": 6, "fire": 7, "all_off": 8,
           "restore": 9, "reset": 10, "go_off": 11}
MSC_NAME = {v: k for k, v in MSC_CMD.items()}
MTC_FPS = (24, 25, 30, 30)


def msc_bytes(dev, cmd, cue="", lst=""):
    """MSC-SysEx ohne F0/F7: 7F <Gerät> 02 <Format 01 = Licht> <Befehl> <Cue> 00 <Liste>"""
    data = [0x7F, int(dev) & 0x7F, 0x02, 0x01, MSC_CMD[cmd]]
    if cue:
        data += list(str(cue).encode("ascii", "ignore"))
        if lst:
            data += [0] + list(str(lst).encode("ascii", "ignore"))
    return data


def msc_parse(data):
    """SysEx-Daten -> (Befehl, Cue-Nummer) oder None"""
    d = list(data)
    if len(d) < 5 or d[0] != 0x7F or d[2] != 0x02:
        return None
    cue = bytes(d[5:]).split(b"\x00")[0].decode("ascii", "ignore")
    return MSC_NAME.get(d[4]), cue


def port_names():
    if mido is None:
        return {"in": [], "out": []}
    try:
        return {"in": sorted(set(mido.get_input_names())), "out": sorted(set(mido.get_output_names()))}
    except Exception:
        return {"in": [], "out": []}


def _find(names, part):
    part = part.strip().lower()
    return next((n for n in names if part and part in n.lower()), None)


class Outputs:
    def __init__(self, log=lambda text, level="info": print(text)):
        self.log = log
        self.patches, self.clients = {}, {}
        self.midi_name, self.midi_port, self.midi_want = "", None, ""
        self.sent = 0

    def configure(self, s):
        pats = {p["id"]: p for p in s.get("patches", [])}
        if pats != self.patches:
            self.patches, self.clients = pats, {}
        want = s.get("midiOut", "")
        if want != self.midi_want:
            self.midi_want = want
            self._open_midi()

    def _open_midi(self):
        if self.midi_port:
            try:
                self.midi_port.close()
            except Exception:
                pass
        self.midi_port, self.midi_name = None, ""
        if not self.midi_want or mido is None:
            return
        name = _find(port_names()["out"], self.midi_want)
        if not name:
            return self.log(f"MIDI-Ausgang „{self.midi_want}“ nicht gefunden", "warn")
        try:
            self.midi_port, self.midi_name = mido.open_output(name), name
        except Exception as ex:
            self.log(f"MIDI-Ausgang {name}: {ex}", "err")

    def status(self):
        return {"midiOut": self.midi_name, "sent": self.sent}

    def _client(self, pid):
        p = self.patches.get(pid)
        if not p:
            raise ValueError(f"Ziel „{pid or '–'}“ ist nicht eingerichtet (Show → Einstellungen → Ziele)")
        if pid not in self.clients:
            self.clients[pid] = SimpleUDPClient(p["host"], p["port"])
        return self.clients[pid], p

    def osc(self, pid, addr, args):
        if not addr.startswith("/"):
            raise ValueError("OSC-Adresse muss mit / beginnen")
        self._client(pid)[0].send_message(addr, args)
        self.sent += 1

    def ma3(self, pid, cmd):
        if not cmd.strip():
            raise ValueError("MA3-Befehl ist leer")
        cl, p = self._client(pid)
        cl.send_message(("/" + p["prefix"] if p.get("prefix") else "") + "/cmd", [cmd])
        self.sent += 1

    def _send(self, msg):
        if self.midi_port is None:
            self._open_midi()
        if self.midi_port is None:
            raise ValueError("kein MIDI-Ausgang gewählt oder gefunden (Show → Einstellungen)")
        self.midi_port.send(msg)
        self.sent += 1

    def midi(self, kind, ch, d1, d2):
        ch, d1, d2 = max(0, min(15, int(ch) - 1)), int(d1) & 0x7F, int(d2) & 0x7F
        if kind in ("note_on", "note_off"):
            m = mido.Message(kind, channel=ch, note=d1, velocity=d2)
        elif kind == "cc":
            m = mido.Message("control_change", channel=ch, control=d1, value=d2)
        elif kind == "pc":
            m = mido.Message("program_change", channel=ch, program=d1)
        else:
            raise ValueError(f"MIDI-Art unbekannt: {kind}")
        self._send(m)

    def msc(self, dev, cmd, cue, lst):
        if cmd not in MSC_CMD:
            raise ValueError(f"MSC-Befehl unbekannt: {cmd}")
        self._send(mido.Message("sysex", data=msc_bytes(dev, cmd, cue, lst)))


class Inputs:
    """Fernsteuerung. runner: cues.Runner (on_remote, on_trigger, on_timecode)."""

    def __init__(self, runner, loop, host="0.0.0.0"):
        self.r, self.loop, self.host = runner, loop, host
        self.osc_port, self.osc_tr = 0, None
        self.midi_want, self.midi_port, self.midi_name = "", None, ""
        self.map, self.msc_on, self.mtc_on = {}, True, False
        self._qf = [0] * 8

    async def configure(self, s):
        port = int(s.get("oscIn") or 0)
        if port != self.osc_port:
            if self.osc_tr:
                self.osc_tr.close(); self.osc_tr = None
            self.osc_port = port
            if port:
                d = Dispatcher()
                d.set_default_handler(self._osc)
                try:
                    self.osc_tr, _ = await AsyncIOOSCUDPServer((self.host, port), d, self.loop).create_serve_endpoint()
                except OSError as ex:
                    self.r.log(f"OSC-Fernsteuerung Port {port}: {ex}", "err")
        self.map = {" ".join(v.split()).lower(): k for k, v in (s.get("midiMap") or {}).items() if v.strip()}
        self.msc_on, self.mtc_on = bool(s.get("mscIn", True)), bool(s.get("mtcIn", False))
        want = s.get("midiIn", "")
        if want != self.midi_want:
            self.midi_want = want
            if self.midi_port:
                try:
                    self.midi_port.close()
                except Exception:
                    pass
            self.midi_port, self.midi_name = None, ""
            name = _find(port_names()["in"], want) if mido else None
            if want and not name:
                self.r.log(f"MIDI-Eingang „{want}“ nicht gefunden", "warn")
            if name:
                try:
                    self.midi_port = mido.open_input(name, callback=lambda m: self.loop.call_soon_threadsafe(self.midi_in, m))
                    self.midi_name = name
                except Exception as ex:
                    self.r.log(f"MIDI-Eingang {name}: {ex}", "err")

    def _osc(self, addr, *args):
        p = [x for x in addr.split("/") if x]
        if not p:
            return
        if p[0] in ("go", "stop", "panic", "next", "prev") and len(p) == 1:
            self.r.on_remote(p[0])
        elif p[0] == "cue" and len(p) == 3 and p[2] in ("start", "go", "stop"):
            self.r.on_remote("stopcue" if p[2] == "stop" else "start", p[1])
        elif p[0] == "playhead" and len(p) == 2:
            self.r.on_remote("playhead", p[1])

    def midi_in(self, m):
        key = None
        if m.type == "note_on" and m.velocity > 0:
            key = f"note {m.channel + 1} {m.note}"
        elif m.type == "control_change" and m.value > 0:
            key = f"cc {m.channel + 1} {m.control}"
        elif m.type == "program_change":
            key = f"pc {m.channel + 1} {m.program}"
        elif m.type == "sysex":
            d = list(m.data)
            if len(d) >= 8 and d[0] == 0x7F and d[2] == 0x01 and d[3] == 0x01:      # Timecode, volle Meldung
                if self.mtc_on:
                    self._tc(d[4] & 0x1F, d[5], d[6], d[7], (d[4] >> 5) & 3)
                return
            got = msc_parse(d) if self.msc_on else None
            if got:
                cmd, cue = got
                if cmd in ("go", "fire", "timed_go"):
                    self.r.on_remote("start", cue) if cue else self.r.on_remote("go")
                elif cmd == "stop":
                    self.r.on_remote("stopcue", cue) if cue else self.r.on_remote("stop")
                elif cmd == "all_off":
                    self.r.on_remote("panic")
            return
        elif m.type == "quarter_frame":
            if not self.mtc_on:
                return
            self._qf[m.frame_type] = m.frame_value
            if m.frame_type == 7:
                q = self._qf
                self._tc((q[7] & 1) << 4 | q[6], q[5] << 4 | q[4], q[3] << 4 | q[2], q[1] << 4 | q[0], (q[7] >> 1) & 3)
            return
        if key is None:
            return
        if key in self.map:
            self.r.on_remote(self.map[key])
        self.r.on_trigger(key)

    def _tc(self, h, mi, s, f, rate):
        fps = MTC_FPS[rate]
        frames = ((h * 60 + mi) * 60 + s) * 25 + round(f * 25 / fps)      # Marken zählen in 25 Bildern/s
        self.r.on_timecode(frames, f"{h:02d}:{mi:02d}:{s:02d}:{f:02d}")
