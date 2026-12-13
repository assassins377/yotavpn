import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../config/app_settings.dart';

const themeSeed = Color(0xFF2E70C4);

ThemeMode themeModeOf(ThemePreference p) => switch (p) {
  ThemePreference.system => ThemeMode.system,
  ThemePreference.light => ThemeMode.light,
  ThemePreference.dark => ThemeMode.dark,
};

/// Semantic status colours, contrast-checked against the surfaces of each theme.
class StatusColors extends ThemeExtension<StatusColors> {
  const StatusColors({
    required this.connected,
    required this.onConnected,
    required this.connecting,
    required this.onConnecting,
    required this.error,
    required this.onError,
    required this.idle,
    required this.onIdle,
    required this.logText,
    required this.logWarn,
    required this.logError,
    required this.logBackground,
  });

  final Color connected, onConnected, connecting, onConnecting, error, onError, idle, onIdle;
  final Color logText, logWarn, logError, logBackground;

  /// Light: saturated fills with white icons (>= 3:1 for graphics, text >= 4.5:1).
  static const light = StatusColors(
    connected: Color(0xFF00695C), // teal 800, white 6.6:1
    onConnected: Colors.white,
    connecting: Color(0xFF8A5A00), // amber-brown, white ~5.9:1
    onConnecting: Colors.white,
    error: Color(0xFFB3261E), // M3 light error, white 6.5:1
    onError: Colors.white,
    idle: Color(0xFFD9E5E2), // tonal surface, icon dark
    onIdle: Color(0xFF1A2E2A),
    logText: Color(0xFF1B1F1E),
    logWarn: Color(0xFF7A4F00),
    logError: Color(0xFFB00020),
    logBackground: Color(0xFFF3F6F5),
  );

  /// Dark: same hues, lighter tones, dark icons on the coloured fills.
  static const dark = StatusColors(
    connected: Color(0xFF4DB6AC),
    onConnected: Color(0xFF00302A),
    connecting: Color(0xFFFFCC80),
    onConnecting: Color(0xFF3E2700),
    error: Color(0xFFFFB4AB),
    onError: Color(0xFF690005),
    idle: Color(0xFF2B3533),
    onIdle: Color(0xFFDDE4E1),
    logText: Color(0xFFE0E3E1),
    logWarn: Color(0xFFFFD180),
    logError: Color(0xFFFFB4AB),
    logBackground: Color(0xFF141817),
  );

  static StatusColors of(BuildContext context) =>
      Theme.of(context).extension<StatusColors>() ?? (Theme.of(context).brightness == Brightness.dark ? dark : light);

  @override
  StatusColors copyWith() => this;

  @override
  StatusColors lerp(ThemeExtension<StatusColors>? other, double t) => t < 0.5 ? this : (other as StatusColors? ?? this);
}

ThemeData buildTheme(Brightness brightness) {
  final dark = brightness == Brightness.dark;
  final scheme = ColorScheme.fromSeed(seedColor: themeSeed, brightness: brightness);
  final status = dark ? StatusColors.dark : StatusColors.light;
  return ThemeData(
    colorScheme: scheme,
    useMaterial3: true,
    extensions: [status],
    scaffoldBackgroundColor: scheme.surfaceContainerLow,
    appBarTheme: AppBarTheme(
      backgroundColor: scheme.surface,
      foregroundColor: scheme.onSurface,
      surfaceTintColor: Colors.transparent,
      elevation: 0,
      titleTextStyle: TextStyle(color: scheme.onSurface, fontSize: 21, fontWeight: FontWeight.w700),
      systemOverlayStyle: SystemUiOverlayStyle(
        statusBarColor: Colors.transparent,
        statusBarIconBrightness: dark ? Brightness.light : Brightness.dark, // Android
        statusBarBrightness: dark ? Brightness.dark : Brightness.light, // iOS
        systemNavigationBarColor: scheme.surfaceContainer,
        systemNavigationBarDividerColor: Colors.transparent,
        systemNavigationBarIconBrightness: dark ? Brightness.light : Brightness.dark,
        systemNavigationBarContrastEnforced: false,
      ),
    ),
    cardTheme: CardThemeData(
      elevation: 0,
      color: scheme.surface,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(20),
        side: BorderSide(color: scheme.outlineVariant),
      ),
    ),
    snackBarTheme: SnackBarThemeData(
      behavior: SnackBarBehavior.floating,
      backgroundColor: scheme.inverseSurface,
      contentTextStyle: TextStyle(color: scheme.onInverseSurface),
      actionTextColor: scheme.inversePrimary,
    ),
    dialogTheme: DialogThemeData(
      backgroundColor: scheme.surfaceContainerHigh,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(24)),
    ),
    inputDecorationTheme: InputDecorationThemeData(
      filled: true,
      fillColor: scheme.surface,
      border: OutlineInputBorder(borderRadius: BorderRadius.circular(14)),
    ),
    navigationBarTheme: NavigationBarThemeData(
      backgroundColor: scheme.surface,
      indicatorColor: scheme.primaryContainer,
      iconTheme: WidgetStateProperty.resolveWith(
        (states) => IconThemeData(
          color: states.contains(WidgetState.selected) ? scheme.onPrimaryContainer : scheme.onSurfaceVariant,
        ),
      ),
      labelTextStyle: WidgetStateProperty.resolveWith(
        (states) => TextStyle(
          fontSize: 12,
          fontWeight: states.contains(WidgetState.selected) ? FontWeight.w600 : FontWeight.w500,
          color: states.contains(WidgetState.selected) ? scheme.onSurface : scheme.onSurfaceVariant,
        ),
      ),
    ),
    dividerTheme: DividerThemeData(color: scheme.outlineVariant),
  );
}
