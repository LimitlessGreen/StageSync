# Versionen, Updates, Veröffentlichen

## Im Theater

- App: Menü oben rechts → „Version und Updates …“. Dort stehen Show-Rechner, Backup, Bildrechner und die App selbst mit
  ihrer Version. Passt etwas nicht zusammen, steht dort eine Warnung.
- Gesucht wird zweimal am Tag bei GitHub (abschaltbar) oder auf Knopfdruck. Installiert wird nur auf Knopfdruck.
- Im Show-Modus sucht, lädt und installiert der Server nichts.
- Nach dem Laden startet der Server neu; so lange gibt es weder Ton noch Bild. Das Backup übernimmt dabei nicht.
- Startet die neue Version nicht, läuft von selbst wieder die alte. „Zurück zu …“ wechselt auch später mit einem Klick.
- Ohne Internet: Backup und Bildrechner holen das Paket beim Show-Rechner. Für den Show-Rechner selbst die Dateien der
  Veröffentlichung auf einen Stick legen (Paket, `SHA256SUMS`, `SHA256SUMS.minisig`), dann `stagectl install --von <Ordner>`.
- Handys: Die Android-App weist auf eine andere Version hin und öffnet die Seite mit der APK. macOS: DMG von Hand laden.

## Ordner

```
<Installation>/
  stagectl, start-show.sh, start-bild.sh, start-app.sh   Starter, wählen die Version
  aktuell, vorher                                        Versionsnummern
  probe                                                  neue Version, die sich noch bewähren muss
  zurueck                                                warum zuletzt auf die alte Version gewechselt wurde
  versionen/<Version>/                                   Programm, bleibt unverändert
  paket/                                                 zuletzt geladenes Paket, auch für die anderen Rechner
<Daten>/   ($STAGESYNC_DATA, sonst ~/.local/share/stagesync bzw. %LOCALAPPDATA%\StageSync\data)
  shows/, media/, seq/, state/, logs/, rec/
  ort/                                                   Layout, Szenen, eigene Klänge (beim ersten Start gefüllt)
  sicherungen/                                           Kopie von Shows, Szenen, Layout vor jedem Versionswechsel
```

Aus dem Repo gestartet, gilt das alles nicht: Dann liegen Layout und Szenen wie immer im Repo, und Updates sind aus.

`stagectl status | check | install | zurueck` geht auch ohne App. Ablauf im Quelltext: `update/src/home.rs` (Ordner,
Rückweg), `update/src/source.rs` (Quellen, Unterschrift), `server/src/update.rs` (Bedienung), `server/src/venue.rs` (Daten).

## Neue Version veröffentlichen

1. `main` ist fertig und geprüft. `git tag v0.3.0 && git push origin v0.3.0`. Die Version steht nur im Tag.
2. `.github/workflows/release.yml` baut alles und legt einen Entwurf an. Ohne Tag geht ein Probebau:
   `gh workflow run release.yml --ref <Zweig> -f tag=v0.3.0` (kein Release, Dateien hängen am Lauf).
3. `tools/publish_release.sh 0.3.0` prüft die Dateien, unterschreibt APK und Liste und veröffentlicht nach Rückfrage.
   Mit `--entwurf` bleibt es ein Entwurf. Erst ab dem Veröffentlichen finden installierte Fassungen das Update.

Ein Entwurf ohne Unterschrift, der von Hand veröffentlicht wird, lässt sich nicht als Update installieren.

## Schlüssel

Sie liegen nur auf dem Rechner, der veröffentlicht, nicht im Repo und nicht auf GitHub:

- `~/.minisign/stagesync.key` unterschreibt die Updates (Gegenstück: `update/key.pub`, fest im Programm)
- `~/.android-keys/stagesync.p12` und `stagesync.pass` unterschreiben die Android-App

**Beide sichern.** Gehen sie verloren, nehmen installierte Fassungen kein Update mehr an und müssen von Hand neu
installiert werden.

## Grenzen

- macOS und iOS sind nicht bei Apple unterschrieben: macOS warnt beim Öffnen, die IPA lässt sich so nicht installieren.
- Windows warnt beim Installer vor einem unbekannten Herausgeber.
- Die Windows-Firewall merkt sich Freigaben je Programmdatei, und jede Version liegt in einem eigenen Ordner. Nach einem
  Update fragt sie deshalb erneut. Unter Windows also nie kurz vor der Vorstellung aktualisieren: erst bestätigen, dann
  prüfen, ob sich Handys, Backup und Bildrechner verbinden.
- Ein Wechsel zurück tauscht nur das Programm. Shows und Szenen bleiben, wie sie sind; der Stand von vorher liegt in
  `sicherungen/`.
