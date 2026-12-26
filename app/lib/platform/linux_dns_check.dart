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

Future<ResolvectlOutput> runResolvectlStatus() async {
  final ProcessResult result;
  try {
    result = await Process.run('resolvectl', const ['status', '--no-pager'], stdoutEncoding: utf8, stderrEncoding: utf8)
        .timeout(linuxDnsCheckTimeout);
  } on ProcessException {
    return const ResolvectlOutput.missing();
  } on TimeoutException {
    return const ResolvectlOutput(exitCode: -1, stderr: 'timeout');
  }
  return ResolvectlOutput(
    exitCode: result.exitCode,
    stdout: result.stdout is String ? result.stdout as String : '',
    stderr: result.stderr is String ? result.stderr as String : '',
  );
}

enum LinuxDnsCheckStatus { ok, resolvectlMissing, resolvectlFailed, tunDomainMissing }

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

const _domainWarning =
    'Системный DNS Linux не направлен в TUN: ни у одного интерфейса tun*/yota* нет домена ~. '
    'DNS-запросы могут уходить мимо VPN напрямую. VPN продолжает работать. '
    'Проверьте systemd-resolved или настройте DNS вручную.';

final _linkHeader = RegExp(r'^Link\s+\d+\s+\(([^)]+)\)');
final _tunName = RegExp(r'^(tun|yota)', caseSensitive: false);

/// Names of TUN links in `resolvectl status` output that carry the routing
/// domain `~.` (all names go to this link's DNS servers).
({Set<String> tunLinks, Set<String> routedTunLinks}) parseResolvectlTunLinks(String output) {
  final tunLinks = <String>{};
  final routed = <String>{};
  String? current;
  for (final raw in const LineSplitter().convert(output)) {
    final line = raw.trim();
    final header = _linkHeader.firstMatch(line);
    if (header != null) {
      current = header.group(1)!.trim();
      if (_tunName.hasMatch(current)) tunLinks.add(current);
      continue;
    }
    if (line.startsWith('Global')) {
      current = null;
      continue;
    }
    if (current == null || !_tunName.hasMatch(current)) continue;
    final colon = line.indexOf(':');
    if (colon < 0) continue;
    final label = line.substring(0, colon).trim();
    if (label != 'DNS Domain' && label != 'DNS Domains') continue;
    final domains = line.substring(colon + 1).trim().split(RegExp(r'\s+'));
    if (domains.contains('~.')) routed.add(current);
  }
  return (tunLinks: tunLinks, routedTunLinks: routed);
}

/// Checks whether systemd-resolved sends every DNS query to the TUN link.
/// Never throws: a failed check only produces a warning.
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
  final links = parseResolvectlTunLinks(output.stdout);
  if (links.routedTunLinks.isEmpty) {
    return const LinuxDnsCheckResult(LinuxDnsCheckStatus.tunDomainMissing, _domainWarning);
  }
  return const LinuxDnsCheckResult(LinuxDnsCheckStatus.ok);
}
