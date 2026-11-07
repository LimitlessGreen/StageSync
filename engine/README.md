# Engine-Prototyp v0.1 (SuperCollider)

## Starten (Show/Probe)
```supercollider
s.options.numOutputBusChannels = 14; s.options.numInputBusChannels = 12;
s.options.sampleRate = 48000; s.options.blockSize = 64; s.options.memSize = 2**17;
s.options.protocol = \tcp;
s.waitForBoot { "engine.scd".loadRelative; s.sync; ~engineInit.(); };
```
Headless-Test (ohne Soundkarte): `jackd -d dummy -r 48000 -p 64 &` dann `sclang engine/test_hafen.scd`
→ `renders/test_hafen_14ch.wav`; Kopfhörer-Vorschau: `python3 tools/binaural.py <14ch.wav> <out.wav> [x y]`

## Signalfluss
Quellen (prozedural / Mikro) → Objekt-Spatializer
- Atmos: Laufzeit+Doppler, Luft-Tiefpass, Pegel 1/r, DBAP-Panning (ferne Objekte auf Richtung projiziert) → Atmos-Bus
- Mikroports: quellorientierte Delay-/Pegel-Matrix (Zonen main/ff/delay) → direkt raus (keine Zusatzlatenz)
- Hall: 8-Kanal-FDN (Hadamard), Raum-Presets open/salon/club/bahnhof → Atmos-Bus
Atmos-Bus → feste Zeitausrichtung (Delay-Linie/Surround auf Bühne) → Ausgänge → Sicherheitsbegrenzer (ohne Lookahead)

## OSC (Port 57120)
| Adresse | Argumente |
|---|---|
| /scene/load | name fadeSec |
| /room/preset | name |
| /obj/<id>/pos | x y (m) |
| /obj/<id>/posad | azimut° (0=Bühne, +rechts) distanz (m ab Publikumsmitte) |
| /obj/<id>/move | x y sec |
| /obj/<id>/gain | dB fadeSec |
| /obj/<id>/density | 0..1 |
| /obj/<id>/trigger | – |
| /obj/<id>/doppler | 0/1 (Laufzeit an/aus) |
| /obj/<id>/remove | fadeSec |
| /mic/<n>/on | Eingang (-1 = Test-Stimme) |
| /mic/<n>/pos, /move, /gain | wie obj |
| /status | → /status/reply szene anzahlObjekte peakCPU avgCPU |

## Bekannte Grenzen v0.1
- Klangquellen synthetisch/Platzhalter; echte Samples/KI-Material folgen
- /pos-Sprünge bei weit entfernten Objekten → hörbarer Tonhöhen-Rutsch (Laufzeit gleitet); doppler 0 oder Fade nutzen
- Kein PSN-Eingang (OSC geht schon); Hall algorithmisch, Faltung folgt
- UDP verlor SynthDefs beim Laden (WSL) → Server-Protokoll TCP
- Systemlatenz (~cfg.sysLatency) noch nicht am WING gemessen
