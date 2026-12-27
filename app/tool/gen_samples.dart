// Writes sample sing-box configs (placeholder servers) for validation:
//   dart run tool/gen_samples.dart /tmp/yota-samples
//   ../core/bin/yotacheck -check -c /tmp/yota-samples/tun.json
import 'dart:convert';
import 'dart:io';

import 'package:yotavpn/config/app_settings.dart';
import 'package:yotavpn/config/config_generator.dart';
import 'package:yotavpn/config/route_rule.dart';
import 'package:yotavpn/profiles/link_parser.dart';

void main(List<String> args) {
  final dir = Directory(args.isEmpty ? 'samples' : args.first)..createSync(recursive: true);
  final entry = parseLink(
    'hy2://pw@entry.example.com:8443?sni=entry.example.com&obfs=salamander&obfs-password=op#entry',
  );
  final exit = parseLink(
    'vless://11111111-2222-3333-4444-555555555555@exit.example.com:443?type=tcp&security=reality'
    '&pbk=Z84J2IelR9ch3k8VtlVhhs5ycBUlXA7wHBWcBrjqnAw&sid=6ba8&sni=www.example.org&fp=chrome&flow=xtls-rprx-vision#exit',
  ).copyWith(detourId: entry.id);
  final grpc = parseLink(
    'vless://11111111-2222-3333-4444-555555555555@g.example.com:443?type=grpc&serviceName=gun&security=tls',
  );
  final ws = parseLink(
    'vless://11111111-2222-3333-4444-555555555555@w.example.com:443?type=ws&security=tls&path=/ws&host=cdn.example.com',
  );
  const u = '11111111-2222-3333-4444-555555555555';
  final extra = {
    'tuic': 'tuic://$u:pw@t.example.com:443?congestion_control=bbr&udp_relay_mode=native&sni=t.example.com',
    'ss2022': 'ss://2022-blake3-aes-128-gcm:AAECAwQFBgcICQoLDA0ODw%3D%3D@s.example.com:8388#ss',
    'ss-plugin': 'ss://YWVzLTEyOC1nY206cHc@s.example.com:8388/?plugin=v2ray-plugin%3Bmode%3Dwebsocket',
    'trojan-ws': 'trojan://pw@tr.example.com:443?type=ws&path=%2Ft&host=cdn.example.com&sni=cdn.example.com',
    'vmess':
        'vmess://${base64.encode(utf8.encode(jsonEncode({'v': '2', 'ps': 'v', 'add': 'v.example.com', 'port': '443', 'id': u, 'aid': '0', 'net': 'ws', 'path': '/w', 'host': 'h.example.com', 'tls': 'tls'})))}',
    'hy2-hop': 'hy2://pw@h.example.com:443?mport=20000-30000&obfs=salamander&obfs-password=op',
    'vless-httpupgrade': 'vless://$u@h.example.com:443?type=httpupgrade&security=tls&path=%2Fu&host=h.example.com',
    'vless-ws-ed': 'vless://$u@h.example.com:443?type=ws&security=tls&path=%2Fws%3Fed%3D2048',
  };
  const g = ConfigGenerator();
  final all = [entry, exit];
  final samples = {
    'tun-android-dns': const ConfigGenerator(android: true)
        .generateJson(entry, const AppSettings(blockEncryptedDns: true)),
    'tun-linux-dns': const ConfigGenerator(linux: true)
        .generateJson(entry, const AppSettings(blockEncryptedDns: true, enableIpv6: true, routeMode: RouteMode.all)),
    'tun': g.generateJson(exit, const AppSettings(), all: all),
    'tun-windows-apps': const ConfigGenerator(windows: true)
        .generateJson(exit, const AppSettings(directAppPaths: [r'C:\Games\Warface\Game.exe']), all: all),
    'tun-ru': g.generateJson(exit, const AppSettings(ruDirect: true), all: all),
    'proxy': g.generateJson(entry, const AppSettings(mode: ConnectionMode.systemProxy)),
    'proxy-grpc': g.generateJson(grpc, const AppSettings(mode: ConnectionMode.systemProxy, ruDirect: true)),
    'proxy-ws': g.generateJson(ws, const AppSettings(mode: ConnectionMode.systemProxy)),
  };
  extra.forEach((name, link) {
    samples[name] = g.generateJson(parseLink(link), const AppSettings(mode: ConnectionMode.systemProxy));
  });
  samples.forEach((name, json) => File('${dir.path}/$name.json').writeAsStringSync(json));
  stdout.writeln('wrote ${samples.length} configs to ${dir.path}');
}
