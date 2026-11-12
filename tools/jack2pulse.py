#!/usr/bin/env python3
"""Leitet die Kopfhörer-Vorschau (JACK-Client 'monitor', 2 Eingänge) an PulseAudio/WSLg weiter.
Nötig, weil JACK unter WSL nicht direkt auf die Windows-Ausgabe kann."""
import queue, subprocess, sys, threading
import jack, numpy as np

client = jack.Client("monitor")
ins = [client.inports.register(f"in_{i+1}") for i in range(2)]
q = queue.Queue(maxsize=64)
pacat = subprocess.Popen(["pacat", "--playback", "--raw", "--format=float32le", "--channels=2",
                          f"--rate={client.samplerate}", "--latency-msec=60", "--client-name=Soundscape-80Tage"],
                         stdin=subprocess.PIPE)

@client.set_process_callback
def process(frames):
    buf = np.stack([p.get_array() for p in ins], axis=1).astype(np.float32).tobytes()
    try: q.put_nowait(buf)
    except queue.Full: pass

def writer():
    while True:
        pacat.stdin.write(q.get())

threading.Thread(target=writer, daemon=True).start()
with client:
    print("[jack2pulse] läuft", flush=True)
    threading.Event().wait()
