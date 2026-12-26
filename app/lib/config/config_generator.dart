// Generates sing-box configuration for the pinned core version (1.14.x):
// new DNS server format (type/server), rule actions (sniff, hijack-dns),
// tun `address` list, explicit `http_clients` for remote rule-sets.
import 'dart:convert';

import '../profiles/profile.dart';
import '../profiles/xhttp_ranges.dart';
import 'app_settings.dart';
import 'config_exception.dart';
import 'route_build.dart';
import 'route_rule.dart';

export 'config_exception.dart';

const singBoxVersion = '1.14.9';

const geoipRuUrl =
    'https://raw.githubusercontent.com/SagerNet/sing-geoip/rule-set/geoip-ru.srs';
const geositeRuUrl =
    'https://raw.githubusercontent.com/SagerNet/sing-geosite/rule-set/geosite-category-ru.srs';

class ConfigGenerator {
  const ConfigGenerator({this.android = false, this.windows = false, this.linux = false});

  /// Android (VpnService) target: the TUN uses the gVisor userspace stack.
  /// The `system`/`mixed` stacks terminate TCP in a kernel socket of our own
  /// process, which depends on Android's per-UID VPN routing; gVisor writes
  /// every packet straight to the TUN fd, so it works regardless.
  final bool android;
  final bool windows;

  /// Linux TUN may emit `process_path`. The default stays off so existing
  /// tests keep a config that does not search processes.
  final bool linux;

  /// [all] is used to resolve [Profile.detourId] chains.
  ///
  /// [ruleSetFiles] and [localRuleSets] default so a call that does not prepare
  /// databases still emits remote rule-set URLs. A live start passes the files
  /// it checked and sets [localRuleSets].
  Map<String, dynamic> generate(
    Profile selected,
    AppSettings settings, {
    List<Profile> all = const [],
    Map<String, String> ruleSetFiles = const {},
    bool localRuleSets = false,
  }) {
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
      final ob = outbound(current, tag, settings);
      Profile? next;
      if (current.detourId != null) {
        next = byId[current.detourId];
        if (next == null) {
          throw ConfigException('Профиль для цепочки не найден');
        }
        hop++;
        ob['detour'] = 'hop-$hop';
      }
      outbounds.add(ob);
      current = next;
      tag = 'hop-$hop';
    }
    outbounds.add({'type': 'direct', 'tag': 'direct'});
    if (settings.routeMode != RouteMode.legacy) {
      final built = buildUserRouting(
        settings: settings,
        android: android,
        windows: windows,
        linux: linux,
        inbound: _inbound(settings),
        ruleSetFiles: ruleSetFiles,
        localRuleSets: localRuleSets,
      );
      final routed = <String, dynamic>{
        'log': {'level': settings.logLevel, 'timestamp': true},
        'dns': built.dns,
        'inbounds': [built.inbound],
        'outbounds': outbounds,
        'route': built.route,
        'experimental': {
          'cache_file': {'enabled': true},
        },
      };
      if (built.httpClients != null) routed['http_clients'] = built.httpClients;
      return routed;
    }

