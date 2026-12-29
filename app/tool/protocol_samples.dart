// Local-only links for check_protocols.py. Use the same parser and Linux
// generator as the app, including private-address routing and DNS policy.
import 'dart:convert';
import 'dart:io';

import 'package:yotavpn/config/app_settings.dart';
import 'package:yotavpn/config/config_generator.dart';
import 'package:yotavpn/profiles/link_parser.dart';

void main(List<String> args) {
  const id = '11111111-2222-4333-8444-555555555555';
  const host = '127.0.0.1:18443';
  const tls = 'security=tls&sni=vpn.test';
  const links = {
    'vless': 'vless://$id@$host?type=tcp&$tls',
    'vmess': 'vmess://$id@$host?type=tcp&$tls',
    'trojan': 'trojan://local-test@$host?type=tcp&$tls',
    'hysteria2': 'hy2://local-test@$host?sni=vpn.test',
    'tuic': 'tuic://$id:local-test@$host?sni=vpn.test&udp_relay_mode=native',
    'shadowsocks': 'ss://aes-128-gcm:local-test@$host',
  };
  final security = {
    'tls': tls,
    if (args.isNotEmpty)
      'reality':
          'security=reality&sni=vpn.test&fp=chrome&pbk=${args.single}&sid=0123456789abcdef',
  };
  final profiles = {
    ...links,
    for (final option in security.entries)
      for (final mode in ['auto', 'packet-up', 'stream-up', 'stream-one'])
        'xhttp-${option.key}-$mode':
            'vless://$id@$host?type=xhttp&${option.value}&path=%2Ftest&mode=$mode',
  };
  const generator = ConfigGenerator(linux: true);
  const settings = AppSettings(mode: ConnectionMode.systemProxy);
  stdout.writeln(
    jsonEncode({
      for (final entry in profiles.entries)
        entry.key: generator.generate(parseLink(entry.value), settings),
    }),
  );
}
