import 'package:material_ui/material_ui.dart';

/// Show-Control color palette.
/// Semantically named — never use hex literals in widgets directly.
abstract final class ScColors {
  // ── Backgrounds ─────────────────────────────────────────────────────────
  static const bg = Color(0xFF0D0F12); // page background
  static const surface = Color(0xFF15181D); // panel / card surface
  static const surface2 = Color(0xFF20252C); // buttons, chips, fields
  static const divider = Color(0xFF2E343C);
  static const line = Color(0xFF1E2329); // zwischen Listenzeilen

  // ── State / Semantic ──────────────────────────────────────────────────────
  // Feste Bedeutung in der ganzen App: blau = als Nächstes, grün = läuft / GO, gelb = wartet oder Warnung,
  // rot = Fehler / Alles aus. Auswahl ist farblos (heller Grund), damit sie keinem Zustand gleicht.
  static const active = Color(0xFF3DDC84); // green: playing / ok / GO
  static const next = Color(0xFF5CB0FF); // blue: standby cue
  static const warn = Color(0xFFFFB82E); // amber: waiting / paused / warning
  static const error = Color(0xFFFF5449); // red: error / panic
  static const past = Color(0xFF565E68); // grey: done / inactive

  static const activeBg = Color(0xFF14301F);
  static const nextBg = Color(0xFF14273B);
  static const warnBg = Color(0xFF332812);
  static const errorBg = Color(0xFF3A1917);

  // ── Text (auf surface: mindestens 4,5 : 1, außer disabled) ────────────────
  static const textPrimary = Color(0xFFF2F4F6);
  static const textSecondary = Color(0xFFB4BBC4);
  static const textDim = Color(0xFF87909B);
  static const textDisabled = Color(0xFF4B535D);

  // ── Status dots ───────────────────────────────────────────────────────────
  static const online = active;
  static const offline = past;

  // ── Interactive ───────────────────────────────────────────────────────────
  static const hover = Color(0xFF1C2127);
  static const selected = Color(0xFF2C333C);

  // ── Audio level meter ─────────────────────────────────────────────────────
  static const meterLow = Color(0xFF34B86B);
  static const meterMid = Color(0xFFFFD04A);
  static const meterHigh = Color(0xFFFF5449);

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
