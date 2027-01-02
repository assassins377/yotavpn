import 'dart:convert';
import 'dart:math';

typedef ProfileCredentials = ({String uuid, String password, String obfsPassword});

extension CredentialJson on ProfileCredentials {
  Map<String, String> toJson() => {
    if (uuid.isNotEmpty) 'uuid': uuid,
    if (password.isNotEmpty) 'password': password,
    if (obfsPassword.isNotEmpty) 'obfsPassword': obfsPassword,
  };

  bool get isEmpty => uuid.isEmpty && password.isEmpty && obfsPassword.isEmpty;
}

enum ProfileType { vless, hysteria2, tuic, shadowsocks, trojan, vmess }

/// A single server profile. Only the fields relevant to [type] are used.
class Profile {
  Profile({
    String? id,
    required this.name,
    required this.type,
    required this.server,
    required this.port,
    this.uuid = '',
    this.flow = '',
    this.security = 'none',
    this.sni = '',
    this.fingerprint = '',
    this.publicKey = '',
    this.shortId = '',
    this.alpn = const [],
    this.transport = 'tcp',
    this.serviceName = '',
    this.path = '',
    this.hostHeader = '',
    this.xhttpMode = '',
    this.xPaddingBytes = '',
    this.scMaxEachPostBytes = '',
    this.scMinPostsIntervalMs = '',
    this.password = '',
    this.obfs = '',
    this.obfsPassword = '',
    this.insecure = false,
    this.serverPorts = const [],
    this.hopInterval = '',
    this.method = '',
    this.plugin = '',
    this.pluginOpts = '',
    this.congestion = '',
    this.udpRelayMode = '',
    this.alterId = 0,
    this.cipher = '',
    this.detourId,
    this.subscriptionId,
    this.upMbps,
    this.downMbps,
    this.favorite = false,
    this.customGroup = '',
    this.importedName,
    this.delayMs,
    this.checkedAt,
    this.connectedAt,
    this.consecutiveErrors = 0,
  }) : id = id ?? newId();

  final String id;
  final String name;
  final ProfileType type;
  final String server;
  final int port;

  // VLESS / VMess / TUIC
  final String uuid;
  final String flow;

  /// none | tls | reality
  final String security;
  final String sni;
  final String fingerprint;
  final String publicKey;
  final String shortId;
  final List<String> alpn;

  /// tcp | grpc | ws | httpupgrade | http | xhttp
  final String transport;
  final String serviceName;
  final String path;
  final String hostHeader;

  /// XHTTP mode: auto | packet-up | stream-up | stream-one. Empty outside XHTTP.
  final String xhttpMode;
  final String xPaddingBytes;
  final String scMaxEachPostBytes;
  final String scMinPostsIntervalMs;

  /// True for the experimental XHTTP transport. It is not an automatic candidate.
  bool get experimentalTransport => transport == 'xhttp';

  // Hysteria2 / Trojan / TUIC / Shadowsocks secret
  final String password;
  final String obfs;
  final String obfsPassword;
  final bool insecure;

  /// Hysteria2 port hopping, sing-box format ("20000:30000").
  final List<String> serverPorts;
  final String hopInterval;

  // Shadowsocks
  final String method;
  final String plugin;
  final String pluginOpts;

  // TUIC
  final String congestion;
  final String udpRelayMode;

  // VMess
  final int alterId;
  final String cipher;

  /// Optional id of another profile this one is chained through
  /// (sing-box `detour`): traffic goes app -> detour profile -> this profile.
  final String? detourId;
  final String? subscriptionId;

  /// Hysteria2 bandwidth hints in Mbit/s (null = not set, use app default / BBR).
  final int? upMbps;
  final int? downMbps;

  /// User flag. A subscription refresh must not clear it.
  final bool favorite;

  /// User-defined group name. Empty means the profile is not in a custom group.
  final String customGroup;

  /// Name last received from the subscription. Differs from [name] after a rename.
  final String? importedName;

