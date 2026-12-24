import 'package:material_ui/material_ui.dart';
import 'sc_colors.dart';

/// Builds the [ThemeData] used by the Show-Control shell.
///
/// Wrap the top-level [ScAdaptiveShell] (or any sub-tree) with
/// `Theme(data: ScTheme.build(context), child: ...)`.
abstract final class ScTheme {
  /// Dark, low-saturation theatre theme.
  ///
  /// Farben und ihre Bedeutung: siehe [ScColors]. Bedienelemente sind blau/neutral, Grün gehört dem GO.
  static ThemeData build(BuildContext context) {
    final round = RoundedRectangleBorder(borderRadius: BorderRadius.circular(8));
    OutlineInputBorder field(Color c, [double w = 1]) => OutlineInputBorder(
        borderRadius: BorderRadius.circular(6),
        borderSide: BorderSide(color: c, width: w));
    return ThemeData.dark(useMaterial3: true).copyWith(
      scaffoldBackgroundColor: ScColors.bg,
      canvasColor: ScColors.surface2, // Auswahllisten
      colorScheme: const ColorScheme.dark(
        primary: ScColors.next,
        onPrimary: Color(0xFF06182B),
        secondary: ScColors.next,
        onSecondary: Color(0xFF06182B),
        secondaryContainer: ScColors.nextBg,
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
        backgroundColor: ScColors.surface,
        surfaceTintColor: Colors.transparent,
        scrolledUnderElevation: 0,
        titleTextStyle: TextStyle(
            color: ScColors.textPrimary,
            fontSize: 17,
            fontWeight: FontWeight.w600),
      ),
      // Eingabefelder sind überall als solche zu erkennen
      inputDecorationTheme: InputDecorationTheme(
        filled: true,
        fillColor: ScColors.bg,
        border: field(ScColors.divider),
        enabledBorder: field(ScColors.divider),
        focusedBorder: field(ScColors.next, 1.5),
        errorBorder: field(ScColors.error),
        focusedErrorBorder: field(ScColors.error, 1.5),
        hintStyle: const TextStyle(color: ScColors.textDim),
        labelStyle: const TextStyle(color: ScColors.textSecondary),
        isDense: true,
        contentPadding: const EdgeInsets.symmetric(horizontal: 10, vertical: 9),
      ),
      sliderTheme: const SliderThemeData(
        trackHeight: 4,
        activeTrackColor: ScColors.next,
        inactiveTrackColor: ScColors.divider,
        thumbColor: ScColors.textPrimary,
        activeTickMarkColor: Colors.transparent,
        inactiveTickMarkColor: Colors.transparent,
      ),
      filledButtonTheme:
          FilledButtonThemeData(style: FilledButton.styleFrom(shape: round)),
      outlinedButtonTheme: OutlinedButtonThemeData(
          style: OutlinedButton.styleFrom(
              shape: round,
              foregroundColor: ScColors.textPrimary,
              side: const BorderSide(color: ScColors.past))),
      textButtonTheme:
          TextButtonThemeData(style: TextButton.styleFrom(shape: round)),
      dialogTheme: DialogThemeData(
          backgroundColor: ScColors.surface,
          shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(12),
              side: const BorderSide(color: ScColors.divider))),
      popupMenuTheme: PopupMenuThemeData(
          color: ScColors.surface2,
          shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(8),
              side: const BorderSide(color: ScColors.divider))),
      snackBarTheme: SnackBarThemeData(
          behavior: SnackBarBehavior.floating,
          backgroundColor: ScColors.surface2,
          contentTextStyle: const TextStyle(color: ScColors.textPrimary),
          shape: round),
      navigationBarTheme: const NavigationBarThemeData(
          backgroundColor: ScColors.surface,
          indicatorColor: ScColors.selected,
          height: 64),
      navigationRailTheme: const NavigationRailThemeData(
          backgroundColor: ScColors.surface,
          indicatorColor: ScColors.selected,
          selectedIconTheme:
              IconThemeData(color: ScColors.textPrimary, size: 22),
          unselectedIconTheme:
              IconThemeData(color: ScColors.textDim, size: 22),
          selectedLabelTextStyle:
              TextStyle(color: ScColors.textPrimary, fontSize: 12),
          unselectedLabelTextStyle:
              TextStyle(color: ScColors.textDim, fontSize: 12)),
      iconTheme: const IconThemeData(
        color: ScColors.textSecondary,
        size: 18,
      ),
      tooltipTheme: TooltipThemeData(
        decoration: BoxDecoration(
          color: ScColors.surface2,
          borderRadius: BorderRadius.circular(4),
          border: Border.all(color: ScColors.divider),
        ),
        textStyle: const TextStyle(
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
