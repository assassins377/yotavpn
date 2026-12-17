import 'dart:math';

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

  static String newId() {
    final r = Random.secure();
    return List.generate(8, (_) => r.nextInt(256).toRadixString(16).padLeft(2, '0')).join();
  }

  String get displayAddress => server.contains(':') ? '[$server]:$port' : '$server:$port';

  String get protocolLabel {
    switch (type) {
      case ProfileType.vless:
        final sec = security == 'none' ? '' : '+${security.toUpperCase()}';
        return 'VLESS$sec/${transport.toUpperCase()}';
      case ProfileType.hysteria2:
        return 'Hysteria2';
      case ProfileType.tuic:
        return 'TUIC';
      case ProfileType.shadowsocks:
        return method.startsWith('2022-') ? 'Shadowsocks-2022' : 'Shadowsocks';
      case ProfileType.trojan:
        return 'Trojan/${transport.toUpperCase()}';
      case ProfileType.vmess:
        return 'VMess/${transport.toUpperCase()}';
    }
  }

  Profile copyWith({String? name, String? detourId, bool clearDetour = false}) {
    final j = toJson();
    if (name != null) j['name'] = name;
    if (clearDetour) {
      j.remove('detourId');
    } else if (detourId != null) {
      j['detourId'] = detourId;
    }
    return Profile.fromJson(j);
  }

  Map<String, dynamic> toJson() => {
    'id': id,
    'name': name,
    'type': type.name,
    'server': server,
    'port': port,
    'uuid': uuid,
    'flow': flow,
    'security': security,
    'sni': sni,
    'fingerprint': fingerprint,
    'publicKey': publicKey,
    'shortId': shortId,
    'alpn': alpn,
    'transport': transport,
    'serviceName': serviceName,
    'path': path,
    'hostHeader': hostHeader,
    if (xhttpMode.isNotEmpty) 'xhttpMode': xhttpMode,
    if (xPaddingBytes.isNotEmpty) 'xPaddingBytes': xPaddingBytes,
    if (scMaxEachPostBytes.isNotEmpty) 'scMaxEachPostBytes': scMaxEachPostBytes,
    if (scMinPostsIntervalMs.isNotEmpty) 'scMinPostsIntervalMs': scMinPostsIntervalMs,
    'password': password,
    'obfs': obfs,
    'obfsPassword': obfsPassword,
    'insecure': insecure,
    'serverPorts': serverPorts,
    'hopInterval': hopInterval,
    'method': method,
    'plugin': plugin,
    'pluginOpts': pluginOpts,
    'congestion': congestion,
    'udpRelayMode': udpRelayMode,
    'alterId': alterId,
    'cipher': cipher,
    if (detourId != null) 'detourId': detourId,
    if (subscriptionId != null) 'subscriptionId': subscriptionId,
    if (upMbps != null) 'upMbps': upMbps,
    if (downMbps != null) 'downMbps': downMbps,
  };

  /// Fields that are credentials and must never be written to
  /// SharedPreferences (kept in the [SecretStore] instead).
  static const secretFields = ['uuid', 'password', 'obfsPassword'];

  /// Everything except [secretFields]: safe for plain-text settings storage.
  Map<String, dynamic> toPublicJson() => toJson()..removeWhere((k, _) => secretFields.contains(k));

  /// Only the non-empty credentials, or an empty map.
  Map<String, String> secretsJson() => {
    if (uuid.isNotEmpty) 'uuid': uuid,
    if (password.isNotEmpty) 'password': password,
    if (obfsPassword.isNotEmpty) 'obfsPassword': obfsPassword,
  };

  bool get hasSecrets => uuid.isNotEmpty || password.isNotEmpty || obfsPassword.isNotEmpty;

  /// Copy with credentials taken from [secrets] (as produced by [secretsJson]).
  Profile withSecrets(Map<String, dynamic> secrets) {
    final j = toJson();
    for (final k in secretFields) {
      j[k] = secrets[k] as String? ?? '';
    }
    return Profile.fromJson(j);
  }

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
  );
}
