import 'package:flutter_test/flutter_test.dart';
import 'package:yotavpn/config/app_settings.dart';
import 'package:yotavpn/config/config_generator.dart';
import 'package:yotavpn/core/core_service.dart';
import 'package:yotavpn/profiles/link_parser.dart';
import 'package:yotavpn/ui/logs_screen.dart';

void main() {
  final p = parseLink(
    'vless://11111111-2222-3333-4444-555555555555@vpn.example.com:443?type=tcp&security=reality'
    '&pbk=Z84J2IelR9ch3k8VtlVhhs5ycBUlXA7wHBWcBrjqnAw&sid=6ba8&sni=www.example.org&fp=chrome&flow=xtls-rprx-vision#t',
  );

  test('android TUN uses gvisor stack, desktop keeps mixed', () {
    final a = const ConfigGenerator(android: true).generate(p, const AppSettings());
    final d = const ConfigGenerator().generate(p, const AppSettings());
    expect((a['inbounds'] as List).first['stack'], 'gvisor');
    expect((d['inbounds'] as List).first['stack'], 'mixed');
  });

  test('log: default level info, no disable_color key', () {
    final c = const ConfigGenerator(android: true).generate(p, const AppSettings());
    // sing-box 1.14.9 has no JSON field disable_color (json:"-") and rejects it;
    // colours are disabled and stripped in the core (yotacore platformWriter).
    expect((c['log'] as Map).containsKey('disable_color'), isFalse);
    expect(c['log']['level'], 'info');
    expect(const AppSettings().logLevel, 'info');
  });

  test('DNS hijack by protocol and by port 53, DoH over proxy, local resolver for servers', () {
    final c = const ConfigGenerator(android: true).generate(p, const AppSettings());
    final rules = (c['route']['rules'] as List).cast<Map>();
    expect(rules.any((r) => r['protocol'] == 'dns' && r['action'] == 'hijack-dns'), isTrue);
    expect(rules.any((r) => r['port'] == 53 && r['action'] == 'hijack-dns'), isTrue);
    final sniff = rules.indexWhere((r) => r['action'] == 'sniff');
    final hijack = rules.indexWhere((r) => r['action'] == 'hijack-dns');
    final dropV6 = rules.indexWhere((r) => r['ip_version'] == 6 && r['action'] == 'reject');
    final private = rules.indexWhere((r) => r['ip_is_private'] == true);
    expect(
      sniff < hijack && hijack < dropV6 && dropV6 < private,
      isTrue,
      reason: 'DNS is hijacked first; disabled IPv6 is dropped before private->direct',
    );
    final servers = (c['dns']['servers'] as List).cast<Map>();
    final remote = servers.firstWhere((s) => s['tag'] == 'dns-remote');
    expect(remote['detour'], 'proxy');
    expect(c['dns']['final'], 'dns-remote');
    expect(c['route']['default_domain_resolver'], 'dns-local');
  });

  test('ANSI colour codes are stripped from log lines', () {
    final l = CoreLogLine('trace', '\x1B[37mTRACE\x1B[0m[0001] \x1B[38;5;222m[1 2ms]\x1B[0m router: sniff');
    expect(l.message, 'TRACE[0001] [1 2ms] router: sniff');
    expect(stripAnsi('plain'), 'plain');
  });

  test('copy logs text: oldest first, one line each', () {
    final t = DateTime(2026, 1, 1, 9, 5, 7);
    final text = logsAsText([CoreLogLine('info', 'a', t), CoreLogLine('error', 'b', t)]);
    expect(text, '09:05:07 INFO a\n09:05:07 ERROR b');
  });
}
