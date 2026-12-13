import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../config/app_settings.dart';

const themeSeed = Color(0xFF9F492F);
const displayFont = 'Lora';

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
    idle: Color(0xFFEFEAE1),
    onIdle: Color(0xFF514436),
    logText: Color(0xFF292621),
    logWarn: Color(0xFF7A4F00),
    logError: Color(0xFFB00020),
    logBackground: Color(0xFFF5F2EC),
  );

  /// Dark: same hues, lighter tones, dark icons on the coloured fills.
  static const dark = StatusColors(
    connected: Color(0xFF4DB6AC),
    onConnected: Color(0xFF00302A),
    connecting: Color(0xFFFFCC80),
    onConnecting: Color(0xFF3E2700),
    error: Color(0xFFFFB4AB),
    onError: Color(0xFF690005),
    idle: Color(0xFF373128),
    onIdle: Color(0xFFE7DACB),
    logText: Color(0xFFEBE4D9),
    logWarn: Color(0xFFFFD180),
    logError: Color(0xFFFFB4AB),
    logBackground: Color(0xFF211F1C),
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
  final seed = ColorScheme.fromSeed(seedColor: themeSeed, brightness: brightness);
  final scheme = dark
      ? seed.copyWith(
          primary: const Color(0xFFF0AC8E),
          onPrimary: const Color(0xFF44251A),
          primaryContainer: const Color(0xFF503126),
          onPrimaryContainer: const Color(0xFFFFDACB),
          surface: const Color(0xFF211F1C),
          surfaceContainerLowest: const Color(0xFF1C1A18),
          surfaceContainerLow: const Color(0xFF27241F),
          surfaceContainer: const Color(0xFF2A2722),
          surfaceContainerHigh: const Color(0xFF36312A),
          surfaceContainerHighest: const Color(0xFF3F392F),
          onSurface: const Color(0xFFF1ECE3),
          onSurfaceVariant: const Color(0xFFC9BFB0),
          outline: const Color(0xFFABA092),
          outlineVariant: const Color(0xFF4A4339),
        )
      : seed.copyWith(
          primary: themeSeed,
          onPrimary: Colors.white,
          primaryContainer: const Color(0xFFF5E5DC),
          onPrimaryContainer: const Color(0xFF693322),
          surface: const Color(0xFFFCFBF8),
          surfaceContainerLowest: Colors.white,
          surfaceContainerLow: const Color(0xFFF8F6F1),
          surfaceContainer: const Color(0xFFF2F0EA),
          surfaceContainerHigh: const Color(0xFFEAE6DE),
          surfaceContainerHighest: const Color(0xFFE4DFD5),
          onSurface: const Color(0xFF27241F),
          onSurfaceVariant: const Color(0xFF625C52),
          outline: const Color(0xFF82796C),
          outlineVariant: const Color(0xFFE4DFD7),
        );
  final status = dark ? StatusColors.dark : StatusColors.light;
  return ThemeData(
    colorScheme: scheme,
    useMaterial3: true,
    extensions: [status],
    scaffoldBackgroundColor: scheme.surface,
    appBarTheme: AppBarTheme(
      backgroundColor: scheme.surface,
      foregroundColor: scheme.onSurface,
      surfaceTintColor: Colors.transparent,
      elevation: 0,
      titleTextStyle: TextStyle(color: scheme.onSurface, fontSize: 19, fontWeight: FontWeight.w600),
      systemOverlayStyle: SystemUiOverlayStyle(
        statusBarColor: Colors.transparent,
        statusBarIconBrightness: dark ? Brightness.light : Brightness.dark, // Android
        statusBarBrightness: dark ? Brightness.dark : Brightness.light, // iOS
        systemNavigationBarColor: scheme.surfaceContainerLow,
        systemNavigationBarDividerColor: Colors.transparent,
        systemNavigationBarIconBrightness: dark ? Brightness.light : Brightness.dark,
        systemNavigationBarContrastEnforced: false,
      ),
    ),
    cardTheme: CardThemeData(
      elevation: 0,
      surfaceTintColor: Colors.transparent,
      color: dark ? scheme.surfaceContainerLow : scheme.surfaceContainerLowest,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(18),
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
      fillColor: scheme.surfaceContainerLowest,
      border: OutlineInputBorder(borderRadius: BorderRadius.circular(12)),
    ),
    navigationBarTheme: NavigationBarThemeData(
      backgroundColor: scheme.surfaceContainerLow,
      elevation: 0,
      indicatorColor: scheme.primaryContainer,
      indicatorShape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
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
