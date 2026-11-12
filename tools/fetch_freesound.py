#!/usr/bin/env python3
"""Freesound durchsuchen und Aufnahmen in die Klangbibliothek holen.

  fetch_freesound.py search "steam locomotive departure" [-n 15] [--min 5 --max 300] [--cc0]
  fetch_freesound.py get 123456 [weitere IDs] --name "Dampflok Anfahrt" --mode oneshot [--slice] [--max 90]

Schlüssel: config/freesound.key (eine Zeile, „Client secret/Api key“ von https://freesound.org/apiv2/apply).
Mit dem Schlüssel gibt es die HQ-Vorschau (OGG, verlustbehaftet, meist völlig ausreichend); das Original
verlangt eine OAuth-Anmeldung – dafür die Datei von Hand laden und im Pult importieren.
Nicht-kommerzielle Lizenzen (CC BY-NC) werden übersprungen. Lizenz/Urheber/Quelle landen in samples/lib/index.json.
"""
import argparse, json, pathlib, re, sys, urllib.error, urllib.parse, urllib.request

sys.path.insert(0, str(pathlib.Path(__file__).resolve().parent))
import soundlib

API = "https://freesound.org/apiv2"
KEYFILE = soundlib.ROOT / "config" / "freesound.key"
RAW = soundlib.ROOT / "samples" / "raw"
FIELDS = "id,name,duration,license,username,samplerate,channels,avg_rating,num_downloads,previews,url,tags"
LIC = {"creative commons 0": "CC0", "zero": "CC0", "by-nc": "CC BY-NC", "by/": "CC BY", "sampling": "Sampling+"}


def key():
    if not KEYFILE.exists():
        sys.exit(f"Schlüssel fehlt: {KEYFILE}")
    return KEYFILE.read_text().strip()


def api(path, **params):
    params["token"] = key()
    try:
        with urllib.request.urlopen(f"{API}{path}?{urllib.parse.urlencode(params)}", timeout=30) as r:
            return json.load(r)
    except urllib.error.HTTPError as e:
        sys.exit(f"Freesound: HTTP {e.code} ({'Schlüssel ungültig' if e.code == 401 else 'Tageslimit erreicht' if e.code == 429 else e.reason})")


def lic(url):
    u = url.lower()
    for k, v in LIC.items():
        if k in u:
            ver = re.search(r"/(\d\.\d)/", u)
            return v + (f" {ver.group(1)}" if ver and v != "CC0" else "")
    return url


def search(query, n, dmin, dmax, cc0):
    flt = f"duration:[{dmin} TO {dmax}]" + (' license:"Creative Commons 0"' if cc0 else "")
    d = api("/search/text/", query=query, filter=flt, fields=FIELDS, page_size=str(min(n * 2, 60)), sort="rating_desc")
    shown = 0
    for r in d.get("results", []):
        l = lic(r["license"])
        if "NC" in l or shown >= n:
            continue
        shown += 1
        print(f"{r['id']:>8}  {r['duration']:6.1f} s  {int(r['samplerate'] / 1000)}k/{r['channels']}ch  ★{r.get('avg_rating') or 0:.1f} "
              f"↓{r['num_downloads']:<6} [{l}] {r['username']}\n          {r['name']}   ({', '.join(r['tags'][:8])})")
    print(f"-- {shown} von {d.get('count', 0)} Treffern")


def get(ids, name, mode, do_slice, max_sec, gain):
    """Eine oder mehrere Aufnahmen holen; mehrere IDs ergeben einen gemeinsamen Pool (scatter/oneshot)."""
    RAW.mkdir(parents=True, exist_ok=True)
    files, lics, authors, urls = [], [], [], []
    for sid in ids:
        r = api(f"/sounds/{sid}/", fields=FIELDS)
        l = lic(r["license"])
        if "NC" in l:
            sys.exit(f"{sid}: Lizenz {l} erlaubt keine kommerzielle Nutzung – abgebrochen")
        dst = RAW / f"freesound_{sid}.ogg"
        if not dst.exists():
            with urllib.request.urlopen(r["previews"]["preview-hq-ogg"], timeout=120) as f:
                dst.write_bytes(f.read())
        files.append(dst); urls.append(r["url"])
        if l not in lics: lics.append(l)
        if r["username"] not in authors: authors.append(r["username"])
    lid, e = soundlib.add(files, name, mode, do_slice, max_sec,
                          {"license": ", ".join(lics), "author": ", ".join(authors), "source": " ".join(urls)}, gain)
    print(f"lib:{lid}  {e['mode']}  {len(e['files'])} Datei(en)  {e['seconds']} s  [{', '.join(lics)}] {', '.join(authors)}")


if __name__ == "__main__":
    ap = argparse.ArgumentParser()
    sub = ap.add_subparsers(dest="cmd", required=True)
    s = sub.add_parser("search"); s.add_argument("query"); s.add_argument("-n", type=int, default=12)
    s.add_argument("--min", type=float, default=1); s.add_argument("--max", type=float, default=600); s.add_argument("--cc0", action="store_true")
    g = sub.add_parser("get"); g.add_argument("id", type=int, nargs="+"); g.add_argument("--name", required=True)
    g.add_argument("--mode", choices=soundlib.MODES, default="loop"); g.add_argument("--slice", action="store_true")
    g.add_argument("--max", type=float, default=90.0); g.add_argument("--gain", type=float, default=0.0)
    a = ap.parse_args()
    search(a.query, a.n, a.min, a.max, a.cc0) if a.cmd == "search" else get(a.id, a.name, a.mode, a.slice, a.max, a.gain)
