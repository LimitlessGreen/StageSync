import 'package:material_ui/material_ui.dart';
import 'sc_colors.dart';
import 'sc_typography.dart';

/// Builds the [ThemeData] used by the Show-Control shell.
///
/// Wrap the top-level [ScAdaptiveShell] (or any sub-tree) with
/// `Theme(data: ScTheme.build(context), child: ...)`.
abstract final class ScTheme {
  /// Dark, low-saturation theatre theme.
  ///
  /// Farben und ihre Bedeutung: siehe [ScColors]. Bedienelemente sind neutral, Farbe gehört dem Inhalt.
  static ThemeData build(BuildContext context) {
    const round = StadiumBorder();
    const label = TextStyle(
        fontFamily: ScText.font, fontSize: 14, fontWeight: FontWeight.w500);
    OutlineInputBorder field(Color c, [double w = 1]) => OutlineInputBorder(
        borderRadius: BorderRadius.circular(10),
        borderSide: BorderSide(color: c, width: w));
    return ThemeData(
            useMaterial3: true,
            brightness: Brightness.dark,
            fontFamily: ScText.font,
            textTheme: const TextTheme(bodyLarge: TextStyle(fontSize: 15)))
        .copyWith(
      scaffoldBackgroundColor: ScColors.bg,
      canvasColor: ScColors.surface2, // Auswahllisten
      colorScheme: const ColorScheme.dark(
        primary: ScColors.textPrimary,
        onPrimary: Color(0xFF141415),
        secondary: ScColors.textPrimary,
        onSecondary: Color(0xFF141415),
        secondaryContainer: ScColors.segment,
        onSecondaryContainer: ScColors.textPrimary,
        error: ScColors.error,
        onError: Colors.black,
        surface: ScColors.surface,
        surfaceContainer: ScColors.surface,
        surfaceContainerHigh: ScColors.surface2,
        surfaceContainerHighest: ScColors.surface2,
        onSurface: ScColors.textPrimary,
        onSurfaceVariant: ScColors.textSecondary,
        outline: ScColors.past,
        outlineVariant: ScColors.divider,
        surfaceTint: Colors.transparent,
      ),
      dividerColor: ScColors.divider,
      dividerTheme: const DividerThemeData(color: ScColors.divider, space: 1),
      cardColor: ScColors.surface,
      cardTheme: const CardThemeData(
        color: ScColors.surface,
        elevation: 0,
        margin: EdgeInsets.zero,
      ),
      appBarTheme: const AppBarTheme(
        backgroundColor: ScColors.bar,
        surfaceTintColor: Colors.transparent,
        scrolledUnderElevation: 0,
        titleTextStyle: TextStyle(
            fontFamily: ScText.font,
            color: ScColors.textPrimary,
            fontSize: 17,
            fontWeight: FontWeight.w600),
      ),
      // Eingabefelder sind überall als solche zu erkennen
      inputDecorationTheme: InputDecorationTheme(
        filled: true,
        fillColor: ScColors.surface2,
        border: field(ScColors.divider),
        enabledBorder: field(ScColors.divider),
        focusedBorder: field(ScColors.textPrimary, 1.5),
        errorBorder: field(ScColors.error),
        focusedErrorBorder: field(ScColors.error, 1.5),
        hintStyle: const TextStyle(color: ScColors.textDim),
        labelStyle: const TextStyle(color: ScColors.textSecondary),
        isDense: true,
        contentPadding: const EdgeInsets.symmetric(horizontal: 10, vertical: 9),
      ),
      sliderTheme: const SliderThemeData(
        trackHeight: 4,
        activeTrackColor: ScColors.textDim,
        inactiveTrackColor: ScColors.divider,
        thumbColor: ScColors.textPrimary,
        activeTickMarkColor: Colors.transparent,
        inactiveTickMarkColor: Colors.transparent,
      ),
      filledButtonTheme: FilledButtonThemeData(
          style: FilledButton.styleFrom(shape: round, textStyle: label)),
      outlinedButtonTheme: OutlinedButtonThemeData(
          style: OutlinedButton.styleFrom(
              shape: round,
              textStyle: label,
              backgroundColor: ScColors.surface2,
              foregroundColor: ScColors.textPrimary,
              side: BorderSide.none)),
      textButtonTheme: TextButtonThemeData(
          style: TextButton.styleFrom(
              shape: round,
              textStyle: label,
              foregroundColor: ScColors.textPrimary)),
      dialogTheme: DialogThemeData(
          backgroundColor: ScColors.surface,
          shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(16),
              side: const BorderSide(color: ScColors.divider))),
      popupMenuTheme: PopupMenuThemeData(
          color: ScColors.surface2,
          shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(12),
              side: const BorderSide(color: ScColors.divider))),
      snackBarTheme: SnackBarThemeData(
          behavior: SnackBarBehavior.floating,
          backgroundColor: ScColors.surface2,
          contentTextStyle: const TextStyle(
              fontFamily: ScText.font, color: ScColors.textPrimary),
          shape: round),
      navigationBarTheme: NavigationBarThemeData(
          backgroundColor: ScColors.bar,
          surfaceTintColor: Colors.transparent,
          indicatorColor: Colors.transparent,
          height: 64,
          iconTheme: WidgetStateProperty.resolveWith((s) => IconThemeData(
              size: 24,
              color: s.contains(WidgetState.selected)
                  ? ScColors.textPrimary
                  : ScColors.textDim)),
          labelTextStyle: WidgetStateProperty.resolveWith((s) {
            final on = s.contains(WidgetState.selected);
            return TextStyle(
                fontFamily: ScText.font,
                fontSize: 12,
                fontWeight: on ? FontWeight.w600 : FontWeight.w400,
                color: on ? ScColors.textPrimary : ScColors.textDim);
          })),
      chipTheme: const ChipThemeData(
          backgroundColor: ScColors.surface2,
          selectedColor: ScColors.segment,
          side: BorderSide.none,
          shape: StadiumBorder(),
          showCheckmark: false,
          labelStyle: TextStyle(
              fontFamily: ScText.font,
              fontSize: 13,
              color: ScColors.textPrimary)),
      iconTheme: const IconThemeData(
        color: ScColors.textSecondary,
        size: 18,
      ),
      tooltipTheme: TooltipThemeData(
        decoration: BoxDecoration(
          color: ScColors.surface2,
          borderRadius: BorderRadius.circular(8),
          border: Border.all(color: ScColors.divider),
        ),
        textStyle: const TextStyle(
          fontFamily: ScText.font,
          color: ScColors.textPrimary,
          fontSize: 12,
        ),
        waitDuration: const Duration(milliseconds: 600),
      ),
      scrollbarTheme: ScrollbarThemeData(
        thumbColor: WidgetStateProperty.all(ScColors.past),
        thickness: WidgetStateProperty.all(6),
        radius: const Radius.circular(3),
      ),
    );
  }
}
