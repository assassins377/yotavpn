import 'dart:async';
import 'dart:io';

import '../config/app_settings.dart';
import '../config/config_generator.dart';
import '../profiles/profile.dart';

enum ProfileCheckStatus {
  invalidConfig('Проверьте настройки профиля и его каскада.'),
  dnsFailed('DNS не смог разрешить имя входного сервера.'),
  dnsTimeout('DNS не ответил вовремя.'),
  portUnavailable('Не удалось открыть TCP-соединение с входным сервером.'),
  reservedAddress('Проверка TCP доступна для публичных адресов.'),
  udpResolved(
    'Адрес входного сервера найден. UDP проверяется при подключении VPN.',
  ),
  reachable(
    'TCP-порт входного сервера доступен. VPN проверяется при подключении.',
  );

  const ProfileCheckStatus(this.label);
  final String label;
}

class ProfileCheckResult {
  const ProfileCheckResult({
    required this.type,
    required this.mode,
    required this.status,
    this.literal = false,
    this.hint,
  });
  final bool literal;
  final String? hint;

  final ProfileType type;
  final ConnectionMode mode;
  final ProfileCheckStatus status;

  // Build the clipboard report from known values. Server addresses, names,
  // credentials, raw configurations and errors never enter it.
  String get report =>
      'YotaVPN · Проверка профиля\n'
      'Протокол ${type.name}\n'
      'Режим ${mode == ConnectionMode.tun ? 'TUN' : 'системный прокси'}\n'
      '$steps\n${status.label}${hint == null ? '' : '\n$hint'}';

  String get steps {
    final dns = switch (status) {
      ProfileCheckStatus.invalidConfig => 'пропущен',
      ProfileCheckStatus.dnsFailed => 'ошибка',
      ProfileCheckStatus.dnsTimeout => 'таймаут',
      _ => literal ? 'указан IP' : 'адрес найден',
    };
    final tcp = switch (status) {
      ProfileCheckStatus.reachable => 'доступен',
      ProfileCheckStatus.portUnavailable => 'нет соединения',
      ProfileCheckStatus.udpResolved => 'профиль UDP',
      _ => 'пропущен',
    };
    return 'DNS · $dns\nTCP сервера · $tcp\nТрафик через VPN · туннель не запущен';
  }
}

// Only fixed guidance for the actual entry hop may reach the clipboard.
String? _entryHint(ProfileCheckStatus status, Map<String, dynamic> endpoint) {
  if (status == ProfileCheckStatus.udpResolved) {
    return 'Для Hysteria2 и TUIC нужен UDP. Проверьте, разрешён ли он в этой сети и на порту сервера.';
  }
  if (status != ProfileCheckStatus.reachable) return null;
  final hints = [
    if (endpoint['transport'] case {'type': 'xhttp'})
      'Для XHTTP сверьте путь и режим с настройками сервера. Проверьте поддержку XHTTP в установленном ядре.',
    if (endpoint['tls'] case {'reality': {'enabled': true}})
      'Для REALITY сверьте имя сервера (SNI), открытый ключ и Short ID с данными поставщика.'
    else if (endpoint['tls'] case {'enabled': true})
      'Для TLS проверьте имя сервера (SNI), срок действия сертификата и время на устройстве.',
  ];
  return hints.isEmpty ? null : hints.join(' ');
}

