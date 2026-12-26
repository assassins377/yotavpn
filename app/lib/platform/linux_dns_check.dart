import 'dart:async';
import 'dart:convert';
import 'dart:io';

/// Outcome of one `resolvectl status` run.
class ResolvectlOutput {
  const ResolvectlOutput({required this.exitCode, this.stdout = '', this.stderr = ''});

  /// `resolvectl` is not installed or not on PATH.
  const ResolvectlOutput.missing() : exitCode = null, stdout = '', stderr = '';

  /// Null when the program could not be started.
  final int? exitCode;
  final String stdout;
  final String stderr;

  bool get missing => exitCode == null;
}

typedef ResolvectlRunner = Future<ResolvectlOutput> Function();

const linuxDnsCheckTimeout = Duration(seconds: 5);

/// sing-tun assigns the domain and DNS server asynchronously, in that order.
/// Retry an incomplete snapshot without turning a startup race into a warning.
Future<ResolvectlOutput> runResolvectlStatus() async {
  final first = await _readStatus();
  if (first.exitCode != 0 || _inspect(first.stdout).ok) return first;
  await Future<void>.delayed(const Duration(milliseconds: 600));
  return _readStatus();
}

Future<ResolvectlOutput> _readStatus() async {
  final Process process;
  try {
    process = await Process.start(
      'resolvectl',
      const ['status', '--no-pager'],
      environment: const {'LC_ALL': 'C', 'SYSTEMD_COLORS': '0'},
    );
  } on ProcessException {
    return const ResolvectlOutput.missing();
  }
  final timer = Timer(linuxDnsCheckTimeout, () => process.kill(ProcessSignal.sigkill));
  try {
    final (exitCode, output, _) = await (
      process.exitCode,
      process.stdout.transform(const Utf8Decoder(allowMalformed: true)).join(),
      process.stderr.drain<void>(),
    ).wait;
    return ResolvectlOutput(exitCode: exitCode, stdout: output);
  } finally {
    timer.cancel();
  }
}

enum LinuxDnsCheckStatus { ok, resolvectlMissing, resolvectlFailed, tunDomainMissing, unexpectedDns, competingDomain }

class LinuxDnsCheckResult {
  const LinuxDnsCheckResult(this.status, [this.warning]);

  final LinuxDnsCheckStatus status;

  /// Russian explanation when the system DNS may bypass the tunnel.
  final String? warning;

  bool get ok => status == LinuxDnsCheckStatus.ok;
}

const _missingWarning =
    'Не удалось проверить системный DNS Linux: resolvectl (systemd-resolved) не найден. '
    'Если система не использует systemd-resolved, DNS-запросы могут уходить мимо TUN напрямую. '
    'VPN продолжает работать. Проверьте /etc/resolv.conf.';

const _failedWarning =
    'Не удалось проверить системный DNS Linux: resolvectl завершился с ошибкой. '
    'DNS-запросы могут уходить мимо TUN напрямую. VPN продолжает работать.';

// Linux tunlease fixes the interface name. sing-tun uses the next IP after
// each local TUN address from ConfigGenerator._inbound as its DNS address.
const _link = 'yotavpn0';
const _tunServers = {'172.19.0.2', 'fdfe:dcba:9876::2'};
final _header = RegExp(r'^Link\s+\d+\s+\(([^)]+)\)');
final _space = RegExp(r'\s+');

LinuxDnsCheckResult _inspect(String output) {
  String? link;
  var ours = false;
  var other = false;
  final servers = <String>{};
  for (final raw in const LineSplitter().convert(output)) {
    final line = raw.trim();
    final header = _header.firstMatch(line);
    if (line == 'Global' || header != null) {
      link = header?.group(1);
      continue;
    }
    final colon = line.indexOf(':');
    if (colon < 0) continue;
    final label = line.substring(0, colon).trim();
    final values = line.substring(colon + 1).trim().split(_space);
    if (link == _link && (label == 'DNS Servers' || label == 'Current DNS Server')) {
      servers.addAll(values);
    }
    if ((label == 'DNS Domain' || label == 'DNS Domains') && values.contains('~.')) {
      if (link == _link) {
        ours = true;
      } else {
        other = true;
      }
    }
  }
  if (!ours) {
    return const LinuxDnsCheckResult(
      LinuxDnsCheckStatus.tunDomainMissing,
      'У yotavpn0 нет DNS-маршрута ~. Системные запросы могут уходить мимо VPN.',
    );
  }
  if (other) {
    return const LinuxDnsCheckResult(
      LinuxDnsCheckStatus.competingDomain,
      'Маршрут DNS ~. назначен также вне yotavpn0. Система может отправлять запросы параллельно.',
    );
  }
  if (servers.isEmpty || !servers.every(_tunServers.contains)) {
    return const LinuxDnsCheckResult(
      LinuxDnsCheckStatus.unexpectedDns,
      'Не удалось подтвердить DNS-сервер туннеля на yotavpn0. Проверьте настройки systemd-resolved.',
    );
  }
  return const LinuxDnsCheckResult(LinuxDnsCheckStatus.ok);
}

/// Only checks the default DNS route reported by systemd-resolved.
Future<LinuxDnsCheckResult> checkLinuxTunDns({ResolvectlRunner runner = runResolvectlStatus}) async {
  final ResolvectlOutput output;
  try {
    output = await runner();
  } catch (_) {
    return const LinuxDnsCheckResult(LinuxDnsCheckStatus.resolvectlFailed, _failedWarning);
  }
  if (output.missing) {
    return const LinuxDnsCheckResult(LinuxDnsCheckStatus.resolvectlMissing, _missingWarning);
  }
  if (output.exitCode != 0) {
    return const LinuxDnsCheckResult(LinuxDnsCheckStatus.resolvectlFailed, _failedWarning);
  }
  return _inspect(output.stdout);
}
