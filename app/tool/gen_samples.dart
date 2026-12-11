// Writes sample sing-box configs (placeholder servers) for validation:
//   dart run tool/gen_samples.dart /tmp/yota-samples
//   ../core/bin/yotacheck -check -c /tmp/yota-samples/tun.json
import 'dart:io';

import 'package:yotavpn/config/app_settings.dart';
import 'package:yotavpn/config/config_generator.dart';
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
  const g = ConfigGenerator();
  final all = [entry, exit];
  final samples = {
    'tun': g.generateJson(exit, const AppSettings(), all: all),
    'tun-ru': g.generateJson(exit, const AppSettings(ruDirect: true), all: all),
    'proxy': g.generateJson(entry, const AppSettings(mode: ConnectionMode.systemProxy)),
    'proxy-grpc': g.generateJson(grpc, const AppSettings(mode: ConnectionMode.systemProxy, ruDirect: true)),
    'proxy-ws': g.generateJson(ws, const AppSettings(mode: ConnectionMode.systemProxy)),
  };
  samples.forEach((name, json) => File('${dir.path}/$name.json').writeAsStringSync(json));
  stdout.writeln('wrote ${samples.length} configs to ${dir.path}');
}
