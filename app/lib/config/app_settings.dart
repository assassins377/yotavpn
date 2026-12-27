import 'platform_rules.dart';
import 'route_rule.dart';

export 'platform_rules.dart';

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

/// Where an automatic connect looks for a server. Manual keeps the selected profile.
enum SmartConnectMode {
  manual,
  subscription,
  group,
  favorites;

  String get label => switch (this) {
    SmartConnectMode.manual => 'Вручную',
    SmartConnectMode.subscription => 'Подписка',
    SmartConnectMode.group => 'Группа',
    SmartConnectMode.favorites => 'Избранное',
  };
}

/// Which Android apps enter the VPN tunnel. An empty package list keeps every app.
enum AndroidSplit {
  all,
  onlySelected,
  exceptSelected;

  String get label => switch (this) {
    AndroidSplit.all => 'Все приложения',
    AndroidSplit.onlySelected => 'Только выбранные',
    AndroidSplit.exceptSelected => 'Все, кроме выбранных',
  };
}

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
    this.blockEncryptedDns = false,
    this.autoReconnect = true,
    this.hy2UpMbps = 0,
    this.hy2DownMbps = 0,
    this.directAppPaths = const [],
    this.androidSplit = AndroidSplit.all,
    this.androidPackages = const [],
    this.smartMode = SmartConnectMode.manual,
    this.allowExperimentalCandidates = false,
    this.smartSubscriptionId,
    this.smartGroup = '',
    this.probeParallelism = 3,
    this.routeMode = RouteMode.legacy,
    this.customDefault = RouteAction.vpn,
    this.rules = const [],
    this.categories = const [],
  });

  /// IPv6 inside the tunnel. Off by default: IPv4-only TUN and DNS (`ipv4_only`)
  /// avoid slow IPv6 fallbacks on servers/networks without IPv6.
  final bool enableIpv6;

  /// Reject QUIC (UDP/443) so browsers and YouTube fall back to TCP, which is
  /// often faster on top of Hysteria2 / cellular networks.
  final bool blockQuic;

  /// Reject DNS-over-TLS (port 853) and DNS-over-HTTPS to well-known public
  /// resolvers (port 443), so applications fall back to plain DNS that the
  /// core hijacks. Off by default.
  final bool blockEncryptedDns;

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

  /// Android per-app tunnel. [AndroidSplit.all] ignores [androidPackages].
  final AndroidSplit androidSplit;
  final List<String> androidPackages;

  /// Automatic server choice. It does not change the tunnel of an already
  /// selected profile, so it is not part of [sameConnectionAs].
  final SmartConnectMode smartMode;

  /// Automatic Smart Connect may try an experimental XHTTP profile only after
  /// the user turns this on. A manually selected profile is unaffected.
  final bool allowExperimentalCandidates;

  final String? smartSubscriptionId;
  final String smartGroup;

  /// How many profiles a check may dial at once. The default is 3.
  final int probeParallelism;

  /// [RouteMode.legacy] reproduces the routing used before split tunneling.
  final RouteMode routeMode;

  /// Default action when [routeMode] is [RouteMode.custom].
  final RouteAction customDefault;

  /// User rules. Ignored by the generator while [routeMode] is legacy or all.
  final List<RouteRule> rules;

  /// Optional sing-geosite categories. Russian sites stay on [ruDirect].
  final List<CategoryChoice> categories;

  bool get needsPreparedRuleSets {
    if (routeMode == RouteMode.all) return false;
    if (routeMode == RouteMode.legacy) return ruDirect;
    return ruDirect ||
        categories.any((choice) => choice.enabled) ||
        rules.any((rule) => rule.enabled && rule.condition == RouteCondition.ruleSet);
  }

  /// Packages that actually change the tunnel. The all-apps mode and an empty list do not.
  List<String> get effectiveAndroidPackages => androidSplit == AndroidSplit.all
      ? const []
      : _androidPackages(androidPackages);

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
      blockEncryptedDns == o.blockEncryptedDns &&
      hy2UpMbps == o.hy2UpMbps &&
      hy2DownMbps == o.hy2DownMbps &&
      (mode != ConnectionMode.tun ||
          (directAppPaths.length == o.directAppPaths.length &&
              directAppPaths.indexed.every(
                (item) => item.$2 == o.directAppPaths[item.$1],
              ))) &&
      _samePackages(effectiveAndroidPackages, o.effectiveAndroidPackages) &&
      routeMode == o.routeMode &&
      customDefault == o.customDefault &&
      _sameRules(rules, o.rules) &&
      _sameCategories(categories, o.categories);

  /// Android always routes through the VpnService TUN: a local proxy (system
  /// proxy mode) would leave other apps' traffic outside any tunnel, so a
  /// saved/requested [ConnectionMode.systemProxy] becomes [ConnectionMode.tun].
  AppSettings normalizedFor({required bool android}) =>
      android && mode != ConnectionMode.tun
      ? copyWith(mode: ConnectionMode.tun)
      : this;

  AppSettings copyWith({
    ConnectionMode? mode,
    bool? ruDirect,
    String? dohServer,
    String? logLevel,
    ThemePreference? theme,
    bool? enableIpv6,
    bool? blockQuic,
    bool? blockEncryptedDns,
    bool? autoReconnect,
    int? hy2UpMbps,
    int? hy2DownMbps,
    List<String>? directAppPaths,
    AndroidSplit? androidSplit,
    List<String>? androidPackages,
    SmartConnectMode? smartMode,
    bool? allowExperimentalCandidates,
    String? smartSubscriptionId,
    bool clearSmartSubscription = false,
    String? smartGroup,
    int? probeParallelism,
    RouteMode? routeMode,
    RouteAction? customDefault,
    List<RouteRule>? rules,
    List<CategoryChoice>? categories,
  }) => AppSettings(
    enableIpv6: enableIpv6 ?? this.enableIpv6,
    blockQuic: blockQuic ?? this.blockQuic,
    blockEncryptedDns: blockEncryptedDns ?? this.blockEncryptedDns,
    autoReconnect: autoReconnect ?? this.autoReconnect,
    hy2UpMbps: hy2UpMbps ?? this.hy2UpMbps,
    hy2DownMbps: hy2DownMbps ?? this.hy2DownMbps,
    theme: theme ?? this.theme,
    mode: mode ?? this.mode,
    ruDirect: ruDirect ?? this.ruDirect,
    dohServer: dohServer ?? this.dohServer,
    logLevel: logLevel ?? this.logLevel,
    proxyPort: proxyPort,
    directAppPaths: directAppPaths == null
        ? this.directAppPaths
        : List.unmodifiable(directAppPaths),
    androidSplit: androidSplit ?? this.androidSplit,
    androidPackages: androidPackages == null
        ? this.androidPackages
        : _androidPackages(androidPackages),
    smartMode: smartMode ?? this.smartMode,
    allowExperimentalCandidates: allowExperimentalCandidates ?? this.allowExperimentalCandidates,
    smartSubscriptionId: clearSmartSubscription ? null : smartSubscriptionId ?? this.smartSubscriptionId,
    smartGroup: smartGroup ?? this.smartGroup,
    probeParallelism: (probeParallelism ?? this.probeParallelism).clamp(1, 8),
    routeMode: routeMode ?? this.routeMode,
    customDefault: customDefault ?? this.customDefault,
    rules: rules == null ? this.rules : List.unmodifiable(rules),
    categories: categories == null ? this.categories : List.unmodifiable(categories),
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
    if (blockEncryptedDns) 'blockEncryptedDns': true,
    'autoReconnect': autoReconnect,
    'hy2UpMbps': hy2UpMbps,
    'hy2DownMbps': hy2DownMbps,
    if (directAppPaths.isNotEmpty) 'directAppPaths': directAppPaths,
    if (androidSplit != AndroidSplit.all) 'androidSplit': androidSplit.name,
    if (androidPackages.isNotEmpty) 'androidPackages': androidPackages,
    if (smartMode != SmartConnectMode.manual) 'smartMode': smartMode.name,
    if (allowExperimentalCandidates) 'allowExperimentalCandidates': true,
    if (smartSubscriptionId != null) 'smartSubscriptionId': smartSubscriptionId,
    if (smartGroup.isNotEmpty) 'smartGroup': smartGroup,
    if (probeParallelism != 3) 'probeParallelism': probeParallelism,
    'routeMode': routeMode.name,
    if (customDefault != RouteAction.vpn) 'customDefault': customDefault.name,
    if (rules.isNotEmpty) 'rules': [for (final rule in rules) rule.toJson()],
    if (categories.isNotEmpty) 'categories': [for (final choice in categories) choice.toJson()],
  };

  factory AppSettings.fromJson(Map<String, dynamic> j) {
    final routing = migrateRouting(j);
    return AppSettings(
    mode: ConnectionMode.values.asNameMap()[j['mode']] ?? ConnectionMode.tun,
    ruDirect: routing.ruDirect,
    dohServer: j['dohServer'] as String? ?? '1.1.1.1',
    logLevel: j['logLevel'] as String? ?? 'info',
    proxyPort: j['proxyPort'] as int? ?? 2080,
    theme:
        ThemePreference.values.asNameMap()[j['theme']] ??
        ThemePreference.system,
    enableIpv6: j['enableIpv6'] as bool? ?? false,
    blockQuic: j['blockQuic'] as bool? ?? false,
    blockEncryptedDns: j['blockEncryptedDns'] == true,
    autoReconnect: j['autoReconnect'] as bool? ?? true,
    hy2UpMbps: _nonNegative(j['hy2UpMbps']),
    hy2DownMbps: _nonNegative(j['hy2DownMbps']),
    directAppPaths: switch (j['directAppPaths']) {
      final List paths => List.unmodifiable(
        paths.whereType<String>().where(isWindowsExecutablePath),
      ),
      _ => const [],
    },
    androidSplit:
        AndroidSplit.values.asNameMap()[j['androidSplit']] ?? AndroidSplit.all,
    androidPackages: switch (j['androidPackages']) {
      final List packages => _androidPackages(packages.whereType<String>()),
      _ => const [],
    },
    smartMode: SmartConnectMode.values.asNameMap()[j['smartMode']] ?? SmartConnectMode.manual,
    allowExperimentalCandidates: j['allowExperimentalCandidates'] == true,
    smartSubscriptionId: switch (j['smartSubscriptionId']) {
      final String id when id.isNotEmpty && id.length <= 80 => id,
      _ => null,
    },
    smartGroup: switch (j['smartGroup']) {
      final String name when name.trim().isNotEmpty => name.trim().length <= 80 ? name.trim() : name.trim().substring(0, 80),
      _ => '',
    },
    probeParallelism: switch (j['probeParallelism']) {
      final int value when value >= 1 && value <= 8 => value,
      _ => 3,
    },
    routeMode: routing.mode,
    customDefault: routing.customDefault,
    rules: routing.rules,
    categories: routing.categories,
    );
  }

  static int _nonNegative(Object? v) => v is num && v > 0 ? v.toInt() : 0;

  static bool _samePackages(List<String> a, List<String> b) =>
      a.length == b.length && a.indexed.every((item) => item.$2 == b[item.$1]);

  static bool _sameRules(List<RouteRule> a, List<RouteRule> b) {
    if (a.length != b.length) return false;
    for (var i = 0; i < a.length; i++) {
      final left = a[i];
      final right = b[i];
      if (left.id != right.id ||
          left.name != right.name ||
          left.enabled != right.enabled ||
          left.condition != right.condition ||
          left.action != right.action ||
          left.priority != right.priority ||
          left.description != right.description ||
          left.values.length != right.values.length) {
        return false;
      }
      for (var v = 0; v < left.values.length; v++) {
        if (left.values[v] != right.values[v]) return false;
      }
    }
    return true;
  }

  static bool _sameCategories(List<CategoryChoice> a, List<CategoryChoice> b) {
    if (a.length != b.length) return false;
    for (var i = 0; i < a.length; i++) {
      if (a[i].id != b[i].id || a[i].enabled != b[i].enabled || a[i].action != b[i].action) return false;
    }
    return true;
  }

  static List<String> _androidPackages(Iterable<String> packages) {
    final seen = <String>{};
    final accepted = <String>[];
    for (final package in packages) {
      if (!isAndroidPackageName(package) || !seen.add(package)) continue;
      accepted.add(package);
      if (accepted.length == 200) break;
    }
    return List.unmodifiable(accepted);
  }
}


