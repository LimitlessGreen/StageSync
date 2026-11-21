# Ergebnisse Akustik-Labor (2026-11-21)

Stimmen anonymisiert (S1–S6 = 6 Mikroport-Spuren der Sitzung 260621_1940, je der sprachreichste 12-s-Ausschnitt).
fs 16 kHz, Filterlänge Park 1024 / Saal 4096, Gewinn = höchste stabile Verstärkung (1-dB-Schritte) minus ohne Hilfe.

- `bewegung.csv` – `uv run sweep_bewegung.py <Spuren> ergebnisse/bewegung.csv 5`: Kalman mit A_hoch (leer = fest, 0.99, 0.97, 0.9), S1–S3, ohne Low-Cut.
- `varianten.csv` – `uv run reihe_varianten.py <Spuren> ergebnisse/varianten.csv 5`: Low-Cut 100 Hz, Kalman / nur Schieber 5 Hz / Kalman+Schieber / Kalman+Kerben, S1–S6.

Median Gewinn (dB), varianten.csv:

| Szene, Weg | Kalman | Schieber | Kalman+Schieber | Kalman+Kerben |
|---|---|---|---|---|
| Park steht Mitte | +24 | +5 | +25,5 | +24 |
| Park steht vorn links | +22 | +3,5 | +22,5 | +22 |
| Park quer 4 m | +6 | +4,5 | +7,5 | +6 |
| Park nach vorn 4 m | +5,5 | +4 | +6 | +5,5 |
| Saal steht Mitte | +11,5 | +8 | +11 | +11,5 |
| Saal steht vorn links | +14 | +7 | +14 | +14 |
| Saal quer 4 m | +4,5 | +3 | +4 | +4,5 |
| Saal nach vorn 4 m | +6 | +4,5 | +6 | +6 |

Fazit: A_hoch lohnt nicht (Bewegung ≤ +2 dB, Stand teuer). Schieber allein +3…+8, zum Kalman im Park +0,5…+1,5, im Saal ±0,5,
schadet im Stand nicht. Kerben ändern nichts (Median 0–2 gesetzt). Bei Bewegung bleibt der Pfadfehler um 0 dB.
Grenzen: Modell ohne Wind/Körperschatten, nur „pfeift/pfeift nicht“, Klang ungeprüft, Schieber-Latenz 63 Samples nicht gegengerechnet.
