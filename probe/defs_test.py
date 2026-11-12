import functools, http.server, json, pathlib, re, threading
from playwright.sync_api import sync_playwright
root = pathlib.Path(__file__).parent / "web"
H = type("Q", (http.server.SimpleHTTPRequestHandler,), {"log_message": lambda *a: None})
srv = http.server.ThreadingHTTPServer(("127.0.0.1", 0), functools.partial(H, directory=str(root)))
threading.Thread(target=srv.serve_forever, daemon=True).start()
with sync_playwright() as p:
    b = p.chromium.launch(args=["--autoplay-policy=no-user-gesture-required"])
    page = b.new_page(); con = []
    page.on("console", lambda m: con.append(m.text)); page.on("pageerror", lambda e: con.append("PAGEERROR " + str(e)))
    page.goto(f"http://127.0.0.1:{srv.server_address[1]}/defs_test.html"); page.click("#go")
    page.wait_for_function("window.res.state !== 'idle'", timeout=90000)
    r = page.evaluate("window.res")
    print("Zustand:", r["state"], r.get("error", ""))
    print("Fehlermeldungen:", r["fails"][:12] or "keine")
    tree = r.get("tree", ""); names = sorted(set(re.findall(r'"defName":"([^"]+)"', tree)))
    print("laufende Synths:", len(names), "von", r.get("n"), names)
    print("Status:", (r.get("status") or "")[:200])
    m = r.get("metrics") or {}
    print({k: v for k, v in m.items() if any(s in k.lower() for s in ("cpu", "load", "underrun", "late", "drop", "synth", "ugen"))})
    print("Konsole:", [c for c in con if re.search("error|fail|warn", c, re.I)][:8])
    b.close()
