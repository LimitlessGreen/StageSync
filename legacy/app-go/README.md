# Alte App-Teile (Go-/gRPC-Backend)

Aus `app/` herausgelöst in Schritt 4c der Fusion (siehe `PLAN_FUSION.md`). Nur zum Nachschlagen, wird nicht gebaut.

- `lib/main_legacy.dart` – alter Einstieg mit eingebettetem Go-Server
- `lib/showcontrol/` – gRPC-Client, Drift-Datenbank, Knoten- und Medien-Sync, alte Cue-Bausteine
  (`ui/design_system/domain_components/`), Clip-Grid/APC Mini
- `lib/talkback/`, `lib/network/` – Talkback (Opus) und BLE-Mesh, kommen in Schritt 6 neu an den Rust-Server
- `native/` – miniaudio-Wrapper, `local_packages/` – gepatchte Plugins (record, opus, MIDI)
- `pubspec.yaml` – Abhängigkeiten vor dem Aufräumen