  /// Last measured delay in milliseconds. Checks write it through the compact
  /// stats store; a measurement does not rewrite the whole profile catalog.
  final int? delayMs;

  /// When [delayMs] was measured.
  final DateTime? checkedAt;

  /// When this profile last connected successfully.
  final DateTime? connectedAt;

  /// Failed checks in a row. Reset only by a later successful check.
  final int consecutiveErrors;

  static String newId() {
    final r = Random.secure();
    return List.generate(8, (_) => r.nextInt(256).toRadixString(16).padLeft(2, '0')).join();
  }

  String get displayAddress => server.contains(':') ? '[$server]:$port' : '$server:$port';

  /// Local fields. They do not make two connections different.
  static const connectionIgnoredFields = {
    'id',
    'name',
    'detourId',
    'subscriptionId',
    'favorite',
    'customGroup',
    'importedName',
    'delayMs',
    'checkedAt',
    'connectedAt',
    'consecutiveErrors',
  };

  /// Identity of the connection. The same address and port with a different
  /// password, UUID or transport are different profiles.
  String get connectionKey => jsonEncode(toJson()..removeWhere((key, _) => connectionIgnoredFields.contains(key)));

  String get protocolLabel {
    final securitySuffix = security == 'none' ? '' : '+${security.toUpperCase()}';
    final label = switch (type) {
      ProfileType.vless => 'VLESS$securitySuffix/${transport.toUpperCase()}',
      ProfileType.hysteria2 => 'Hysteria2',
      ProfileType.tuic => 'TUIC',
      ProfileType.shadowsocks => method.startsWith('2022-') ? 'Shadowsocks-2022' : 'Shadowsocks',
      ProfileType.trojan => 'Trojan/${transport.toUpperCase()}',
      ProfileType.vmess => 'VMess/${transport.toUpperCase()}',
    };
    return experimentalTransport ? '$label, эксперимент' : label;
  }

  Profile copyWith({
    String? name,
    String? detourId,
    bool clearDetour = false,
    bool? favorite,
    String? customGroup,
    String? importedName,
    bool clearImportedName = false,
    int? delayMs,
    bool clearDelay = false,
    DateTime? checkedAt,
    bool clearCheckedAt = false,
    DateTime? connectedAt,
    bool clearConnectedAt = false,
    int? consecutiveErrors,
    bool clearSubscription = false,
    String? uuid,
    String? password,
    String? obfsPassword,
  }) => Profile(
    id: id,
    name: name ?? this.name,
    type: type,
    server: server,
    port: port,
    uuid: uuid ?? this.uuid,
    flow: flow,
    security: security,
    sni: sni,
    fingerprint: fingerprint,
    publicKey: publicKey,
    shortId: shortId,
    alpn: alpn,
    transport: transport,
    serviceName: serviceName,
    path: path,
    hostHeader: hostHeader,
    xhttpMode: xhttpMode,
    xPaddingBytes: xPaddingBytes,
    scMaxEachPostBytes: scMaxEachPostBytes,
    scMinPostsIntervalMs: scMinPostsIntervalMs,
    password: password ?? this.password,
    obfs: obfs,
    obfsPassword: obfsPassword ?? this.obfsPassword,
    insecure: insecure,
    serverPorts: serverPorts,
    hopInterval: hopInterval,
    method: method,
    plugin: plugin,
    pluginOpts: pluginOpts,
    congestion: congestion,
    udpRelayMode: udpRelayMode,
    alterId: alterId,
    cipher: cipher,
    detourId: clearDetour ? null : detourId ?? this.detourId,
    subscriptionId: clearSubscription ? null : subscriptionId,
    upMbps: upMbps,
    downMbps: downMbps,
    favorite: favorite ?? this.favorite,
    customGroup: customGroup ?? this.customGroup,
    importedName: clearSubscription || clearImportedName ? null : importedName ?? this.importedName,
    delayMs: clearDelay ? null : _nonNegative(delayMs ?? this.delayMs),
    checkedAt: clearCheckedAt ? null : (checkedAt ?? this.checkedAt)?.toUtc(),
    connectedAt: clearConnectedAt ? null : (connectedAt ?? this.connectedAt)?.toUtc(),
    consecutiveErrors: _nonNegative(consecutiveErrors ?? this.consecutiveErrors) ?? 0,
  );

