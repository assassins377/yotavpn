enum ThemePreference {
  system,
  light,
  dark;

  String get label => switch (this) {
    ThemePreference.system => 'Системная',
    ThemePreference.light => 'Светлая',
    ThemePreference.dark => 'Тёмная',
  };
}

enum ConnectionMode { tun, systemProxy }

class AppSettings {
  const AppSettings({
    this.mode = ConnectionMode.tun,
    this.ruDirect = false,
    this.dohServer = '1.1.1.1',
    this.logLevel = 'info',
    this.proxyPort = 2080,
    this.theme = ThemePreference.system,
  });

  /// Light / dark / follow the OS. Default follows the system.
  final ThemePreference theme;

  /// TUN (Android, Windows/Linux with admin rights) or local mixed proxy
  /// on 127.0.0.1:[proxyPort] plus OS system proxy settings.
  final ConnectionMode mode;

  /// Route .ru/.su/.рф and geoip:ru directly, bypassing the proxy.
  final bool ruDirect;

  /// DNS-over-HTTPS server used through the proxy.
  final String dohServer;
  final String logLevel;
  final int proxyPort;

  AppSettings copyWith({
    ConnectionMode? mode,
    bool? ruDirect,
    String? dohServer,
    String? logLevel,
    ThemePreference? theme,
  }) => AppSettings(
    theme: theme ?? this.theme,
    mode: mode ?? this.mode,
    ruDirect: ruDirect ?? this.ruDirect,
    dohServer: dohServer ?? this.dohServer,
    logLevel: logLevel ?? this.logLevel,
    proxyPort: proxyPort,
  );

  Map<String, dynamic> toJson() => {
    'mode': mode.name,
    'ruDirect': ruDirect,
    'dohServer': dohServer,
    'logLevel': logLevel,
    'proxyPort': proxyPort,
    'theme': theme.name,
  };

  factory AppSettings.fromJson(Map<String, dynamic> j) => AppSettings(
    mode: ConnectionMode.values.asNameMap()[j['mode']] ?? ConnectionMode.tun,
    ruDirect: j['ruDirect'] as bool? ?? false,
    dohServer: j['dohServer'] as String? ?? '1.1.1.1',
    logLevel: j['logLevel'] as String? ?? 'info',
    proxyPort: j['proxyPort'] as int? ?? 2080,
    theme: ThemePreference.values.asNameMap()[j['theme']] ?? ThemePreference.system,
  );
}
