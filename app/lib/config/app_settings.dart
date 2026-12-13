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
    this.enableIpv6 = false,
    this.blockQuic = false,
    this.autoReconnect = true,
    this.hy2UpMbps = 0,
    this.hy2DownMbps = 0,
    this.directAppPaths = const [],
  });

  /// IPv6 inside the tunnel. Off by default: IPv4-only TUN and DNS (`ipv4_only`)
  /// avoid slow IPv6 fallbacks on servers/networks without IPv6.
  final bool enableIpv6;

  /// Reject QUIC (UDP/443) so browsers and YouTube fall back to TCP, which is
  /// often faster on top of Hysteria2 / cellular networks.
  final bool blockQuic;

  /// Restore an established connection while the app is running.
  final bool autoReconnect;

  /// Default Hysteria2 bandwidth in Mbit/s (0 = auto/BBR) for profiles whose
  /// link has no upmbps/downmbps.
  final int hy2UpMbps;
  final int hy2DownMbps;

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
  final List<String> directAppPaths;

  /// True when both would produce the same connection (everything except the
  /// theme and automatic reconnect, which apply immediately).
  bool sameConnectionAs(AppSettings o) =>
      mode == o.mode &&
      ruDirect == o.ruDirect &&
      dohServer == o.dohServer &&
      logLevel == o.logLevel &&
      proxyPort == o.proxyPort &&
      enableIpv6 == o.enableIpv6 &&
      blockQuic == o.blockQuic &&
      hy2UpMbps == o.hy2UpMbps &&
      hy2DownMbps == o.hy2DownMbps &&
      (mode != ConnectionMode.tun ||
          (directAppPaths.length == o.directAppPaths.length &&
              directAppPaths.indexed.every((item) => item.$2 == o.directAppPaths[item.$1])));

  /// Android always routes through the VpnService TUN: a local proxy (system
  /// proxy mode) would leave other apps' traffic outside any tunnel, so a
  /// saved/requested [ConnectionMode.systemProxy] becomes [ConnectionMode.tun].
  AppSettings normalizedFor({required bool android}) =>
      android && mode != ConnectionMode.tun ? copyWith(mode: ConnectionMode.tun) : this;

  AppSettings copyWith({
    ConnectionMode? mode,
    bool? ruDirect,
    String? dohServer,
    String? logLevel,
    ThemePreference? theme,
    bool? enableIpv6,
    bool? blockQuic,
    bool? autoReconnect,
    int? hy2UpMbps,
    int? hy2DownMbps,
    List<String>? directAppPaths,
  }) => AppSettings(
    enableIpv6: enableIpv6 ?? this.enableIpv6,
    blockQuic: blockQuic ?? this.blockQuic,
    autoReconnect: autoReconnect ?? this.autoReconnect,
    hy2UpMbps: hy2UpMbps ?? this.hy2UpMbps,
    hy2DownMbps: hy2DownMbps ?? this.hy2DownMbps,
    theme: theme ?? this.theme,
    mode: mode ?? this.mode,
    ruDirect: ruDirect ?? this.ruDirect,
    dohServer: dohServer ?? this.dohServer,
    logLevel: logLevel ?? this.logLevel,
    proxyPort: proxyPort,
    directAppPaths: directAppPaths == null ? this.directAppPaths : List.unmodifiable(directAppPaths),
  );

  Map<String, dynamic> toJson() => {
    'mode': mode.name,
    'ruDirect': ruDirect,
    'dohServer': dohServer,
    'logLevel': logLevel,
    'proxyPort': proxyPort,
    'theme': theme.name,
    'enableIpv6': enableIpv6,
    'blockQuic': blockQuic,
    'autoReconnect': autoReconnect,
    'hy2UpMbps': hy2UpMbps,
    'hy2DownMbps': hy2DownMbps,
    if (directAppPaths.isNotEmpty) 'directAppPaths': directAppPaths,
  };

  factory AppSettings.fromJson(Map<String, dynamic> j) => AppSettings(
    mode: ConnectionMode.values.asNameMap()[j['mode']] ?? ConnectionMode.tun,
    ruDirect: j['ruDirect'] as bool? ?? false,
    dohServer: j['dohServer'] as String? ?? '1.1.1.1',
    logLevel: j['logLevel'] as String? ?? 'info',
    proxyPort: j['proxyPort'] as int? ?? 2080,
    theme: ThemePreference.values.asNameMap()[j['theme']] ?? ThemePreference.system,
    enableIpv6: j['enableIpv6'] as bool? ?? false,
    blockQuic: j['blockQuic'] as bool? ?? false,
    autoReconnect: j['autoReconnect'] as bool? ?? true,
    hy2UpMbps: _nonNegative(j['hy2UpMbps']),
    hy2DownMbps: _nonNegative(j['hy2DownMbps']),
    directAppPaths: switch (j['directAppPaths']) {
      final List paths => List.unmodifiable(paths.whereType<String>().where(isWindowsExecutablePath)),
      _ => const [],
    },
  );

  static int _nonNegative(Object? v) => v is num && v > 0 ? v.toInt() : 0;
}

/// Accept local or UNC Windows executable paths. Reject relative paths and
/// wildcard input so a saved rule always identifies one executable.
bool isWindowsExecutablePath(String path) {
  final absolute = RegExp(r'^(?:[A-Za-z]:\\|\\\\[^\\]+\\[^\\]+\\)');
  return absolute.hasMatch(path) && path.toLowerCase().endsWith('.exe') && !RegExp(r'[<>|?*"\x00-\x1f]').hasMatch(path);
}
