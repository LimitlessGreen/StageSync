#!/usr/bin/env python3
"""PosiStageNet (PSN v2) – Tracker-Positionen empfangen (OpenFollow u. a.) bzw. zum Testen senden.

  psn.py listen                 empfangene Tracker ausgeben
  psn.py send [--id 1] [--to 127.0.0.1]   Test: ein Tracker läuft im Kreis über die Bühne
                                (--to: direkt an einen Rechner statt Multicast)
Firewall: eingehendes Multicast muss erlaubt sein, z. B.  sudo ufw allow 56565/udp

Die Brücke (tools/bridge.py) nutzt `Listener`, wenn config/tracking.json existiert und "enabled": true:
  {"enabled": true, "group": "236.10.10.10", "port": 56565, "rate": 30,
   "trackers": {"1": 1, "2": 2},            PSN-Tracker-ID -> Mikroport-Nummer (/mic/<n>/pos)
   "origin": [0, 0], "scale": [1, 1], "rotate_deg": 0}     PSN (x, y) -> Engine-Koordinaten (m)
Stand: nach der PSN-Spezifikation gebaut und gegen den eigenen Test-Sender geprüft, noch nicht gegen OpenFollow.
"""
import json, math, pathlib, socket, struct, sys, threading, time

GROUP, PORT = "236.10.10.10", 56565
DATA_PACKET, INFO_PACKET = 0x6755, 0x6756


def chunks(buf):
    off = 0
    while off + 4 <= len(buf):
        hdr = struct.unpack_from("<I", buf, off)[0]
        cid, ln = hdr & 0xFFFF, (hdr >> 16) & 0x7FFF
        yield cid, buf[off + 4:off + 4 + ln]
        off += 4 + ln


def parse(packet):
    """-> {tracker_id: (x, y, z)} aus einem PSN_DATA-Paket (sonst {})."""
    out = {}
    for cid, body in chunks(packet):
        if cid != DATA_PACKET:
            continue
        for sub, data in chunks(body):
            if sub != 0x0001:                      # PSN_DATA_TRACKER_LIST
                continue
            for tid, tdata in chunks(data):
                for field, val in chunks(tdata):
                    if field == 0x0000 and len(val) >= 12:      # PSN_DATA_TRACKER_POS
                        out[tid] = struct.unpack_from("<fff", val)
    return out


def chunk(cid, body, has_sub):
    return struct.pack("<I", cid | (len(body) << 16) | (int(has_sub) << 31)) + body


def build(trackers, frame=0):
    head = chunk(0x0000, struct.pack("<QBBBB", int(time.time() * 1e6) & (2 ** 64 - 1), 2, 0, frame & 255, 1), False)
    tl = b"".join(chunk(tid, chunk(0x0000, struct.pack("<fff", *pos), False), True) for tid, pos in trackers.items())
    return chunk(DATA_PACKET, head + chunk(0x0001, tl, True), True)


def open_socket(group, port):
    s = socket.socket(socket.AF_INET, socket.SOCK_DGRAM, socket.IPPROTO_UDP)
    s.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
    s.bind(("", port))
    s.setsockopt(socket.IPPROTO_IP, socket.IP_ADD_MEMBERSHIP, struct.pack("4sl", socket.inet_aton(group), socket.INADDR_ANY))
    return s


class Listener(threading.Thread):
    """Ruft on_pos(mic_nr, x, y) für konfigurierte Tracker auf (gedrosselt, nur bei Bewegung)."""

    def __init__(self, cfg, on_pos):
        super().__init__(daemon=True)
        self.cfg, self.on_pos = cfg, on_pos
        self.map = {int(k): int(v) for k, v in cfg.get("trackers", {}).items()}
        self.last = {}

    def transform(self, x, y):
        a = math.radians(self.cfg.get("rotate_deg", 0))
        ox, oy = self.cfg.get("origin", [0, 0]); sx, sy = self.cfg.get("scale", [1, 1])
        return ox + sx * (x * math.cos(a) - y * math.sin(a)), oy + sy * (x * math.sin(a) + y * math.cos(a))

    def run(self):
        sock = open_socket(self.cfg.get("group", GROUP), int(self.cfg.get("port", PORT)))
        gap = 1 / float(self.cfg.get("rate", 30))
        while True:
            for tid, (x, y, _z) in parse(sock.recv(2048)).items():
                mic = self.map.get(tid)
                if mic is None:
                    continue
                ex, ey = self.transform(x, y)
                t, lx, ly = self.last.get(tid, (0, 1e9, 1e9))
                now = time.monotonic()
                if now - t >= gap and math.hypot(ex - lx, ey - ly) > 0.02:
                    self.last[tid] = (now, ex, ey)
                    self.on_pos(mic, round(ex, 2), round(ey, 2))


if __name__ == "__main__":
    if len(sys.argv) > 1 and sys.argv[1] == "send":
        tid = int(sys.argv[sys.argv.index("--id") + 1]) if "--id" in sys.argv else 1
        dst = sys.argv[sys.argv.index("--to") + 1] if "--to" in sys.argv else GROUP
        s = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
        s.setsockopt(socket.IPPROTO_IP, socket.IP_MULTICAST_TTL, 1)
        n = 0
        while True:
            a = n / 60 * 0.8
            s.sendto(build({tid: (6 * math.cos(a), -4 + 2.5 * math.sin(a), 1.6)}, n), (dst, PORT))
            n += 1; time.sleep(1 / 60)
    else:
        sock = open_socket(GROUP, PORT)
        print(f"höre auf {GROUP}:{PORT} …")
        while True:
            t = parse(sock.recv(2048))
            if t:
                print("  ".join(f"#{k}: {v[0]:6.2f} {v[1]:6.2f} {v[2]:5.2f}" for k, v in sorted(t.items())))
