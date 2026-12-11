import 'dart:math';

enum ProfileType { vless, hysteria2 }

/// A single server profile. Only fields relevant to [type] are used.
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
    this.password = '',
    this.obfs = '',
    this.obfsPassword = '',
    this.insecure = false,
    this.detourId,
  }) : id = id ?? newId();

  final String id;
  final String name;
  final ProfileType type;
  final String server;
  final int port;

  // VLESS
  final String uuid;
  final String flow;

  /// none | tls | reality
  final String security;
  final String sni;
  final String fingerprint;
  final String publicKey;
  final String shortId;
  final List<String> alpn;

  /// tcp | grpc | ws
  final String transport;
  final String serviceName;
  final String path;
  final String hostHeader;

  // Hysteria2
  final String password;
  final String obfs;
  final String obfsPassword;
  final bool insecure;

  /// Optional id of another profile this one is chained through
  /// (sing-box `detour`): traffic goes app -> detour profile -> this profile.
  final String? detourId;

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
    }
  }

  Profile copyWith({String? name, String? detourId, bool clearDetour = false}) => Profile(
    id: id,
    name: name ?? this.name,
    type: type,
    server: server,
    port: port,
    uuid: uuid,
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
    password: password,
    obfs: obfs,
    obfsPassword: obfsPassword,
    insecure: insecure,
    detourId: clearDetour ? null : (detourId ?? this.detourId),
  );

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
    'password': password,
    'obfs': obfs,
    'obfsPassword': obfsPassword,
    'insecure': insecure,
    if (detourId != null) 'detourId': detourId,
  };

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
    password: j['password'] as String? ?? '',
    obfs: j['obfs'] as String? ?? '',
    obfsPassword: j['obfsPassword'] as String? ?? '',
    insecure: j['insecure'] as bool? ?? false,
    detourId: j['detourId'] as String?,
  );
}
