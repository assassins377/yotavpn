// Generates sing-box configuration for the pinned core version (1.14.x):
// new DNS server format (type/server), rule actions (sniff, hijack-dns),
// tun `address` list, explicit `http_clients` for remote rule-sets.
import 'dart:convert';

import '../profiles/profile.dart';
import 'app_settings.dart';

const singBoxVersion = '1.14.9';

class ConfigException implements Exception {
  ConfigException(this.message);
  final String message;
  @override
  String toString() => 'ConfigException: $message';
}

const geoipRuUrl = 'https://raw.githubusercontent.com/SagerNet/sing-geoip/rule-set/geoip-ru.srs';
const geositeRuUrl = 'https://raw.githubusercontent.com/SagerNet/sing-geosite/rule-set/geosite-category-ru.srs';

class ConfigGenerator {
  const ConfigGenerator();

  /// [all] is used to resolve [Profile.detourId] chains.
  Map<String, dynamic> generate(Profile selected, AppSettings settings, {List<Profile> all = const []}) {
    final byId = {for (final p in all) p.id: p};
    final outbounds = <Map<String, dynamic>>[];
    final seen = <String>{};
    Profile? current = selected;
    var tag = 'proxy';
    var hop = 0;
    while (current != null) {
      if (!seen.add(current.id)) {
        throw ConfigException('Цикл в цепочке профилей (detour)');
      }
      final ob = outbound(current, tag);
      Profile? next;
      if (current.detourId != null) {
        next = byId[current.detourId];
        if (next == null) throw ConfigException('Профиль для цепочки не найден');
        hop++;
        ob['detour'] = 'hop-$hop';
      }
      outbounds.add(ob);
      current = next;
      tag = 'hop-$hop';
    }
    outbounds.add({'type': 'direct', 'tag': 'direct'});

    final routeRules = <Map<String, dynamic>>[
      {'action': 'sniff'},
      {'protocol': 'dns', 'action': 'hijack-dns'},
      {'ip_is_private': true, 'outbound': 'direct'},
    ];
    final dnsRules = <Map<String, dynamic>>[];
    final route = <String, dynamic>{
      'rules': routeRules,
      'final': 'proxy',
      'auto_detect_interface': true,
      'default_domain_resolver': 'dns-local',
    };
    final config = <String, dynamic>{
      'log': {'level': settings.logLevel, 'timestamp': true},
      'dns': {
        'servers': [
          {'type': 'https', 'tag': 'dns-remote', 'server': settings.dohServer, 'detour': 'proxy'},
          {'type': 'local', 'tag': 'dns-local'},
        ],
        'rules': dnsRules,
        'final': 'dns-remote',
      },
      'inbounds': [_inbound(settings)],
      'outbounds': outbounds,
      'route': route,
      'experimental': {
        'cache_file': {'enabled': true},
        'clash_api': {'external_controller': '127.0.0.1:9090'},
      },
    };

    if (settings.ruDirect) {
      const ruSuffixes = ['ru', 'su', 'xn--p1ai'];
      dnsRules.addAll([
        {'domain_suffix': ruSuffixes, 'server': 'dns-local'},
        {
          'rule_set': ['geosite-ru'],
          'server': 'dns-local',
        },
      ]);
      routeRules.addAll([
        {'domain_suffix': ruSuffixes, 'outbound': 'direct'},
        {
          'rule_set': ['geosite-ru', 'geoip-ru'],
          'outbound': 'direct',
        },
      ]);
      route['rule_set'] = [
        {'type': 'remote', 'tag': 'geoip-ru', 'format': 'binary', 'url': geoipRuUrl},
        {'type': 'remote', 'tag': 'geosite-ru', 'format': 'binary', 'url': geositeRuUrl},
      ];
      config['http_clients'] = [
        {'tag': 'rule-set-http', 'detour': 'proxy'},
      ];
      route['default_http_client'] = 'rule-set-http';
    }
    return config;
  }

  String generateJson(Profile selected, AppSettings settings, {List<Profile> all = const []}) =>
      const JsonEncoder.withIndent('  ').convert(generate(selected, settings, all: all));

  Map<String, dynamic> _inbound(AppSettings s) {
    switch (s.mode) {
      case ConnectionMode.tun:
        return {
          'type': 'tun',
          'tag': 'tun-in',
          'address': ['172.19.0.1/30', 'fdfe:dcba:9876::1/126'],
          'mtu': 9000,
          'auto_route': true,
          'strict_route': true,
          'stack': 'mixed',
        };
      case ConnectionMode.systemProxy:
        return {'type': 'mixed', 'tag': 'mixed-in', 'listen': '127.0.0.1', 'listen_port': s.proxyPort};
    }
  }

  Map<String, dynamic> outbound(Profile p, String tag) {
    switch (p.type) {
      case ProfileType.vless:
        return _vless(p, tag);
      case ProfileType.hysteria2:
        return _hysteria2(p, tag);
    }
  }

  Map<String, dynamic> _vless(Profile p, String tag) {
    final ob = <String, dynamic>{
      'type': 'vless',
      'tag': tag,
      'server': p.server,
      'server_port': p.port,
      'uuid': p.uuid,
      if (p.flow.isNotEmpty) 'flow': p.flow,
      'packet_encoding': 'xudp',
    };
    if (p.security == 'tls' || p.security == 'reality') {
      final tls = <String, dynamic>{
        'enabled': true,
        'server_name': p.sni.isNotEmpty ? p.sni : (p.hostHeader.isNotEmpty ? p.hostHeader : p.server),
      };
      if (p.alpn.isNotEmpty) tls['alpn'] = p.alpn;
      final fp = p.fingerprint.isNotEmpty ? p.fingerprint : (p.security == 'reality' ? 'chrome' : '');
      if (fp.isNotEmpty) tls['utls'] = {'enabled': true, 'fingerprint': fp};
      if (p.security == 'reality') {
        tls['reality'] = {'enabled': true, 'public_key': p.publicKey, if (p.shortId.isNotEmpty) 'short_id': p.shortId};
      }
      ob['tls'] = tls;
    }
    switch (p.transport) {
      case 'grpc':
        ob['transport'] = {'type': 'grpc', 'service_name': p.serviceName};
        break;
      case 'ws':
        ob['transport'] = {
          'type': 'ws',
          'path': p.path.isEmpty ? '/' : p.path,
          if (p.hostHeader.isNotEmpty) 'headers': {'Host': p.hostHeader},
        };
        break;
    }
    return ob;
  }

  Map<String, dynamic> _hysteria2(Profile p, String tag) => {
    'type': 'hysteria2',
    'tag': tag,
    'server': p.server,
    'server_port': p.port,
    'password': p.password,
    if (p.obfs == 'salamander') 'obfs': {'type': 'salamander', 'password': p.obfsPassword},
    'tls': {
      'enabled': true,
      'server_name': p.sni.isNotEmpty ? p.sni : p.server,
      if (p.insecure) 'insecure': true,
      'alpn': p.alpn.isNotEmpty ? p.alpn : ['h3'],
    },
  };
}
