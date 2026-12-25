import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:phosphor_icons/phosphor_icons.dart' show PhosphorIconsRegular;

import '../config/app_settings.dart';

const themeSeed = Color(0xFF224DB9);
const connectionAccent = Color(0xFF3466E3);

/// Colour of the radio mark of the profile selected on the Profiles screen.
/// Light: the blue accent. Dark: `primary` there is a pale grey-blue, close to
/// the unselected grey, so a brighter blue keeps the selection obvious.
Color selectedProfileColor(Brightness brightness) =>
    brightness == Brightness.dark ? const Color(0xFF8AB4F8) : themeSeed;

/// Colour of a favourited star on the Profiles screen: warm amber/gold,
/// distinct from the blue accent and from the grey outline of other stars.
Color favoriteStarColor(Brightness brightness) =>
    brightness == Brightness.dark ? const Color(0xFFFFC107) : const Color(0xFFB26A00);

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
    connected: Color(0xFF28794F),
    onConnected: Colors.white,
    connecting: Color(0xFF8A5A00), // amber-brown, white ~5.9:1
    onConnecting: Colors.white,
    error: Color(0xFFB3261E), // M3 light error, white 6.5:1
    onError: Colors.white,
    idle: Color(0xFFE9ECEF),
    onIdle: Color(0xFF414750),
    logText: Color(0xFF252A31),
    logWarn: Color(0xFF7A4F00),
    logError: Color(0xFFB00020),
    logBackground: Color(0xFFF4F5F6),
  );

  /// Dark: same hues, lighter tones, dark icons on the coloured fills.
  static const dark = StatusColors(
    connected: Color(0xFF82CEA4),
    onConnected: Color(0xFF0F3021),
    connecting: Color(0xFFFFCC80),
    onConnecting: Color(0xFF3E2700),
    error: Color(0xFFFFB4AB),
    onError: Color(0xFF690005),
    idle: Color(0xFF343B45),
    onIdle: Color(0xFFDBE0E6),
    logText: Color(0xFFEBEEF1),
    logWarn: Color(0xFFFFD180),
    logError: Color(0xFFFFB4AB),
    logBackground: Color(0xFF111927),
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
          primary: const Color(0xFFD4DEEB),
          onPrimary: const Color(0xFF1B2533),
          primaryContainer: const Color(0xFF384656),
          onPrimaryContainer: const Color(0xFFDFEAF8),
          surface: const Color(0xFF111927),
          surfaceContainerLowest: const Color(0xFF0E1521),
          surfaceContainerLow: const Color(0xFF192438),
          surfaceContainer: const Color(0xFF1E2D43),
          surfaceContainerHigh: const Color(0xFF293A53),
          surfaceContainerHighest: const Color(0xFF3A434F),
          onSurface: const Color(0xFFEDF0F2),
          onSurfaceVariant: const Color(0xFFBEC7D0),
          outline: const Color(0xFF9BA7B4),
          outlineVariant: const Color(0xFF354966),
        )
      : seed.copyWith(
          primary: themeSeed,
          onPrimary: Colors.white,
          primaryContainer: const Color(0xFFE2EAFF),
          onPrimaryContainer: const Color(0xFF26374D),
          surface: const Color(0xFFFFFFFF),
          surfaceContainerLowest: Colors.white,
          surfaceContainerLow: const Color(0xFFF2F6FF),
          surfaceContainer: const Color(0xFFEDF2FA),
          surfaceContainerHigh: const Color(0xFFE9ECEF),
          surfaceContainerHighest: const Color(0xFFE0E4E9),
          onSurface: const Color(0xFF1B1F24),
          onSurfaceVariant: const Color(0xFF60666E),
          outline: const Color(0xFF747A82),
          outlineVariant: const Color(0xFFDAE3F1),
        );
  final status = dark ? StatusColors.dark : StatusColors.light;
  return ThemeData(
    colorScheme: scheme,
    useMaterial3: true,
    actionIconTheme: ActionIconThemeData(
      backButtonIconBuilder: (context) => Icon(
        Directionality.of(context) == TextDirection.rtl
            ? PhosphorIconsRegular.arrowRight
            : PhosphorIconsRegular.arrowLeft,
      ),
      closeButtonIconBuilder: (_) => const Icon(PhosphorIconsRegular.x),
    ),
    extensions: [status],
    scaffoldBackgroundColor: dark ? scheme.surface : const Color(0xFFF6F8FD),
    navigationBarTheme: const NavigationBarThemeData(labelTextStyle: WidgetStatePropertyAll(TextStyle(fontSize: 11))),
    appBarTheme: AppBarTheme(
      backgroundColor: scheme.surface,
      foregroundColor: scheme.onSurface,
      surfaceTintColor: Colors.transparent,
      elevation: 0,
      titleTextStyle: TextStyle(color: scheme.onSurface, fontSize: 16, fontWeight: FontWeight.w600),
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
    dividerTheme: DividerThemeData(color: scheme.outlineVariant),
  );
}
