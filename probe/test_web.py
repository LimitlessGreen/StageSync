"""Browser-Probe ohne Bildschirm: Pult im Browser starten, Pegel messen, Regler und Befehle prüfen.
Aufruf: ../.venv/bin/python test_web.py [kern/hafen|testhafen]"""
import functools, http.server, pathlib, sys, threading, time
from playwright.sync_api import sync_playwright

scene = sys.argv[1] if len(sys.argv) > 1 else "kern/hafen"
root = pathlib.Path(__file__).parent / "web"
H = type("Q", (http.server.SimpleHTTPRequestHandler,), {"log_message": lambda *a: None})
srv = http.server.ThreadingHTTPServer(("127.0.0.1", 0), functools.partial(H, directory=str(root)))
threading.Thread(target=srv.serve_forever, daemon=True).start()

with sync_playwright() as p:
    b = p.chromium.launch(args=["--autoplay-policy=no-user-gesture-required"])
    page = b.new_page()
    msgs = []
    page.on("console", lambda m: msgs.append(m.text))
    page.on("pageerror", lambda e: msgs.append("PAGEERROR " + str(e)))
    page.goto(f"http://127.0.0.1:{srv.server_address[1]}/index.html")
    page.select_option("#scene", scene)
    t = time.time()
    page.click("#start")
    try:
        page.wait_for_function("window.probe.state === 'running' || window.probe.state === 'error'", timeout=120000)
    except Exception:
        print("Zeitüberschreitung", page.evaluate("window.probe")); print("\n".join(msgs[-15:])); sys.exit(1)
    st = page.evaluate("window.probe")
    if st["state"] == "error":
        print("FEHLER", st.get("error")); print("\n".join(msgs[-15:])); sys.exit(1)
    print(f"Szene {scene}: gestartet nach {time.time() - t:.1f} s · Modus {st.get('mode')} · Prüfsumme Hafen 20 s: {st.get('fingerprint')}")

    def level(sec):
        v = []
        t = time.time()
        while time.time() - t < sec:
            v.append(page.evaluate("window.probe.rms")); time.sleep(0.1)
        return sum(v) / len(v)

    time.sleep(3)
    print(f"Objekte {page.evaluate('window.probe.objects')}, Puffer {page.evaluate('window.probe.loads')}, Pegel {level(6):.4f}")
    page.evaluate("window.cmd('/master/gain', -20)"); time.sleep(1.5)
    print(f"Master -20 dB: Pegel {level(4):.4f}")
    page.evaluate("window.cmd('/master/gain', 0)"); page.evaluate("window.cmd('/room/preset', 'bahnhof')"); time.sleep(1.5)
    print(f"Master 0 dB, Raum Bahnhof: Pegel {level(4):.4f}")
    page.click("#panic"); time.sleep(4)
    print(f"Alles aus: Objekte {page.evaluate('window.probe.objects')}, Pegel {level(2):.5f}")
    print("Meldungen:", page.evaluate("window.probe.logs")[:5] or "keine")
    m = page.evaluate("sonicMetrics ? sonicMetrics() : null") if False else None
    print("Spitze:", round(page.evaluate("window.probe.peak"), 3), "· Befehle:", page.evaluate("window.probe.events"))
    errs = [m for m in msgs if "error" in m.lower() or "fail" in m.lower()]
    print("Konsolenfehler:", errs[:5] if errs else "keine")
    b.close()
