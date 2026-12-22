import 'dart:io';

import 'core_diagnostics.dart';

Future<String> networkStep() async {
  try {
    final interfaces = await NetworkInterface.list().timeout(
      const Duration(seconds: 2),
    );
    return interfaces.isEmpty
        ? 'Сеть · интерфейс не найден'
        : 'Сеть · есть сетевой интерфейс';
  } catch (_) {
    return 'Сеть · нет данных об интерфейсах';
  }
}

Future<String> tunnelReport(CoreDiagnostics core) async {
  final network = await networkStep();
  final dns = await core.dnsThroughCore();
  String traffic;
  try {
    await core.measureHealth(dnsProbe: false);
    traffic = 'получен ответ через VPN';
  } on TunnelProbeException catch (error) {
    traffic = error.kind == TunnelProbeKind.timedOut
        ? 'время ожидания истекло'
        : 'контрольные страницы не ответили';
  } catch (_) {
    traffic = 'проверка недоступна';
  }
  return 'YotaVPN · Проверка подключения\n$network\n'
      'DNS ядра · ${dns ? "есть ответ" : "ответ не подтверждён"}\n'
      'TCP сервера · отдельно не проверялся\n'
      'HTTPS · $traffic';
}

Future<String> proxyAddress(int port) async {
  final client = HttpClient()
    ..connectionTimeout = const Duration(seconds: 5)
    ..findProxy = (_) => "PROXY 127.0.0.1:$port";
  Future<String> fetch() async {
    final request = await client.getUrl(Uri.https('api64.ipify.org', '/'));
    request.followRedirects = false;
    final response = await request.close();
    if (response.statusCode != 200) throw const FormatException();
    final bytes = <int>[];
    await for (final data in response) {
      if (bytes.length + data.length > 64) throw const FormatException();
      bytes.addAll(data);
    }
    final value = String.fromCharCodes(bytes).trim();
    if (!RegExp(r'^[0-9a-fA-F.:]+$').hasMatch(value)) {
      throw const FormatException();
    }
    return InternetAddress(value).address;
  }

  try {
    return await fetch().timeout(const Duration(seconds: 10));
  } finally {
    client.close(force: true);
  }
}