Future<ProfileCheckResult> checkProfile(
  Profile profile,
  AppSettings settings, {
  required List<Profile> profiles,
  required ConfigGenerator generator,
  Future<List<InternetAddress>> Function(String)? resolve,
  Future<void> Function(List<InternetAddress>, int)? checkPort,
}) async {
  var literal = false;
  var endpoint = <String, dynamic>{};
  ProfileCheckResult result(ProfileCheckStatus status) => ProfileCheckResult(
    type: profile.type,
    mode: settings.mode,
    status: status,
    literal: literal,
    hint: _entryHint(status, endpoint),
  );

  try {
    final config = generator.generate(profile, settings, all: profiles);
    final outbounds = config['outbounds'] as List<Map<String, dynamic>>;
    // The last server in the detour chain is dialed from the current network.
    endpoint = outbounds.lastWhere((outbound) => outbound['server'] is String);
  } catch (_) {
    return result(ProfileCheckStatus.invalidConfig);
  }
  final host = endpoint['server'] as String;
  final port = endpoint['server_port'];
  final udp = endpoint['type'] == 'hysteria2' || endpoint['type'] == 'tuic';
  if (host.isEmpty || (!udp && (port is! int || port < 1 || port > 65535))) {
    return result(ProfileCheckStatus.invalidConfig);
  }

  late final List<InternetAddress> addresses;
  try {
    final ip = InternetAddress.tryParse(host);
    literal = ip != null;
    addresses = ip == null
        ? await (resolve ?? InternetAddress.lookup)(host)
              .timeout(const Duration(seconds: 4))
        : [ip];
    if (addresses.isEmpty) return result(ProfileCheckStatus.dnsFailed);
  } on TimeoutException {
    return result(ProfileCheckStatus.dnsTimeout);
  } on SocketException {
    return result(ProfileCheckStatus.dnsFailed);
  } on ArgumentError {
    return result(ProfileCheckStatus.invalidConfig);
  }

  if (udp) return result(ProfileCheckStatus.udpResolved);
  final endpoints = addresses.where(_isProbeAddress).toList();
  if (endpoints.isEmpty) return result(ProfileCheckStatus.reservedAddress);
  try {
    await (checkPort ?? _checkTcpPort)(endpoints, port as int);
    return result(ProfileCheckStatus.reachable);
  } on SocketException {
    return result(ProfileCheckStatus.portUnavailable);
  } on TimeoutException {
    return result(ProfileCheckStatus.portUnavailable);
  }
}

// Limit the preflight TCP connection to public destinations. VPN connections
// and DNS-only checks for UDP profiles are independent of this filter.
bool _isProbeAddress(InternetAddress address) {
  final bytes = address.rawAddress;
  if (bytes.length == 4) return _isPublicIpv4(bytes);
  if (bytes.length != 16) return false;
  final mapped =
      bytes.take(10).every((octet) => octet == 0) &&
      bytes[10] == 255 &&
      bytes[11] == 255;
  final nat64 =
      bytes[0] == 0 &&
      bytes[1] == 0x64 &&
      bytes[2] == 0xff &&
      bytes[3] == 0x9b &&
      bytes.sublist(4, 12).every((octet) => octet == 0);
  if (mapped || nat64) return _isPublicIpv4(bytes.sublist(12));

  // Global unicast space, excluding special-purpose and transition ranges.
  return switch ((bytes[0], bytes[1], bytes[2], bytes[3])) {
    (0x20, 0x01, 0 || 1, _) => false, // 2001::/23
    (0x20, 0x01, 0x0d, 0xb8) => false, // 2001:db8::/32
    (0x20, 0x02, _, _) => false, // 2002::/16
    (0x3f, 0xff, < 0x10, _) => false, // 3fff::/20
    (>= 0x20 && < 0x40, _, _, _) => true,
    _ => false,
  };
}

bool _isPublicIpv4(List<int> bytes) => switch ((bytes[0], bytes[1], bytes[2])) {
  (0 || 10 || 127 || >= 224, _, _) => false,
  (100, >= 64 && <= 127, _) =>
    false, // Shared address space and cloud metadata.
  (169, 254, _) => false,
  (172, >= 16 && <= 31, _) => false,
  (192, 0, 0 || 2) || (192, 88, 99) || (192, 168, _) => false,
  (198, 18 || 19, _) || (198, 51, 100) || (203, 0, 113) => false,
  _ => true,
};

Future<void> _checkTcpPort(List<InternetAddress> addresses, int port) async {
  final elapsed = Stopwatch()..start();
  const budget = Duration(seconds: 4);
  for (final address in addresses) {
    final remaining = budget - elapsed.elapsed;
    if (remaining <= Duration.zero) break;
    try {
      const perAddress = Duration(milliseconds: 1200);
      final timeout = addresses.length == 1 || remaining < perAddress
          ? remaining
          : perAddress;
      final socket = await Socket.connect(address, port, timeout: timeout);
      socket.destroy();
      return;
    } on SocketException {
      // The hostname can resolve to multiple IPv4 and IPv6 addresses.
    }
  }
  throw const SocketException('TCP connection failed');
}
