# Soundcheck, den die Darsteller selbst machen

Stand: 2026-12-25. Jeder Darsteller stellt seinen Mikroport allein ein: QR-Code scannen, Namen antippen, vorlesen.
Das dauert rund 40 Sekunden. Die Technik richtet einmal ein, wer welches Mikrofon trägt, und sieht die Ergebnisse in der App
(Menü → Soundcheck).

## Ablauf

1. **Signal:** Kommt etwas an, und auf dem richtigen Mikrofon? Spricht jemand in den Sender eines anderen, nennt die Seite den Namen.
2. **Stille:** Grundrauschen, Brummen.
3. **Normal, laut, leise**, auf Wunsch **Gesang**. Vor dem Lauten wartet die Seite auf einen Tipp. Übersteuert es, geht der
   Vorverstärker sofort 12 dB zurück und der Schritt wird wiederholt.
4. **Einstellen:** Vorverstärker, Tiefensperre, Klang, De-Esser, Expander, Kompressor, Ausgangspegel.
5. **Kontrolle:** Wurde der Vorverstärker um mehr als 3 dB aufgedreht, noch einmal laut.

Während des Soundchecks ist der Mikroport stumm (in StageSync, und der Kanal im WING, wenn der Kanalzug in StageSync liegt).
Danach passt der Server 10 s auf: Pfeift es, schaltet er stumm und meldet es.

## Was gerechnet wird (`core/src/voice.rs`)

- Vorverstärker so, dass die lauteste Stelle bei −9 dBFS liegt; mindestens 8 dB über normaler Sprache gerechnet, weil viele beim
  Soundcheck zurückhaltender sind.
- Klang: Abweichung vom mittleren Sprachspektrum (Byrne u. a. 1994), nur zu 60 % ausgeglichen, zusammen höchstens +6 dB.
  Tiefen werden nie angehoben.
- Ausgang: normale Sprache bei allen auf −26 LUFS (K-Bewertung nach BS.1770). Zielwerte: `target` in `<data>/soundcheck.json`.

## Vorverstärker und Kanalzug

| Einstellung | Vorverstärker | Klang, Kompressor … |
|---|---|---|
| ohne Pult | von Hand; was fehlt, gleicht StageSync digital aus | StageSync (`src_mic`) |
| WING, Kanalzug in StageSync | per OSC (UDP 2223) | StageSync (`src_mic`) |
| WING, Kanalzug im Pult | per OSC | WING-Kanal; StageSync muss das Signal dahinter abgreifen |

`server/src/wing.rs` liest jeden Wert nach dem Setzen zurück. Der Vorverstärker wird aus der Quelle des Kanals gesucht
(LCL, A, B, C). Adressen nach „WING Remote Protocols“ 3.0.5 von P.-G. Maillot.

## Sicherheit

- Der QR-Schlüssel öffnet nur den Soundcheck, nicht die Show. „Neuer Code“ macht den alten ungültig.
- Alles ist umkehrbar: Einstellung aus- und einschalten, Teile abschalten, ganz zurücknehmen (auch am Pult).
- Abbruch, weggelegtes Handy (20 s), Absturz von Server oder Ton-Engine: alles steht wieder wie vorher.
- Show-Modus schließt den Soundcheck. Die Aufnahme wird nach dem Auswerten gelöscht.

## Noch nicht geprüft

Geprüft ist es mit Computerstimmen, einer Nachbildung des WING und stummer Tonkarte. Offen: echtes WING, echte Mikroports und
Stimmen, Rückkopplung an der PA, Handy der Darsteller. **Vor dem ersten Einsatz:** mit einem Mikrofon und niedrigem Master
probieren. Die Einstellung kann den Kanal um mehr als 20 dB lauter machen als vorher.

Nach dem Aktualisieren die Klangdefinitionen neu bauen (`engine/defs/build.scd`), sonst fehlen Messung und Kanalzug.
