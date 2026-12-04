import 'package:flutter/material.dart';

/// Saved by name. Only ever add new values at the end.
enum AppThemeMode { system, light, dark, amoled, slate }

extension AppThemeModeLabels on AppThemeMode {
  /// The default, for anyone who never picked one (owner's choice,
  /// 2026-12-04).
  static const AppThemeMode fallback = AppThemeMode.slate;

  /// The order shown in More → Appearance.
  static const List<AppThemeMode> shown = [
    AppThemeMode.slate,
    AppThemeMode.light,
    AppThemeMode.dark,
    AppThemeMode.amoled,
    AppThemeMode.system,
  ];

  String get label => switch (this) {
        AppThemeMode.slate => 'Slate blue (default)',
        AppThemeMode.light => 'Light (white)',
        AppThemeMode.dark => 'Dark',
        AppThemeMode.amoled => 'AMOLED black',
        AppThemeMode.system => 'Follow the phone (slate by day, dark at night)',
      };

  ThemeMode get materialMode => switch (this) {
        AppThemeMode.system => ThemeMode.system,
        AppThemeMode.light || AppThemeMode.slate => ThemeMode.light,
        AppThemeMode.dark || AppThemeMode.amoled => ThemeMode.dark,
      };

  /// The theme used when the phone (or this setting) is in light mode.
  ThemeData lightData() =>
      this == AppThemeMode.light ? lightTheme() : slateTheme();

  /// The theme used in dark mode.
  ThemeData darkData() =>
      this == AppThemeMode.amoled ? amoledTheme() : darkTheme();
}

const Color _seed = Color(0xFF3F5A8A); // slate blue, indigo accents

ThemeData _base(ColorScheme scheme, {Color? scaffold}) => ThemeData(
      useMaterial3: true,
      colorScheme: scheme,
      scaffoldBackgroundColor: scaffold ?? scheme.surface,
      visualDensity: VisualDensity.standard,
      // Clear, easy-to-scan text: bold titles, softer details.
      listTileTheme: ListTileThemeData(
        contentPadding: const EdgeInsets.symmetric(horizontal: 12),
        titleTextStyle: TextStyle(
          fontSize: 17,
          fontWeight: FontWeight.w600,
          color: scheme.onSurface,
        ),
        subtitleTextStyle: TextStyle(
          fontSize: 14,
          color: scheme.onSurfaceVariant,
        ),
      ),
      // The top bar and bottom bar sit apart from the list.
      appBarTheme: AppBarTheme(
        backgroundColor: scheme.surfaceContainer,
        scrolledUnderElevation: 0,
      ),
      navigationBarTheme: NavigationBarThemeData(
        backgroundColor: scheme.surfaceContainer,
        indicatorColor: scheme.primaryContainer,
        labelTextStyle: WidgetStateProperty.resolveWith((states) => TextStyle(
              fontSize: 13,
              fontWeight: states.contains(WidgetState.selected)
                  ? FontWeight.w700
                  : FontWeight.w500,
              color: scheme.onSurface,
            )),
      ),
      segmentedButtonTheme: SegmentedButtonThemeData(
        style: ButtonStyle(
          textStyle: const WidgetStatePropertyAll(
              TextStyle(fontSize: 15, fontWeight: FontWeight.w600)),
          backgroundColor: WidgetStateProperty.resolveWith((states) =>
              states.contains(WidgetState.selected)
                  ? scheme.primary
                  : null),
          foregroundColor: WidgetStateProperty.resolveWith((states) =>
              states.contains(WidgetState.selected)
                  ? scheme.onPrimary
                  : scheme.onSurface),
        ),
      ),
    );

// contrastLevel 0.5: a little more contrast than the default, so text and
// controls stand out in both light and dark.
/// The default: a soft blue-grey page with indigo accents. Lists and
/// cards sit a shade lighter than the page, bars a shade darker.
ThemeData slateTheme() {
  final scheme = ColorScheme.fromSeed(seedColor: _seed, contrastLevel: 0.5)
      .copyWith(
    surface: const Color(0xFFE7EBF2),
    surfaceContainerLowest: const Color(0xFFF7F8FB),
    surfaceContainerLow: const Color(0xFFF0F2F7),
    surfaceContainer: const Color(0xFFDDE3EC),
    surfaceContainerHigh: const Color(0xFFD6DCE7),
    surfaceContainerHighest: const Color(0xFFCDD5E2),
  );
  return _base(scheme);
}

/// Plain white, for those who prefer it.
ThemeData lightTheme() => _base(
      ColorScheme.fromSeed(seedColor: _seed, contrastLevel: 0.5)
          .copyWith(surface: Colors.white),
    );

ThemeData darkTheme() => _base(
      ColorScheme.fromSeed(
          seedColor: _seed, brightness: Brightness.dark, contrastLevel: 0.5),
    );

/// Pure black surfaces: pixels are switched off on OLED screens.
ThemeData amoledTheme() {
  final scheme = ColorScheme.fromSeed(
    seedColor: _seed,
    brightness: Brightness.dark,
    contrastLevel: 0.5,
  ).copyWith(
    surface: Colors.black,
    surfaceContainerLowest: Colors.black,
    surfaceContainerLow: const Color(0xFF070707),
    surfaceContainer: const Color(0xFF0D0D0D),
    surfaceContainerHigh: const Color(0xFF141414),
    surfaceContainerHighest: const Color(0xFF1B1B1B),
  );
  return _base(scheme, scaffold: Colors.black);
}