  Map<String, dynamic> toJson() => _json(public: false);

  // The full field order also defines connectionKey and persisted stat stamps.
  // Only the public catalog may omit values restored by fromJson defaults.
  Map<String, dynamic> _json({required bool public}) => {
    'id': id,
    'name': name,
    'type': type.name,
    'server': server,
    'port': port,
    if (!public) 'uuid': uuid,
    if (!public || flow.isNotEmpty) 'flow': flow,
    if (!public || security != 'none') 'security': security,
    if (!public || sni.isNotEmpty) 'sni': sni,
    if (!public || fingerprint.isNotEmpty) 'fingerprint': fingerprint,
    if (!public || publicKey.isNotEmpty) 'publicKey': publicKey,
    if (!public || shortId.isNotEmpty) 'shortId': shortId,
    if (!public || alpn.isNotEmpty) 'alpn': alpn,
    if (!public || transport != 'tcp') 'transport': transport,
    if (!public || serviceName.isNotEmpty) 'serviceName': serviceName,
    if (!public || path.isNotEmpty) 'path': path,
    if (!public || hostHeader.isNotEmpty) 'hostHeader': hostHeader,
    if (xhttpMode.isNotEmpty) 'xhttpMode': xhttpMode,
    if (xPaddingBytes.isNotEmpty) 'xPaddingBytes': xPaddingBytes,
    if (scMaxEachPostBytes.isNotEmpty) 'scMaxEachPostBytes': scMaxEachPostBytes,
    if (scMinPostsIntervalMs.isNotEmpty) 'scMinPostsIntervalMs': scMinPostsIntervalMs,
    if (!public) 'password': password,
    if (!public || obfs.isNotEmpty) 'obfs': obfs,
    if (!public) 'obfsPassword': obfsPassword,
    if (!public || insecure) 'insecure': insecure,
    if (!public || serverPorts.isNotEmpty) 'serverPorts': serverPorts,
    if (!public || hopInterval.isNotEmpty) 'hopInterval': hopInterval,
    if (!public || method.isNotEmpty) 'method': method,
    if (!public || plugin.isNotEmpty) 'plugin': plugin,
    if (!public || pluginOpts.isNotEmpty) 'pluginOpts': pluginOpts,
    if (!public || congestion.isNotEmpty) 'congestion': congestion,
    if (!public || udpRelayMode.isNotEmpty) 'udpRelayMode': udpRelayMode,
    if (!public || alterId != 0) 'alterId': alterId,
    if (!public || cipher.isNotEmpty) 'cipher': cipher,
    if (detourId != null) 'detourId': detourId,
    if (subscriptionId != null) 'subscriptionId': subscriptionId,
    if (upMbps != null) 'upMbps': upMbps,
    if (downMbps != null) 'downMbps': downMbps,
    if (favorite) 'favorite': true,
    if (customGroup.isNotEmpty) 'customGroup': customGroup,
    if (importedName != null) 'importedName': importedName,
    if (delayMs != null) 'delayMs': delayMs,
    if (checkedAt != null) 'checkedAt': checkedAt!.toUtc().toIso8601String(),
    if (connectedAt != null) 'connectedAt': connectedAt!.toUtc().toIso8601String(),
    if (consecutiveErrors != 0) 'consecutiveErrors': consecutiveErrors,
  };

  /// Fields that are credentials and must never be written to
  /// SharedPreferences (kept in the [SecretStore] instead).
  static const secretFields = ['uuid', 'password', 'obfsPassword'];

  /// Everything except [secretFields]: safe for plain-text settings storage.
  Map<String, dynamic> toPublicJson() => _json(public: true);

