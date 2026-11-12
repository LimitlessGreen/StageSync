"""Browser-Probe ohne Bildschirm: Seite starten, Pegel und Ereignisrate messen, Dichte-Regler bewegen."""
import functools, http.server, json, pathlib, sys, threading, time
from playwright.sync_api import sync_playwright

root = pathlib.Path(__file__).parent / "web"
srv = http.server.ThreadingHTTPServer(("127.0.0.1", 0), functools.partial(
    type("Q", (http.server.SimpleHTTPRequestHandler,), {"log_message": lambda *a: None}), directory=str(root)))

threading.Thread(target=srv.serve_forever, daemon=True).start()
url = f"http://127.0.0.1:{srv.server_address[1]}/index.html"

with sync_playwright() as p:
    b = p.chromium.launch(args=["--autoplay-policy=no-user-gesture-required"])
    page = b.new_page()
    msgs = []
    page.on("console", lambda m: msgs.append(m.text))
    page.on("pageerror", lambda e: msgs.append("PAGEERROR " + str(e)))
    page.goto(url)
    page.click("#start")
    try:
        page.wait_for_function("window.probe.state === 'running' || window.probe.state === 'error'", timeout=60000)
    except Exception as e:
        print("Zeitüberschreitung", page.evaluate("window.probe")); print("\n".join(msgs[-15:])); sys.exit(1)
    st = page.evaluate("window.probe")
    if st["state"] == "error":
        print("FEHLER", st.get("error")); print("\n".join(msgs[-15:])); sys.exit(1)
    print("Modus:", st.get("mode"), "· Prüfsumme 30 s:", st.get("fingerprint"))

    def measure(sec):
        e0 = page.evaluate("window.probe.events"); rms = []
        t = time.time()
        while time.time() - t < sec:
            rms.append(page.evaluate("window.probe.rms")); time.sleep(0.1)
        e1 = page.evaluate("window.probe.events")
        return (e1 - e0) / sec, sum(rms) / len(rms)

    r, a = measure(12); print(f"Dichte 0.5: {r:.2f} Ereignisse/s, Pegel {a:.4f}")
    page.fill("#density", "1"); page.dispatch_event("#density", "input")
    r, a = measure(12); print(f"Dichte 1.0: {r:.2f} Ereignisse/s, Pegel {a:.4f}")
    page.fill("#density", "0"); page.dispatch_event("#density", "input")
    page.fill("#gain", "-40"); page.dispatch_event("#gain", "input")
    time.sleep(4)
    r, a = measure(5); print(f"Dichte 0, Brandung -40 dB: {r:.2f} Ereignisse/s, Pegel {a:.4f}")
    m = page.evaluate("JSON.stringify(sonic_metrics())") if False else None
    print("Spitze:", round(page.evaluate("window.probe.peak"), 3))
    errs = [m for m in msgs if "error" in m.lower()]
    print("Konsolenfehler:", errs[:5] if errs else "keine")
    b.close()
