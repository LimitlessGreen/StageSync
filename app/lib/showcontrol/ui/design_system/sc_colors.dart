import 'package:material_ui/material_ui.dart';

/// Show-Control color palette.
/// Semantically named — never use hex literals in widgets directly.
abstract final class ScColors {
  // ── Flächen ───────────────────────────────────────────────────────────────
  // Neutrales Grau: Farbe steht nur im Inhalt (Balken, Zustände), nie in der Bedienung.
  static const bg = Color(0xFF1A1A1B); // Grund beim Bearbeiten
  static const stage = Color(0xFF0B0B0C); // Grund beim Fahren, fast schwarz
  static const bar = Color(0xFF141415); // Kopf- und Fußleisten
  static const surface = Color(0xFF262627); // Tafeln, Dialoge
  static const card = Color(0xFF1F1F20); // Karten auf einer Tafel
  static const surface2 = Color(0xFF303032); // Knöpfe, Felder
  static const segment =
      Color(0xFF59595C); // gewähltes Feld einer Umschaltleiste
  static const divider = Color(0xFF3A3A3C);
  static const line = Color(0xFF262627); // zwischen Listenzeilen

  // ── Zustände ──────────────────────────────────────────────────────────────
  // Feste Bedeutung in der ganzen App: blau = als Nächstes, grün = läuft / GO, gelb = wartet oder Warnung,
  // rot = Fehler / stumm / Alles aus. Auswahl ist farblos (heller Grund), damit sie keinem Zustand gleicht.
  static const active = Color(0xFF3DDC84);
  static const activeText = Color(0xFF7BEFAE); // grüne Schrift auf activeBg
  static const next = Color(0xFF5CB0FF);
  static const nextText = Color(0xFF8CC8FF);
  static const warn = Color(0xFFF2CF45);
  static const error = Color(0xFFFF6A61);
  static const past = Color(0xFF6B6B6D); // vorbei, unbenutzt

  static const activeBg = Color(0xFF12301F);
  static const nextBg = Color(0xFF14283C);
  static const warnBg = Color(0xFF332C12);
  static const errorBg = Color(0xFF2C1716);

  // ── Text (auf surface: mindestens 4,5 : 1, außer disabled) ────────────────
  static const textPrimary = Color(0xFFF1F1EF);
  static const textSecondary = Color(0xFFC9C9C7);
  static const textDim = Color(0xFFA3A3A1);
  static const textDisabled = Color(0xFF6B6B6D);

  // ── Status dots ───────────────────────────────────────────────────────────
  static const online = active;
  static const offline = past;

  // ── Interactive ───────────────────────────────────────────────────────────
  static const hover = Color(0xFF2C2C2E);
  static const selected = Color(0xFF3A3A3C);

  // ── Audio level meter ─────────────────────────────────────────────────────
  static const meterLow = Color(0xFF3DDC84);
  static const meterMid = Color(0xFFF2CF45);
  static const meterHigh = Color(0xFFFF6A61);

  // ── Helpers ───────────────────────────────────────────────────────────────

  /// Returns the semantic state colour for a cue row.
  static Color forCueState({
    required bool isActive,
    required bool isPast,
    required bool isError,
    required bool isPaused,
  }) {
    if (isError) return error;
    if (isActive) return active;
    if (isPaused) return warn;
    if (isPast) return past;
    return textSecondary;
  }
}
