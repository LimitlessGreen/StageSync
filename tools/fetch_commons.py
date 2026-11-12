#!/usr/bin/env python3
"""Frei lizenzierte Aufnahmen von Wikimedia Commons suchen und in die Klangbibliothek holen.

  fetch_commons.py search "steam locomotive"          -> Titel, Dauer, Lizenz, Urheber
  fetch_commons.py get "File:Xyz.ogg" --name "Dampflok Anfahrt" --mode oneshot [--slice] [--max 90]

Lizenz, Urheber und Quell-URL landen in samples/lib/index.json (für den Programmheft-Nachweis:
CC-BY/CC-BY-SA verlangen Namensnennung, CC0/Public Domain nicht).
"""
import argparse, html, json, pathlib, re, sys, time, urllib.error, urllib.parse, urllib.request

sys.path.insert(0, str(pathlib.Path(__file__).resolve().parent))
import soundlib

API = "https://commons.wikimedia.org/w/api.php"
UA = "soundscape-tool/0.1 (theatre sound design; python-urllib)"
RAW = soundlib.ROOT / "samples" / "raw"


def api(**params):
    params.update(format="json", formatversion="2")
    req = urllib.request.Request(API + "?" + urllib.parse.urlencode(params), headers={"User-Agent": UA})
    for wait in (0, 5, 15, 40):                      # Commons drosselt (HTTP 429) -> warten und erneut
        time.sleep(wait)
        try:
            with urllib.request.urlopen(req, timeout=30) as r:
                d = json.load(r)
            if "error" not in d:
                return d
        except urllib.error.HTTPError as e:
            if e.code != 429:
                raise
    sys.exit("Wikimedia Commons antwortet nicht (Drosselung) – später noch einmal versuchen")


def strip(s):
    return re.sub(r"\s+", " ", html.unescape(re.sub(r"<[^>]+>", "", s or ""))).strip()


def info(titles):
    out = {}
    for i in range(0, len(titles), 40):
        d = api(action="query", titles="|".join(titles[i:i + 40]), prop="imageinfo",
                iiprop="url|size|mediatype|extmetadata")
        for p in d.get("query", {}).get("pages", []):
            ii = (p.get("imageinfo") or [None])[0]
            if not ii:
                continue
            m = ii.get("extmetadata", {})
            out[p["title"]] = {
                "url": ii["url"], "page": ii.get("descriptionurl", ""), "bytes": ii.get("size", 0),
                "seconds": float(ii.get("duration") or 0),
                "license": strip(m.get("LicenseShortName", {}).get("value")),
                "author": strip(m.get("Artist", {}).get("value"))[:80],
                "desc": strip(m.get("ImageDescription", {}).get("value"))[:110],
            }
    return out


def search(query, limit):
    d = api(action="query", list="search", srsearch=f"{query} filetype:audio", srnamespace="6", srlimit=str(limit))
    titles = [h["title"] for h in d.get("query", {}).get("search", [])]
    if not titles:
        print("nichts gefunden")
    meta = info(titles)
    for t in titles:
        m = meta.get(t)
        if m:
            print(f"{t}\n    {m['seconds']:7.1f} s  {m['bytes'] / 1e6:5.1f} MB  [{m['license']}]  {m['author']}\n    {m['desc']}")


def get(title, name, mode, do_slice, max_sec, gain):
    m = info([title]).get(title) or sys.exit(f"{title} nicht gefunden")
    RAW.mkdir(parents=True, exist_ok=True)
    dst = RAW / re.sub(r"[^\w.\-]+", "_", title.split(":", 1)[1])
    if not dst.exists():
        req = urllib.request.Request(m["url"], headers={"User-Agent": UA})
        with urllib.request.urlopen(req, timeout=120) as r:
            dst.write_bytes(r.read())
    sid, e = soundlib.add([dst], name, mode, do_slice, max_sec,
                          {"license": m["license"], "author": m["author"], "source": m["page"]}, gain)
    print(f"lib:{sid}  {e['mode']}  {len(e['files'])} Datei(en)  {e['seconds']} s  [{m['license']}] {m['author']}")


if __name__ == "__main__":
    ap = argparse.ArgumentParser()
    sub = ap.add_subparsers(dest="cmd", required=True)
    s = sub.add_parser("search"); s.add_argument("query"); s.add_argument("-n", type=int, default=15)
    g = sub.add_parser("get"); g.add_argument("title"); g.add_argument("--name", required=True)
    g.add_argument("--mode", choices=soundlib.MODES, default="loop"); g.add_argument("--slice", action="store_true")
    g.add_argument("--max", type=float, default=90.0); g.add_argument("--gain", type=float, default=0.0)
    a = ap.parse_args()
    search(a.query, a.n) if a.cmd == "search" else get(a.title, a.name, a.mode, a.slice, a.max, a.gain)