  ProfileCredentials get credentials => (uuid: uuid, password: password, obfsPassword: obfsPassword);

  Map<String, String> secretsJson() => credentials.toJson();

  bool get hasSecrets => !credentials.isEmpty;

  /// Copy with credentials taken from [secrets] (as produced by [secretsJson]).
  Profile withSecrets(Map<String, dynamic> secrets) => copyWith(
    uuid: secrets['uuid'] as String? ?? '',
    password: secrets['password'] as String? ?? '',
    obfsPassword: secrets['obfsPassword'] as String? ?? '',
  );

  factory Profile.fromJson(Map<String, dynamic> j) => Profile(
    id: j['id'] as String?,
    name: j['name'] as String? ?? '',
    type: ProfileType.values.byName(j['type'] as String),
    server: j['server'] as String,
    port: j['port'] as int,
    uuid: j['uuid'] as String? ?? '',
    flow: j['flow'] as String? ?? '',
    security: j['security'] as String? ?? 'none',
    sni: j['sni'] as String? ?? '',
    fingerprint: j['fingerprint'] as String? ?? '',
    publicKey: j['publicKey'] as String? ?? '',
    shortId: j['shortId'] as String? ?? '',
    alpn: (j['alpn'] as List?)?.cast<String>() ?? const [],
    transport: j['transport'] as String? ?? 'tcp',
    serviceName: j['serviceName'] as String? ?? '',
    path: j['path'] as String? ?? '',
    hostHeader: j['hostHeader'] as String? ?? '',
    xhttpMode: j['xhttpMode'] as String? ?? '',
    xPaddingBytes: j['xPaddingBytes'] as String? ?? '',
    scMaxEachPostBytes: j['scMaxEachPostBytes'] as String? ?? '',
    scMinPostsIntervalMs: j['scMinPostsIntervalMs'] as String? ?? '',
    password: j['password'] as String? ?? '',
    obfs: j['obfs'] as String? ?? '',
    obfsPassword: j['obfsPassword'] as String? ?? '',
    insecure: j['insecure'] as bool? ?? false,
    serverPorts: (j['serverPorts'] as List?)?.cast<String>() ?? const [],
    hopInterval: j['hopInterval'] as String? ?? '',
    method: j['method'] as String? ?? '',
    plugin: j['plugin'] as String? ?? '',
    pluginOpts: j['pluginOpts'] as String? ?? '',
    congestion: j['congestion'] as String? ?? '',
    udpRelayMode: j['udpRelayMode'] as String? ?? '',
    alterId: j['alterId'] as int? ?? 0,
    cipher: j['cipher'] as String? ?? '',
    detourId: j['detourId'] as String?,
    subscriptionId: j['subscriptionId'] as String?,
    upMbps: (j['upMbps'] as num?)?.toInt(),
    downMbps: (j['downMbps'] as num?)?.toInt(),
    favorite: j['favorite'] == true,
    customGroup: j['customGroup'] as String? ?? '',
    importedName: j['importedName'] as String?,
    delayMs: _nonNegative(j['delayMs']),
    checkedAt: j['checkedAt'] == null ? null : DateTime.tryParse(j['checkedAt'] as String),
    connectedAt: j['connectedAt'] == null ? null : DateTime.tryParse(j['connectedAt'] as String),
    consecutiveErrors: _nonNegative(j['consecutiveErrors']) ?? 0,
  );

  static int? _nonNegative(Object? value) {
    final parsed = (value as num?)?.toInt();
    if (parsed == null || parsed < 0) return null;
    return parsed;
  }
}

/// Groups profiles whose connection parameters match. Address and port alone
/// do not. Callers must not merge rows from different subscriptions.
List<List<Profile>> duplicateProfileGroups(List<Profile> profiles) {
  final grouped = <String, List<Profile>>{};
  for (final profile in profiles) {
    (grouped[profile.connectionKey] ??= []).add(profile);
  }
  return [
    for (final group in grouped.values)
      if (group.length > 1) group,
  ];
}