    final directPaths = settings.directAppPaths.where(isWindowsExecutablePath);
    final routeRules = <Map<String, dynamic>>[
      {'action': 'sniff'},
      {'protocol': 'dns', 'action': 'hijack-dns'},
      {'port': 53, 'action': 'hijack-dns'},
      // VpnService routes only a family that has a TUN address. Without an
      // IPv6 address, Android sends IPv6 around the tunnel. Desktop
      // strict_route already blackholes the missing family, so the address
      // and this drop stay Android-only. DNS stays ipv4_only below.
      if (android && !settings.enableIpv6) {'ip_version': 6, 'action': 'reject'},
      if (windows &&
          !android &&
          settings.mode == ConnectionMode.tun &&
          directPaths.isNotEmpty)
        {
          'process_path_regex': directPaths
              .map((path) => '(?i)^${RegExp.escape(path)}\$')
              .toList(),
          'action': 'route',
          'outbound': 'direct',
        },
      {'ip_is_private': true, 'outbound': 'direct'},
      if (settings.blockQuic) {'protocol': 'quic', 'action': 'reject'},
      ...encryptedDnsBlockRules(settings),
    ];
    final dnsRules = <Map<String, dynamic>>[];
    final route = <String, dynamic>{
      'rules': routeRules,
      'final': 'proxy',
      if (windows && !android && settings.mode == ConnectionMode.tun)
        'find_process': true,
      'auto_detect_interface': true,
      'default_domain_resolver': 'dns-local',
    };
    final config = <String, dynamic>{
      'log': {'level': settings.logLevel, 'timestamp': true},
      'dns': {
        // IPv4-only unless IPv6 is enabled: no AAAA answers, no slow v6 fallbacks.
        if (!settings.enableIpv6) 'strategy': 'ipv4_only',
        'servers': [
          {
            'type': 'https',
            'tag': 'dns-remote',
            'server': settings.dohServer,
            'detour': 'proxy',
          },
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
      if (localRuleSets) {
        String pathFor(String tag) {
          final path = ruleSetFiles[tag];
          if (path == null || !isRuleSetFilePath(path)) {
            throw ConfigException(
              'Список «$tag» не загружен. Маршрут не заменён на «напрямую», подключение не собрано.',
            );
          }
          return path;
        }

        route['rule_set'] = [
          {'type': 'local', 'tag': 'geoip-ru', 'format': 'binary', 'path': pathFor('geoip-ru')},
          {'type': 'local', 'tag': 'geosite-ru', 'format': 'binary', 'path': pathFor('geosite-ru')},
        ];
      } else {
        route['rule_set'] = [
          {
            'type': 'remote',
            'tag': 'geoip-ru',
            'format': 'binary',
            'url': geoipRuUrl,
          },
          {
            'type': 'remote',
            'tag': 'geosite-ru',
            'format': 'binary',
            'url': geositeRuUrl,
          },
        ];
        config['http_clients'] = [
          {'tag': 'rule-set-http', 'detour': 'proxy'},
        ];
        route['default_http_client'] = 'rule-set-http';
      }
    }
    return config;
  }

  String generateJson(
    Profile selected,
    AppSettings settings, {
    List<Profile> all = const [],
  }) =>
      const JsonEncoder.withIndent('  ')
          .convert(generate(selected, settings, all: all));

  Map<String, dynamic> _inbound(AppSettings s) {
    // Android has no system-proxy support: it must always get a TUN inbound,
    // never a proxy-only config that would report "connected" without a tunnel.
    switch (android ? ConnectionMode.tun : s.mode) {
      case ConnectionMode.tun:
        return {
          'type': 'tun',
          'tag': 'tun-in',
          'address': [
            '172.19.0.1/30',
            if (s.enableIpv6 || android) 'fdfe:dcba:9876::1/126',
          ],
          // 1500 on Android: a 9000 TUN MTU makes QUIC-based outbounds (Hysteria2)
          // produce oversized datagrams that get fragmented on cellular links.
          'mtu': android ? 1500 : 9000,
          'auto_route': true,
          'strict_route': true,
          'stack': android ? 'gvisor' : 'mixed',
          // Android split tunnel is enforced by VpnService, which only delivers
          // the chosen apps into this TUN. Both lists together are rejected by
          // the platform, so a mode emits at most one of them.
          if (android &&
              s.androidSplit == AndroidSplit.onlySelected &&
              s.effectiveAndroidPackages.isNotEmpty)
            'include_package': s.effectiveAndroidPackages,
          if (android &&
              s.androidSplit == AndroidSplit.exceptSelected &&
              s.effectiveAndroidPackages.isNotEmpty)
            'exclude_package': s.effectiveAndroidPackages,
        };
      case ConnectionMode.systemProxy:
        return {
          'type': 'mixed',
          'tag': 'mixed-in',
          'listen': '127.0.0.1',
          'listen_port': s.proxyPort,
        };
    }
  }

  Map<String, dynamic> outbound(
    Profile p,
    String tag, [
    AppSettings settings = const AppSettings(),
  ]) {
    switch (p.type) {
      case ProfileType.vless:
        return _vless(p, tag);
      case ProfileType.hysteria2:
        return _hysteria2(p, tag, settings);
      case ProfileType.tuic:
        return _tuic(p, tag);
      case ProfileType.shadowsocks:
        return _shadowsocks(p, tag);
      case ProfileType.trojan:
        return _trojan(p, tag);
      case ProfileType.vmess:
        return _vmess(p, tag);
    }
  }

  Map<String, dynamic> _base(Profile p, String type, String tag) => {
    'type': type,
    'tag': tag,
    'server': p.server,
    'server_port': p.port,
  };

  /// TLS block for TCP-based protocols (VLESS / Trojan / VMess). null when security is none.
  Map<String, dynamic>? _tcpTls(Profile p) {
    if (p.security != 'tls' && p.security != 'reality') return null;
    final tls = <String, dynamic>{
      'enabled': true,
      'server_name': p.sni.isNotEmpty
          ? p.sni
          : (p.hostHeader.isNotEmpty ? p.hostHeader : p.server),
    };
    if (p.alpn.isNotEmpty && p.security != 'reality') tls['alpn'] = p.alpn;
    if (p.insecure) tls['insecure'] = true;
    final fp = p.fingerprint.isNotEmpty
        ? p.fingerprint
        : (p.security == 'reality' ? 'chrome' : '');
    if (fp.isNotEmpty) tls['utls'] = {'enabled': true, 'fingerprint': fp};
    if (p.security == 'reality') {
      tls['reality'] = {
        'enabled': true,
        'public_key': p.publicKey,
        if (p.shortId.isNotEmpty) 'short_id': p.shortId,
      };
    }
    return tls;
  }

  Map<String, dynamic>? _transport(Profile p) {
    switch (p.transport) {
      case 'grpc':
        return {'type': 'grpc', 'service_name': p.serviceName};
      case 'ws':
        var path = p.path.isEmpty ? '/' : p.path;
        final t = <String, dynamic>{'type': 'ws'};
        final queryStart = path.indexOf('?');
        final fragmentStart = path.indexOf('#');
        if (queryStart >= 0 &&
            (fragmentStart < 0 || queryStart < fragmentStart)) {
          final queryEnd = fragmentStart < 0 ? path.length : fragmentStart;
          // Preserve the encoding and order of the other WebSocket parameters.
          final parameters = path
              .substring(queryStart + 1, queryEnd)
              .split('&');
          final ed = parameters.indexWhere(RegExp(r'^ed=\d+$').hasMatch);
          final earlyData = ed < 0
              ? null
              : int.tryParse(parameters[ed].substring(3));
          if (earlyData != null) {
            t['max_early_data'] = earlyData;
            t['early_data_header_name'] = 'Sec-WebSocket-Protocol';
            parameters.removeAt(ed);
            final endpoint = queryStart == 0
                ? '/'
                : path.substring(0, queryStart);
            final query = parameters.isEmpty ? '' : '?${parameters.join('&')}';
            path = '$endpoint$query${path.substring(queryEnd)}';
          }
        }
        t['path'] = path;
        if (p.hostHeader.isNotEmpty) t['headers'] = {'Host': p.hostHeader};
        return t;
      case 'httpupgrade':
        return {
          'type': 'httpupgrade',
          'path': p.path.isEmpty ? '/' : p.path,
          if (p.hostHeader.isNotEmpty) 'host': p.hostHeader,
        };
      case 'http':
        return {
          'type': 'http',
          'path': p.path.isEmpty ? '/' : p.path,
          if (p.hostHeader.isNotEmpty)
            'host': p.hostHeader.split(',').map((e) => e.trim()).toList(),
        };
      case 'xhttp':
        final error = xhttpRangeError(p.xPaddingBytes, p.scMaxEachPostBytes, p.scMinPostsIntervalMs);
        if (error != null) throw ConfigException(error);
        return {
          'type': 'xhttp',
          'path': p.path.isEmpty ? '/' : p.path,
          'mode': p.xhttpMode.isEmpty ? 'auto' : p.xhttpMode,
          if (p.hostHeader.isNotEmpty) 'host': p.hostHeader,
          if (p.xPaddingBytes.isNotEmpty) 'x_padding_bytes': p.xPaddingBytes,
          if (p.scMaxEachPostBytes.isNotEmpty) 'sc_max_each_post_bytes': p.scMaxEachPostBytes,
          if (p.scMinPostsIntervalMs.isNotEmpty) 'sc_min_posts_interval_ms': p.scMinPostsIntervalMs,
        };
    }
    return null;
  }

  Map<String, dynamic> _vless(Profile p, String tag) {
    final ob = _base(p, 'vless', tag)
      ..['uuid'] = p.uuid
      ..['packet_encoding'] = 'xudp';
    if (p.flow.isNotEmpty) ob['flow'] = p.flow;
    final tls = _tcpTls(p);
    if (tls != null) ob['tls'] = tls;
    final tr = _transport(p);
    if (tr != null) ob['transport'] = tr;
    return ob;
  }

  Map<String, dynamic> _trojan(Profile p, String tag) {
    final ob = _base(p, 'trojan', tag)..['password'] = p.password;
    final tls = _tcpTls(p);
    if (tls != null) ob['tls'] = tls;
    final tr = _transport(p);
    if (tr != null) ob['transport'] = tr;
    return ob;
  }

  Map<String, dynamic> _vmess(Profile p, String tag) {
    final ob = _base(p, 'vmess', tag)
      ..['uuid'] = p.uuid
      ..['security'] = p.cipher.isEmpty ? 'auto' : p.cipher
      ..['alter_id'] = p.alterId
      ..['packet_encoding'] = 'xudp';
    final tls = _tcpTls(p);
    if (tls != null) ob['tls'] = tls;
    final tr = _transport(p);
    if (tr != null) ob['transport'] = tr;
    return ob;
  }

  Map<String, dynamic> _shadowsocks(Profile p, String tag) =>
      _base(p, 'shadowsocks', tag)
        ..['method'] = p.method
        ..['password'] = p.password
        ..addAll({
          if (p.plugin.isNotEmpty) 'plugin': p.plugin,
          if (p.plugin.isNotEmpty && p.pluginOpts.isNotEmpty)
            'plugin_opts': p.pluginOpts,
        });

  Map<String, dynamic> _quicTls(Profile p) => {
    'enabled': true,
    'server_name': p.sni.isNotEmpty ? p.sni : p.server,
    if (p.insecure) 'insecure': true,
    'alpn': p.alpn.isNotEmpty ? p.alpn : ['h3'],
  };

  Map<String, dynamic> _tuic(Profile p, String tag) => _base(p, 'tuic', tag)
    ..['uuid'] = p.uuid
    ..['password'] = p.password
    ..addAll({
      if (p.congestion.isNotEmpty) 'congestion_control': p.congestion,
      if (p.udpRelayMode.isNotEmpty) 'udp_relay_mode': p.udpRelayMode,
      'tls': _quicTls(p),
    });

  Map<String, dynamic> _hysteria2(Profile p, String tag, AppSettings settings) {
    final ob = _base(p, 'hysteria2', tag);
    if (p.serverPorts.isNotEmpty) {
      // server_ports conflicts with server_port in sing-box.
      ob.remove('server_port');
      ob['server_ports'] = p.serverPorts;
      if (p.hopInterval.isNotEmpty) ob['hop_interval'] = p.hopInterval;
    }
    ob['password'] = p.password;
    final up = p.upMbps ?? (settings.hy2UpMbps > 0 ? settings.hy2UpMbps : null);
    final down =
        p.downMbps ?? (settings.hy2DownMbps > 0 ? settings.hy2DownMbps : null);
    if (up != null && up > 0) ob['up_mbps'] = up;
    if (down != null && down > 0) ob['down_mbps'] = down;
    if (p.obfs == 'salamander') {
      ob['obfs'] = {'type': 'salamander', 'password': p.obfsPassword};
    }
    ob['tls'] = _quicTls(p);
    return ob;
  }
}
