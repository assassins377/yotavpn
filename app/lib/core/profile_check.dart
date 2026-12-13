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
  reservedAddress('Для служебного адреса проверка порта недоступна.'),
  udpResolved('Адрес входного сервера найден. UDP проверяется при подключении VPN.'),
  reachable('TCP-порт входного сервера доступен. VPN проверяется при подключении.');

  const ProfileCheckStatus(this.label);
  final String label;
}

class ProfileCheckResult {
  const ProfileCheckResult({required this.type, required this.mode, required this.status});

  final ProfileType type;
  final ConnectionMode mode;
  final ProfileCheckStatus status;

  // Build the clipboard report from known values. Server addresses, names,
  // credentials, raw configurations and errors never enter it.
  String get report =>
      'YotaVPN · Проверка профиля\n'
      'Протокол ${type.name}\n'
      'Режим ${mode == ConnectionMode.tun ? 'TUN' : 'системный прокси'}\n'
      '${status.label}';
}

Future<ProfileCheckResult> checkProfile(
  Profile profile,
  AppSettings settings, {
  required List<Profile> profiles,
  required ConfigGenerator generator,
  Future<List<InternetAddress>> Function(String)? resolve,
  Future<void> Function(List<InternetAddress>, int)? checkPort,
}) async {
  ProfileCheckResult result(ProfileCheckStatus status) =>
      ProfileCheckResult(type: profile.type, mode: settings.mode, status: status);

  late final Map<String, dynamic> endpoint;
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
    addresses = ip == null ? await (resolve ?? InternetAddress.lookup)(host).timeout(const Duration(seconds: 4)) : [ip];
    if (addresses.isEmpty) return result(ProfileCheckStatus.dnsFailed);
  } on TimeoutException {
    return result(ProfileCheckStatus.dnsTimeout);
  } on SocketException {
    return result(ProfileCheckStatus.dnsFailed);
  } on ArgumentError {
    return result(ProfileCheckStatus.invalidConfig);
  }

  final endpoints = addresses.where(_isProbeAddress).toList();
  if (endpoints.isEmpty) return result(ProfileCheckStatus.reservedAddress);
  if (udp) return result(ProfileCheckStatus.udpResolved);
  try {
    await (checkPort ?? _checkTcpPort)(endpoints, port as int);
    return result(ProfileCheckStatus.reachable);
  } on SocketException {
    return result(ProfileCheckStatus.portUnavailable);
  } on TimeoutException {
    return result(ProfileCheckStatus.portUnavailable);
  }
}

// Link-local infrastructure is outside the scope of a profile port check.
// Also exclude cloud metadata addresses outside the link-local ranges.
final _metadataHosts = {InternetAddress('100.100.100.200'), InternetAddress('fd00:ec2::254')};

bool _isProbeAddress(InternetAddress address) {
  final bytes = address.rawAddress;
  final mapped =
      bytes.length == 16 && bytes.take(10).every((octet) => octet == 0) && bytes[10] == 255 && bytes[11] == 255;
  final actual = mapped ? InternetAddress.fromRawAddress(bytes.sublist(12)) : address;
  return !actual.isLinkLocal && !_metadataHosts.contains(actual);
}

Future<void> _checkTcpPort(List<InternetAddress> addresses, int port) async {
  final elapsed = Stopwatch()..start();
  const budget = Duration(seconds: 4);
  for (final address in addresses) {
    final remaining = budget - elapsed.elapsed;
    if (remaining <= Duration.zero) break;
    try {
      const perAddress = Duration(milliseconds: 1200);
      final timeout = addresses.length == 1 || remaining < perAddress ? remaining : perAddress;
      final socket = await Socket.connect(address, port, timeout: timeout);
      socket.destroy();
      return;
    } on SocketException {
      // The hostname can resolve to multiple IPv4 and IPv6 addresses.
    }
  }
  throw const SocketException('TCP connection failed');
}
