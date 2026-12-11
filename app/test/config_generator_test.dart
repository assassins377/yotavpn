import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:yotavpn/config/app_settings.dart';
import 'package:yotavpn/config/config_generator.dart';
import 'package:yotavpn/profiles/link_parser.dart';
import 'package:yotavpn/profiles/profile.dart';

const uuid = '11111111-2222-3333-4444-555555555555';
const pbk = 'Z84J2IelR9ch3k8VtlVhhs5ycBUlXA7wHBWcBrjqnAw';
final reality = parseLink(
  'vless://$uuid@vpn.example.com:443?type=tcp&security=reality&pbk=$pbk&sid=6ba8&sni=www.example.org&flow=xtls-rprx-vision#R',
);
final hy2 = parseLink('hy2://pw@hy.example.com:8443?sni=hy.example.com&obfs=salamander&obfs-password=op#H');
const gen = ConfigGenerator();

Map<String, dynamic> ob(Map<String, dynamic> c, String tag) =>
    (c['outbounds'] as List).cast<Map<String, dynamic>>().firstWhere((o) => o['tag'] == tag);

void main() {
  test('TUN mode: inbound, route actions, DNS (sing-box 1.12+ format)', () {
    final c = gen.generate(reality, const AppSettings());
    final tun = (c['inbounds'] as List).single as Map;
    expect(tun['type'], 'tun');
    expect(tun['address'], ['172.19.0.1/30', 'fdfe:dcba:9876::1/126']);
    expect(tun['auto_route'], isTrue);
    expect(tun['strict_route'], isTrue);
    expect(tun['stack'], 'mixed');
    expect(tun.containsKey('inet4_address'), isFalse);

    final route = c['route'] as Map;
    final rules = (route['rules'] as List).cast<Map>();
    expect(rules[0], {'action': 'sniff'});
    expect(rules[1], {'protocol': 'dns', 'action': 'hijack-dns'});
    expect(route['auto_detect_interface'], isTrue);
    expect(route['final'], 'proxy');
    expect(route['default_domain_resolver'], 'dns-local');
    expect(route.containsKey('rule_set'), isFalse);
    expect(c.containsKey('http_clients'), isFalse);

    final dns = c['dns'] as Map;
    final servers = (dns['servers'] as List).cast<Map>();
    expect(servers.first, {'type': 'https', 'tag': 'dns-remote', 'server': '1.1.1.1', 'detour': 'proxy'});
    expect(servers.any((s) => s['type'] == 'local'), isTrue);
    expect(servers.any((s) => s.containsKey('address')), isFalse, reason: 'legacy DNS format');
    expect(dns['final'], 'dns-remote');
    expect(ob(c, 'direct')['type'], 'direct');
  });

  test('no legacy special outbounds (block/dns)', () {
    final c = gen.generate(hy2, const AppSettings());
    final types = (c['outbounds'] as List).map((o) => (o as Map)['type']);
    expect(types, isNot(contains('dns')));
    expect(types, isNot(contains('block')));
  });

  test('system proxy mode uses mixed inbound on 127.0.0.1:2080', () {
    final c = gen.generate(reality, const AppSettings(mode: ConnectionMode.systemProxy));
    expect((c['inbounds'] as List).single, {
      'type': 'mixed',
      'tag': 'mixed-in',
      'listen': '127.0.0.1',
      'listen_port': 2080,
    });
  });

  test('VLESS Reality outbound', () {
    final o = ob(gen.generate(reality, const AppSettings()), 'proxy');
    expect(o['type'], 'vless');
    expect(o['server'], 'vpn.example.com');
    expect(o['server_port'], 443);
    expect(o['uuid'], uuid);
    expect(o['flow'], 'xtls-rprx-vision');
    final tls = o['tls'] as Map;
    expect(tls['server_name'], 'www.example.org');
    expect(tls['utls'], {'enabled': true, 'fingerprint': 'chrome'}, reason: 'Reality needs uTLS; default chrome');
    expect(tls['reality'], {'enabled': true, 'public_key': pbk, 'short_id': '6ba8'});
    expect(o.containsKey('transport'), isFalse);
  });

  test('VLESS gRPC and WS transports', () {
    final g = parseLink(
      'vless://$uuid@g.example.com:443?type=grpc&serviceName=gun&security=tls&sni=g.example.com&fp=firefox',
    );
    final go = ob(gen.generate(g, const AppSettings()), 'proxy');
    expect(go['transport'], {'type': 'grpc', 'service_name': 'gun'});
    expect((go['tls'] as Map)['utls'], {'enabled': true, 'fingerprint': 'firefox'});
    expect((go['tls'] as Map).containsKey('reality'), isFalse);

    final w = parseLink('vless://$uuid@w.example.com:443?type=ws&security=tls&host=cdn.example.com&path=%2Fws');
    final wo = ob(gen.generate(w, const AppSettings()), 'proxy');
    expect(wo['transport'], {
      'type': 'ws',
      'path': '/ws',
      'headers': {'Host': 'cdn.example.com'},
    });
    expect((wo['tls'] as Map)['server_name'], 'cdn.example.com', reason: 'falls back to host header');
  });

  test('VLESS without security has no tls block', () {
    final p = parseLink('vless://$uuid@example.com:80');
    expect(ob(gen.generate(p, const AppSettings()), 'proxy').containsKey('tls'), isFalse);
  });

  test('Hysteria2 outbound', () {
    final o = ob(gen.generate(hy2, const AppSettings()), 'proxy');
    expect(o, {
      'type': 'hysteria2',
      'tag': 'proxy',
      'server': 'hy.example.com',
      'server_port': 8443,
      'password': 'pw',
      'obfs': {'type': 'salamander', 'password': 'op'},
      'tls': {
        'enabled': true,
        'server_name': 'hy.example.com',
        'alpn': ['h3'],
      },
    });
    final insecure = parseLink('hy2://pw@203.0.113.5:443?insecure=1');
    final t = ob(gen.generate(insecure, const AppSettings()), 'proxy')['tls'] as Map;
    expect(t['insecure'], isTrue);
    expect(t['server_name'], '203.0.113.5');
  });

  test('RU-direct toggle adds rule-sets, DNS rules and http client', () {
    final c = gen.generate(reality, const AppSettings(ruDirect: true));
    final route = c['route'] as Map;
    final sets = (route['rule_set'] as List).cast<Map>();
    expect(sets.map((s) => s['tag']), ['geoip-ru', 'geosite-ru']);
    expect(sets.every((s) => s['type'] == 'remote' && s['format'] == 'binary'), isTrue);
    expect(sets.any((s) => s.containsKey('download_detour')), isFalse, reason: 'deprecated in 1.14');
    expect(c['http_clients'], [
      {'tag': 'rule-set-http', 'detour': 'proxy'},
    ]);
    expect(route['default_http_client'], 'rule-set-http');
    final rules = (route['rules'] as List).cast<Map>();
    expect(rules.where((r) => r['outbound'] == 'direct' && r.containsKey('rule_set')), hasLength(1));
    final dnsRules = ((c['dns'] as Map)['rules'] as List).cast<Map>();
    expect(dnsRules.every((r) => r['server'] == 'dns-local'), isTrue);
    expect(dnsRules, hasLength(2));
  });

  group('detour chaining', () {
    test('A through B: exit is "proxy", entry is "hop-1"', () {
      final entry = hy2;
      final exit = reality.copyWith(detourId: entry.id);
      final c = gen.generate(exit, const AppSettings(), all: [entry, exit]);
      final proxy = ob(c, 'proxy');
      expect(proxy['type'], 'vless');
      expect(proxy['detour'], 'hop-1');
      final hop = ob(c, 'hop-1');
      expect(hop['type'], 'hysteria2');
      expect(hop.containsKey('detour'), isFalse);
      expect((c['outbounds'] as List).length, 3);
    });

    test('three hops', () {
      final a = parseLink('hy2://pw@a.example.com:443#a');
      final b = parseLink('vless://$uuid@b.example.com:443#b').copyWith(detourId: a.id);
      final c0 = parseLink('vless://$uuid@c.example.com:443#c').copyWith(detourId: b.id);
      final c = gen.generate(c0, const AppSettings(), all: [a, b, c0]);
      expect(ob(c, 'proxy')['detour'], 'hop-1');
      expect(ob(c, 'hop-1')['server'], 'b.example.com');
      expect(ob(c, 'hop-1')['detour'], 'hop-2');
      expect(ob(c, 'hop-2')['server'], 'a.example.com');
    });

    test('cycle is rejected', () {
      final a0 = parseLink('hy2://pw@a.example.com:443#a');
      final b = parseLink('vless://$uuid@b.example.com:443#b').copyWith(detourId: a0.id);
      final a = a0.copyWith(detourId: b.id);
      expect(() => gen.generate(a, const AppSettings(), all: [a, b]), throwsA(isA<ConfigException>()));
    });

    test('missing detour profile is rejected', () {
      final p = reality.copyWith(detourId: 'nope');
      expect(() => gen.generate(p, const AppSettings(), all: [p]), throwsA(isA<ConfigException>()));
    });
  });

  test('generateJson is valid JSON and contains no legacy fields', () {
    final s = gen.generateJson(reality, const AppSettings(ruDirect: true));
    final decoded = jsonDecode(s) as Map;
    expect(decoded['outbounds'], isNotEmpty);
    for (final legacy in ['inet4_address', 'sniff_override_destination', 'download_detour', '"geoip"', '"geosite"']) {
      expect(s.contains(legacy), isFalse, reason: legacy);
    }
  });

  test('IPv6 server stays unbracketed in config', () {
    final p = parseLink('vless://$uuid@[2001:db8::1]:443?security=reality&pbk=$pbk');
    expect(ob(gen.generate(p, const AppSettings()), 'proxy')['server'], '2001:db8::1');
  });

  test('settings JSON round-trip', () {
    const s = AppSettings(mode: ConnectionMode.systemProxy, ruDirect: true);
    final b = AppSettings.fromJson(s.toJson());
    expect(b.mode, ConnectionMode.systemProxy);
    expect(b.ruDirect, isTrue);
    expect(ProfileType.values, hasLength(2));
  });
}
