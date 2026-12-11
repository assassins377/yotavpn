import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:yotavpn/profiles/link_parser.dart';
import 'package:yotavpn/profiles/profile.dart';

const uuid = '11111111-2222-3333-4444-555555555555';
const pbk = 'Z84J2IelR9ch3k8VtlVhhs5ycBUlXA7wHBWcBrjqnAw';

void main() {
  group('vless://', () {
    test('Reality over TCP with vision flow', () {
      final p = parseLink(
        'vless://$uuid@vpn.example.com:443?type=tcp&security=reality&pbk=$pbk&sid=6ba85179e30d4fc2&sni=www.example.org&fp=chrome&flow=xtls-rprx-vision&encryption=none#Reality%20NL',
      );
      expect(p.type, ProfileType.vless);
      expect(p.uuid, uuid);
      expect(p.server, 'vpn.example.com');
      expect(p.port, 443);
      expect(p.security, 'reality');
      expect(p.publicKey, pbk);
      expect(p.shortId, '6ba85179e30d4fc2');
      expect(p.sni, 'www.example.org');
      expect(p.fingerprint, 'chrome');
      expect(p.flow, 'xtls-rprx-vision');
      expect(p.transport, 'tcp');
      expect(p.name, 'Reality NL');
    });

    test('gRPC + Reality', () {
      final p = parseLink(
        'vless://$uuid@grpc.example.com:8443?type=grpc&serviceName=gun&security=reality&pbk=$pbk&sni=example.org#g',
      );
      expect(p.transport, 'grpc');
      expect(p.serviceName, 'gun');
      expect(p.port, 8443);
    });

    test('WebSocket + TLS with path, host and alpn', () {
      final p = parseLink(
        'vless://$uuid@ws.example.com:443?type=ws&security=tls&path=%2Fws%3Fed%3D2048&host=cdn.example.com&sni=cdn.example.com&alpn=h2,http/1.1#WS',
      );
      expect(p.transport, 'ws');
      expect(p.security, 'tls');
      expect(p.path, '/ws?ed=2048');
      expect(p.hostHeader, 'cdn.example.com');
      expect(p.alpn, ['h2', 'http/1.1']);
    });

    test('URL-encoded unicode name and emoji', () {
      final p = parseLink(
        'vless://$uuid@example.com:443?security=none#%F0%9F%87%B7%F0%9F%87%BA%20%D0%9C%D0%BE%D1%81%D0%BA%D0%B2%D0%B0',
      );
      expect(p.name, '🇷🇺 Москва');
    });

    test('IPv6 host', () {
      final p = parseLink('vless://$uuid@[2001:db8::1]:443?security=reality&pbk=$pbk#v6');
      expect(p.server, '2001:db8::1');
      expect(p.port, 443);
      expect(p.displayAddress, '[2001:db8::1]:443');
    });

    test('defaults when params are missing', () {
      final p = parseLink('vless://$uuid@example.com');
      expect(p.port, 443);
      expect(p.transport, 'tcp');
      expect(p.security, 'none');
      expect(p.name, 'example.com');
      expect(p.flow, '');
    });

    test('type=raw is an alias for tcp, scheme is case-insensitive', () {
      final p = parseLink('VLESS://$uuid@example.com:443?type=raw#x');
      expect(p.transport, 'tcp');
    });

    test('rejects missing uuid', () {
      expect(() => parseLink('vless://example.com:443?type=tcp'), throwsFormatException);
    });

    test('rejects reality without pbk', () {
      expect(() => parseLink('vless://$uuid@example.com:443?security=reality&sni=a.com'), throwsFormatException);
    });

    test('rejects xhttp with explanation', () {
      expect(
        () => parseLink('vless://$uuid@example.com:443?type=xhttp&security=reality&pbk=$pbk'),
        throwsA(isA<FormatException>().having((e) => e.message, 'message', contains('XHTTP'))),
      );
    });

    test('rejects bad port', () {
      expect(() => parseLink('vless://$uuid@example.com:99999'), throwsFormatException);
    });
  });

  group('hy2:// / hysteria2://', () {
    test('salamander obfs and sni', () {
      final p = parseLink(
        'hy2://s3cr3t-pass@hy.example.com:8443?sni=hy.example.com&obfs=salamander&obfs-password=obfsPass#HY2%20FI',
      );
      expect(p.type, ProfileType.hysteria2);
      expect(p.password, 's3cr3t-pass');
      expect(p.server, 'hy.example.com');
      expect(p.port, 8443);
      expect(p.obfs, 'salamander');
      expect(p.obfsPassword, 'obfsPass');
      expect(p.sni, 'hy.example.com');
      expect(p.insecure, isFalse);
      expect(p.name, 'HY2 FI');
    });

    test('hysteria2:// scheme, insecure=1, encoded password', () {
      final p = parseLink('hysteria2://p%40ss%3Aword@203.0.113.10:443?insecure=1#test');
      expect(p.password, 'p@ss:word');
      expect(p.insecure, isTrue);
      expect(p.server, '203.0.113.10');
    });

    test('IPv6 and default port', () {
      final p = parseLink('hy2://pw@[2001:db8::2]/?sni=example.com');
      expect(p.server, '2001:db8::2');
      expect(p.port, 443);
      expect(p.name, '2001:db8::2');
    });

    test('no password is accepted (empty), auth= is an alias', () {
      expect(parseLink('hy2://hy.example.com:443').password, '');
      expect(parseLink('hy2://hy.example.com:443?auth=tok').password, 'tok');
    });

    test('rejects salamander without password and unknown obfs', () {
      expect(() => parseLink('hy2://pw@example.com:443?obfs=salamander'), throwsFormatException);
      expect(() => parseLink('hy2://pw@example.com:443?obfs=xor&obfs-password=a'), throwsFormatException);
    });
  });

  group('parseMany', () {
    const links =
        'vless://$uuid@a.example.com:443?security=reality&pbk=$pbk#A\n'
        'hy2://pw@b.example.com:443#B';

    test('multi-line paste with blanks, comments and garbage', () {
      final r = parseMany('\n# my servers\n$links\r\n\nnot a link\nss://unsupported\n');
      expect(r.profiles.map((p) => p.name), ['A', 'B']);
      expect(r.errors, hasLength(2));
    });

    test('base64 subscription body (standard, wrapped)', () {
      final b64 = base64.encode(utf8.encode(links));
      final wrapped = '${b64.substring(0, 20)}\n${b64.substring(20)}';
      final r = parseMany(wrapped);
      expect(r.profiles, hasLength(2));
      expect(r.errors, isEmpty);
    });

    test('base64url without padding', () {
      final b64 = base64Url.encode(utf8.encode('$links\n')).replaceAll('=', '');
      final r = parseMany(b64);
      expect(r.profiles, hasLength(2));
    });

    test('empty input', () {
      final r = parseMany('   ');
      expect(r.profiles, isEmpty);
      expect(r.errors, isEmpty);
    });

    test('ids are unique', () {
      final r = parseMany('$links\n$links');
      expect(r.profiles.map((p) => p.id).toSet(), hasLength(4));
    });
  });

  test('Profile JSON round-trip', () {
    final p = parseLink('vless://$uuid@[2001:db8::1]:443?type=ws&security=tls&path=/x&host=h.example.com&alpn=h2#n')
        .copyWith(detourId: 'abc');
    final back = Profile.fromJson(p.toJson());
    expect(back.toJson(), p.toJson());
    expect(back.detourId, 'abc');
  });
}
