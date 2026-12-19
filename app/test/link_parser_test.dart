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

    test('accepts xhttp reality', () {
      final extra = base64Url.encode(
        utf8.encode('{"xPaddingBytes":"100-1000","scMaxEachPostBytes":"1000000","scMinPostsIntervalMs":"30"}'),
      );
      final p = parseLink(
        'vless://$uuid@example.com:443?type=xhttp&security=reality&pbk=$pbk&mode=stream-one&path=%2Fxh&extra=$extra',
      );
      expect(p.transport, 'xhttp');
      expect(p.experimentalTransport, isTrue);
      expect(p.xhttpMode, 'stream-one');
      expect(p.path, '/xh');
      expect(p.security, 'reality');
      expect(p.xPaddingBytes, '100-1000');
      expect(p.scMaxEachPostBytes, '1000000');
      expect(p.scMinPostsIntervalMs, '30');
      expect(p.protocolLabel, contains('эксперимент'));
    });

    test('rejects xhttp vision, http3, split download, unknown extra and a bad extra', () {
      expect(
        () => parseLink('vless://$uuid@example.com:443?type=xhttp&security=reality&pbk=$pbk&flow=xtls-rprx-vision'),
        throwsA(isA<FormatException>().having((e) => e.message, 'message', contains('xtls-rprx-vision'))),
      );
      expect(
        () => parseLink('vless://$uuid@example.com:443?type=xhttp&security=tls&alpn=h3'),
        throwsA(isA<FormatException>().having((e) => e.message, 'message', contains('HTTP/3'))),
      );
      final split = base64Url.encode(utf8.encode('{"downloadSettings":{"address":"other.example.com"}}'));
      expect(
        () => parseLink('vless://$uuid@example.com:443?type=xhttp&security=tls&extra=$split'),
        throwsA(isA<FormatException>().having((e) => e.message, 'message', contains('Раздельные'))),
      );
      final mux = base64Url.encode(utf8.encode('{"xmux":{"maxConcurrency":"8-16"}}'));
      expect(
        () => parseLink('vless://$uuid@example.com:443?type=xhttp&security=tls&extra=$mux'),
        throwsA(isA<FormatException>().having((e) => e.message, 'message', contains('xmux'))),
      );
      expect(
        () => parseLink('vless://$uuid@example.com:443?type=xhttp&security=tls&mode=kcp'),
        throwsA(isA<FormatException>().having((e) => e.message, 'message', contains('Неизвестный режим'))),
      );
      expect(
        () => parseLink('vless://$uuid@example.com:443?type=xhttp&security=none&mode=stream-one'),
        throwsA(isA<FormatException>().having((e) => e.message, 'message', contains('stream-one'))),
      );
      expect(
        () => parseLink('vless://$uuid@example.com:443?type=xhttp&security=tls&extra=%%%'),
        throwsA(isA<FormatException>().having((e) => e.message, 'message', contains('не разбирается'))),
      );
    });

    test('a saved profile without xhttp fields stays plain', () {
      final stored = parseLink('vless://$uuid@example.com:443?type=tcp&security=none').toJson()..remove('xhttpMode');
      final again = Profile.fromJson(stored);
      expect(again.transport, 'tcp');
      expect(again.xhttpMode, isEmpty);
      expect(again.experimentalTransport, isFalse);
      expect(again.connectionKey, parseLink('vless://$uuid@example.com:443?type=tcp&security=none').connectionKey);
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

    test('pasted subscription URLs direct the user to subscriptions', () {
      final result = parseMany('https://example.org/subscription\nhttp://example.org/subscription');
      expect(result.profiles, isEmpty);
      expect(result.errors, hasLength(2));
      expect(result.errors.first.reason, contains('Профили → Подписки'));
      expect(result.errors.last.reason, contains('HTTPS-ссылка'));
    });

    test('ids are unique', () {
      final r = parseMany('$links\n$links');
      expect(r.profiles.map((p) => p.id).toSet(), hasLength(4));
    });
  });

  group('certificate pinning (pinSHA256) is rejected, not ignored', () {
    const pin = 'AA%3ABB%3ACC%3ADD';
    Matcher rejected() => throwsA(isA<LinkParseException>().having((e) => e.message, 'message', contains('pinSHA256')));

    test('hy2:// with pinSHA256 is rejected with a clear error', () {
      expect(() => parseLink('hy2://pw@example.com:443?sni=a.example.org&pinSHA256=$pin#hy'), rejected());
      expect(
        () => parseLink('hy2://pw@example.com:443?pinSHA256=$pin'),
        throwsA(isA<LinkParseException>().having((e) => e.message, 'message', contains('не поддерживается'))),
      );
    });

    test('hy2:// with pinSHA256 and insecure=1 is rejected (no downgrade)', () {
      expect(() => parseLink('hy2://pw@example.com:443?insecure=1&pinSHA256=$pin'), rejected());
      expect(() => parseLink('hysteria2://pw@example.com:443?pinSHA256=$pin&insecure=1'), rejected());
    });

    test('case and spelling variants of the key are rejected', () {
      for (final k in ['pinsha256', 'PINSHA256', 'PinSha256', 'pin_sha256', 'pin-sha256', 'PIN_SHA256', 'pcs']) {
        expect(() => parseLink('hy2://pw@example.com:443?insecure=1&$k=$pin'), rejected(), reason: k);
      }
    });

    test('empty pinSHA256 (no value) does not reject the link', () {
      for (final q in ['pinSHA256=', 'pinSHA256', 'pinSHA256=%20', 'insecure=1&pinSHA256=']) {
        final p = parseLink('hy2://pw@example.com:443?$q');
        expect(p.type, ProfileType.hysteria2, reason: q);
        expect(p.insecure, q.startsWith('insecure'), reason: q);
      }
    });

    test('normal Hysteria2 links parse as before', () {
      final a = parseLink(
        'hy2://s3cr3t-pass@hy.example.com:8443?sni=hy.example.com&obfs=salamander&obfs-password=obfsPass#HY2%20FI',
      );
      expect(a.password, 's3cr3t-pass');
      expect(a.server, 'hy.example.com');
      expect(a.port, 8443);
      expect(a.obfs, 'salamander');
      expect(a.insecure, isFalse);
      expect(a.name, 'HY2 FI');
      final b = parseLink('hysteria2://pw@example.com:443?insecure=1&sni=a.example.org&alpn=h3#hy-1');
      expect(b.insecure, isTrue);
      expect(b.sni, 'a.example.org');
      expect(b.alpn, ['h3']);
      expect(b.name, 'hy-1');
      // allowInsecure=true without a pin stays accepted.
      expect(parseLink('hy2://pw@example.com:443?allowInsecure=true').insecure, isTrue);
    });

    test('parseMany reports the pinned link as an error and keeps the others', () {
      final r = parseMany('hy2://pw@a.example.com:443#A\nhy2://pw@b.example.com:443?pinSHA256=$pin&insecure=1#B');
      expect(r.profiles.map((p) => p.name), ['A']);
      expect(r.errors, hasLength(1));
      expect(r.errors.single.reason, contains('pinSHA256'));
    });

    test('other TLS protocols with a pin are rejected consistently', () {
      expect(() => parseLink('vless://$uuid@example.com:443?security=tls&pcs=$pin&allowInsecure=1'), rejected());
      expect(() => parseLink('trojan://pw@example.com:443?pinSHA256=$pin'), rejected());
      expect(() => parseLink('tuic://$uuid:pw@example.com:443?pinSHA256=$pin&allow_insecure=1'), rejected());
      expect(() => parseLink('vmess://$uuid@example.com:443?security=tls&pcs=$pin'), rejected());
      // Without a pin they still parse.
      expect(parseLink('tuic://$uuid:pw@example.com:443?allow_insecure=1').insecure, isTrue);
      expect(parseLink('vless://$uuid@example.com:443?security=tls&pcs=').type, ProfileType.vless);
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
