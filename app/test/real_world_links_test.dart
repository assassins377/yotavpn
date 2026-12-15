// Regression tests: links as exported by v2rayNG / 3x-ui / Marzban / Hiddify /
// Shadowrocket etc. All hosts, UUIDs, keys and passwords are placeholders.
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:yotavpn/profiles/link_parser.dart';
import 'package:yotavpn/profiles/profile.dart';

const u = 'b2581b85-1111-4222-8333-444455556666';
const pbk = 'Z84J2IelR9ch3k8VtlVhhs5ycBUlXA7wHBWcBrjqnAw';

String b64(String s) => base64.encode(utf8.encode(s));
String b64u(String s) => base64Url.encode(utf8.encode(s)).replaceAll('=', '');

void main() {
  group('VLESS real-world exports', () {
    test('3x-ui reality/tcp/vision with spx, headerType, encryption', () {
      final p = parseLink(
        'vless://$u@example.com:443?type=tcp&encryption=none&security=reality&pbk=$pbk&fp=chrome&sni=www.example.org&sid=6ba8&spx=%2F&flow=xtls-rprx-vision#user-abc',
      );
      expect(p.transport, 'tcp');
      expect(p.security, 'reality');
      expect(p.flow, 'xtls-rprx-vision');
      expect(p.name, 'user-abc');
    });

    test('v2rayNG style: headerType=none, alpn encoded, name with spaces and emoji', () {
      final p = parseLink(
        'vless://$u@example.com:443?encryption=none&flow=xtls-rprx-vision&security=reality&sni=a.example.org&fp=chrome&pbk=$pbk&sid=ab&type=tcp&headerType=none&alpn=h2%2Chttp%2F1.1#🇫🇮 Finland 01',
      );
      expect(p.name, '🇫🇮 Finland 01');
      expect(p.alpn, ['h2', 'http/1.1']);
    });

    test('type absent means tcp (not xhttp)', () {
      final p = parseLink(
        'vless://$u@example.com:443?security=reality&pbk=$pbk&sni=a.com&host=xhttp.example.com&path=%2Fxhttp#n',
      );
      expect(p.transport, 'tcp');
      expect(p.hostHeader, 'xhttp.example.com');
      expect(p.path, '/xhttp');
    });

    test('type=raw / tcp / uppercase TCP all mean tcp', () {
      for (final t in ['raw', 'tcp', 'TCP']) {
        expect(parseLink('vless://$u@example.com:443?type=$t&security=none').transport, 'tcp');
      }
    });

    test('security=none with host/path params', () {
      final p = parseLink('vless://$u@example.com:80?type=ws&security=none&path=%2F&host=cdn.example.com');
      expect(p.security, 'none');
      expect(p.transport, 'ws');
    });

    test('gRPC variants: mode=gun / multi, empty authority', () {
      for (final mode in ['gun', 'multi']) {
        final p = parseLink(
          'vless://$u@example.com:443?type=grpc&serviceName=svc&mode=$mode&authority=&security=reality&pbk=$pbk&sni=a.com&fp=chrome&sid=1a#g',
        );
        expect(p.transport, 'grpc');
        expect(p.serviceName, 'svc');
      }
    });

    test('httpupgrade, h2 and websocket early data', () {
      expect(
        parseLink('vless://$u@example.com:443?type=httpupgrade&security=tls&path=%2Fup&host=h.example.com').transport,
        'httpupgrade',
      );
      expect(
        parseLink('vless://$u@example.com:443?type=h2&security=tls&path=%2Fh2&host=h.example.com').transport,
        'http',
      );
      expect(parseLink('vless://$u@example.com:443?type=ws&security=tls&path=%2Fws%3Fed%3D2048').path, '/ws?ed=2048');
    });

    test('allowInsecure and legacy security=xtls', () {
      expect(parseLink('vless://$u@example.com:443?security=tls&allowInsecure=1').insecure, isTrue);
      expect(parseLink('vless://$u@example.com:443?security=xtls&flow=xtls-rprx-direct').security, 'tls');
    });

    test('uppercase scheme, query keys in odd case', () {
      final p = parseLink('VLESS://$u@example.com:443?Type=grpc&ServiceName=svc&Security=TLS&SNI=a.example.org');
      expect(p.transport, 'grpc');
      expect(p.serviceName, 'svc');
      expect(p.security, 'tls');
      expect(p.sni, 'a.example.org');
    });

    test('trailing whitespace, CRLF, NBSP, zero-width and quotes are stripped', () {
      final link = 'vless://$u@example.com:443?security=none#x';
      for (final wrapped in ['  $link  ', '$link\r\n', '\u00A0$link\u200B', '"$link"', '<$link>', '\uFEFF$link']) {
        expect(parseLink(wrapped).server, 'example.com', reason: wrapped);
      }
    });

    test('HTML-escaped ampersands from messengers', () {
      final p = parseLink('vless://$u@example.com:443?type=grpc&amp;serviceName=svc&amp;security=none');
      expect(p.serviceName, 'svc');
    });

    test('URL-encoded cyrillic name, raw % in name, raw unicode in query', () {
      expect(
        parseLink('vless://$u@example.com:443?security=none#%D0%A4%D0%B8%D0%BD%D0%BB%D1%8F%D0%BD%D0%B4%D0%B8%D1%8F')
            .name,
        'Финляндия',
      );
      expect(parseLink('vless://$u@example.com:443?security=none#100%').name, '100%');
      expect(parseLink('vless://$u@example.com:443?security=none&path=/привет#n').path, '/привет');
    });

    test('IPv6, default port, ports with surrounding spaces', () {
      expect(parseLink('vless://$u@[2001:db8::1]:8443?security=none').displayAddress, '[2001:db8::1]:8443');
      expect(parseLink('vless://$u@example.com?security=none').port, 443);
    });

    test('XHTTP is rejected only for type=xhttp / splithttp', () {
      for (final t in ['xhttp', 'XHTTP', 'splithttp']) {
        expect(
          () => parseLink('vless://$u@example.com:443?type=$t&path=%2F&mode=auto&security=reality&pbk=$pbk'),
          throwsA(isA<FormatException>().having((e) => e.message, 'message', contains('XHTTP'))),
        );
      }
    });

    test('unsupported things give specific reasons', () {
      String why(String l) {
        try {
          parseLink(l);
        } on FormatException catch (e) {
          return e.message;
        }
        return 'accepted';
      }

      expect(why('vless://$u@example.com:443?type=kcp'), contains('kcp'));
      expect(why('vless://$u@example.com:443?encryption=mlkem768x25519plus.native.0rtt.abc'), contains('encryption'));
      expect(why('vless://$u@example.com:443?security=reality'), contains('pbk'));
      expect(why('vless://example.com:443'), contains('UUID'));
      expect(why('vless://$u@:443'), contains('адрес'));
      expect(why('vless://$u@example.com:70000'), contains('порт'));
      expect(why('vless://$u@[2001:db8::1:443'), contains('IPv6'));
      expect(why('vless://$u@example.com:443?type=tcp&headerType=http'), contains('headerType'));
    });
  });

  group('Hysteria2 real-world exports', () {
    test('insecure, sni, name', () {
      final p = parseLink('hy2://pass@example.com:443?insecure=1&sni=a.example.org#hy-1');
      expect(p.insecure, isTrue);
      expect(p.sni, 'a.example.org');
      expect(p.serverPorts, isEmpty);
    });

    test('obfs-password and obfs_password both work', () {
      for (final k in ['obfs-password', 'obfs_password']) {
        expect(parseLink('hysteria2://p@example.com:443?obfs=salamander&$k=sec').obfsPassword, 'sec');
      }
    });

    test('port hopping: mport, ports, range in authority', () {
      expect(parseLink('hy2://p@example.com:443?mport=20000-30000').serverPorts, ['443:443', '20000:30000']);
      expect(parseLink('hy2://p@example.com:443?ports=20000:30000').serverPorts, ['443:443', '20000:30000']);
      final r = parseLink('hy2://p@example.com:20000-30000/?hop-interval=15');
      expect(r.serverPorts, ['20000:30000']);
      expect(r.port, 20000);
      expect(r.hopInterval, '15s');
      expect(parseLink('hy2://p@example.com:443,5000-6000/').serverPorts, ['443:443', '5000:6000']);
    });

    test('discrete ports stay as hop targets', () {
      final listed = parseLink('hy2://pw@example.com:443,8443');
      expect(listed.serverPorts, ['443:443', '8443:8443']);
      expect(listed.port, 443);
      expect(parseLink('hy2://pw@example.com:443?ports=443,8443,9443').serverPorts, [
        '443:443',
        '8443:8443',
        '9443:9443',
      ]);
      expect(parseLink('hy2://pw@example.com:443?mport=8443').serverPorts, ['443:443', '8443:8443']);
      expect(parseLink('hy2://pw@example.com:443?insecure=1').serverPorts, isEmpty);
    });

    test('password with special chars and user:pass form', () {
      expect(parseLink('hy2://user%3Apass@example.com:443').password, 'user:pass');
      expect(parseLink('hy2://a%2Bb%2Fc%3D@example.com:443').password, 'a+b/c=');
    });

    test('obfs=none is no obfs; bad obfs gives reason', () {
      expect(parseLink('hy2://p@example.com:443?obfs=none').obfs, '');
      expect(() => parseLink('hy2://p@example.com:443?obfs=xor&obfs-password=a'), throwsFormatException);
    });

    test('hysteria v1 gets its own message', () {
      expect(
        () => parseLink('hysteria://example.com:443?auth=x&upmbps=10&downmbps=50'),
        throwsA(isA<FormatException>().having((e) => e.message, 'm', contains('Hysteria2'))),
      );
    });
  });

  group('TUIC', () {
    test('v5 link', () {
      final p = parseLink(
        'tuic://$u:pa%24%24word@example.com:443?congestion_control=bbr&udp_relay_mode=native&alpn=h3&sni=a.example.org&allow_insecure=1#TUIC%20FI',
      );
      expect(p.type, ProfileType.tuic);
      expect(p.uuid, u);
      expect(p.password, 'pa\$\$word');
      expect(p.congestion, 'bbr');
      expect(p.udpRelayMode, 'native');
      expect(p.insecure, isTrue);
      expect(p.alpn, ['h3']);
      expect(p.name, 'TUIC FI');
    });

    test('dashes in parameter names', () {
      final p = parseLink('tuic://$u:pw@example.com:443?congestion-control=cubic&udp-relay-mode=quic');
      expect(p.congestion, 'cubic');
      expect(p.udpRelayMode, 'quic');
    });

    test('missing uuid is reported', () {
      expect(() => parseLink('tuic://example.com:443'), throwsFormatException);
    });
  });

  group('Shadowsocks', () {
    test('SIP002 with base64 userinfo', () {
      final p = parseLink('ss://${b64u('chacha20-ietf-poly1305:pass123')}@example.com:8388#SS%20Node');
      expect(p.method, 'chacha20-ietf-poly1305');
      expect(p.password, 'pass123');
      expect(p.name, 'SS Node');
    });

    test('SIP002 with standard base64 incl. padding and trailing slash', () {
      final p = parseLink('ss://${b64('aes-256-gcm:pw')}@example.com:8388/#n');
      expect(p.method, 'aes-256-gcm');
      expect(p.password, 'pw');
    });

    test('2022 with base64 userinfo', () {
      final key = base64.encode(List.generate(16, (i) => i));
      final p = parseLink('ss://${b64u('2022-blake3-aes-128-gcm:$key')}@example.com:443#s2022');
      expect(p.method, '2022-blake3-aes-128-gcm');
      expect(p.password, key);
      expect(p.protocolLabel, 'Shadowsocks-2022');
    });

    test('2022 with plain percent-encoded userinfo and multi-user key', () {
      final p = parseLink('ss://2022-blake3-aes-256-gcm:aGVsbG8%3D%3AdXNlcg%3D%3D@example.com:443#s');
      expect(p.method, '2022-blake3-aes-256-gcm');
      expect(p.password, 'aGVsbG8=:dXNlcg==');
    });

    test('legacy fully-base64 form', () {
      final p = parseLink('ss://${b64('aes-128-gcm:pw@example.com:8388')}#old');
      expect(p.server, 'example.com');
      expect(p.port, 8388);
      expect(p.method, 'aes-128-gcm');
      expect(p.name, 'old');
    });

    test('IPv6 host', () {
      final p = parseLink('ss://${b64u('aes-128-gcm:pw')}@[2001:db8::5]:8388');
      expect(p.server, '2001:db8::5');
    });

    test('plugin v2ray-plugin / obfs-local, unknown plugin rejected', () {
      final ui = b64u('aes-128-gcm:pw');
      final p = parseLink('ss://$ui@example.com:443/?plugin=v2ray-plugin%3Bmode%3Dwebsocket%3Bhost%3Da.example.org#p');
      expect(p.plugin, 'v2ray-plugin');
      expect(p.pluginOpts, 'mode=websocket;host=a.example.org');
      expect(parseLink('ss://$ui@example.com:443/?plugin=simple-obfs%3Bobfs%3Dtls').plugin, 'obfs-local');
      expect(() => parseLink('ss://$ui@example.com:443/?plugin=kcptun'), throwsFormatException);
    });

    test('bad method / garbage give reasons', () {
      expect(() => parseLink('ss://${b64u('foo-bar:pw')}@example.com:443'), throwsFormatException);
      expect(() => parseLink('ss://!!!!@example.com:443'), throwsFormatException);
      expect(() => parseLink('ss://not-base64'), throwsFormatException);
    });
  });

  group('Trojan', () {
    test('tls tcp by default', () {
      final p = parseLink('trojan://pa%40ss@example.com:443?sni=a.example.org&allowInsecure=0#T');
      expect(p.type, ProfileType.trojan);
      expect(p.password, 'pa@ss');
      expect(p.security, 'tls');
      expect(p.sni, 'a.example.org');
      expect(p.insecure, isFalse);
    });

    test('ws + tls with host/path/alpn', () {
      final p = parseLink(
        'trojan://pw@example.com:443?type=ws&host=cdn.example.com&path=%2Ftr&security=tls&alpn=http%2F1.1&fp=chrome',
      );
      expect(p.transport, 'ws');
      expect(p.path, '/tr');
      expect(p.hostHeader, 'cdn.example.com');
      expect(p.alpn, ['http/1.1']);
    });

    test('grpc', () {
      expect(parseLink('trojan://pw@example.com:443?type=grpc&serviceName=g').serviceName, 'g');
    });
  });

  group('VMess', () {
    Map<String, Object> vm({String net = 'ws', String tls = 'tls'}) => {
      'v': '2',
      'ps': 'VMess Node',
      'add': 'example.com',
      'port': '443',
      'id': u,
      'aid': '0',
      'scy': 'auto',
      'net': net,
      'type': 'none',
      'host': 'cdn.example.com',
      'path': '/vm',
      'tls': tls,
      'sni': 'cdn.example.com',
      'alpn': 'h2,http/1.1',
      'fp': 'chrome',
    };

    test('classic base64 JSON, ws+tls', () {
      final p = parseLink('vmess://${b64(jsonEncode(vm()))}');
      expect(p.type, ProfileType.vmess);
      expect(p.name, 'VMess Node');
      expect(p.server, 'example.com');
      expect(p.port, 443);
      expect(p.uuid, u);
      expect(p.transport, 'ws');
      expect(p.security, 'tls');
      expect(p.path, '/vm');
      expect(p.hostHeader, 'cdn.example.com');
      expect(p.alpn, ['h2', 'http/1.1']);
    });

    test('port as number, unpadded url-safe base64, no tls, grpc', () {
      final j = vm(net: 'grpc', tls: '')
        ..['port'] = 8443
        ..['path'] = 'svc';
      final p = parseLink('vmess://${b64u(jsonEncode(j))}');
      expect(p.port, 8443);
      expect(p.security, 'none');
      expect(p.transport, 'grpc');
      expect(p.serviceName, 'svc');
    });

    test('xhttp / kcp are rejected with reason', () {
      expect(
        () => parseLink('vmess://${b64(jsonEncode(vm(net: 'xhttp')))}'),
        throwsA(isA<FormatException>().having((e) => e.message, 'm', contains('XHTTP'))),
      );
      expect(() => parseLink('vmess://${b64(jsonEncode(vm(net: 'kcp')))}'), throwsFormatException);
    });

    test('URI style vmess://uuid@host:port', () {
      final p = parseLink(
        'vmess://$u@example.com:443?type=ws&security=tls&path=%2Fw&host=a.example.org&encryption=auto#uri',
      );
      expect(p.uuid, u);
      expect(p.transport, 'ws');
      expect(p.name, 'uri');
    });

    test('garbage payload', () {
      expect(() => parseLink('vmess://${b64('not json')}'), throwsFormatException);
      expect(() => parseLink('vmess://%%%'), throwsFormatException);
    });
  });

  group('parseMany with real clipboards', () {
    final vless =
        'vless://$u@a.example.com:443?type=tcp&security=reality&pbk=$pbk&sni=a.com&fp=chrome&sid=ab&flow=xtls-rprx-vision#A';
    final hy2 = 'hy2://pw@b.example.com:443?sni=b.example.com#B';
    final tuic = 'tuic://$u:pw@c.example.com:443?congestion_control=bbr#C';
    final ss = 'ss://${b64u('aes-128-gcm:pw')}@d.example.com:8388#D';

    test('CRLF separated paste with trailing spaces', () {
      final r = parseMany('  $vless  \r\n$hy2 \r\n\r\n$tuic\r\n$ss\r\n');
      expect(r.profiles.map((p) => p.name), ['A', 'B', 'C', 'D']);
      expect(r.errors, isEmpty);
    });

    test('several links on one line separated by spaces', () {
      final r = parseMany('$vless $hy2   $tuic');
      expect(r.profiles, hasLength(3));
    });

    test('link names with spaces stay intact when one per line', () {
      final r = parseMany(
        'vless://$u@a.example.com:443?security=none#My Server 1\nhy2://pw@b.example.com:443#My Other',
      );
      expect(r.profiles.map((p) => p.name), ['My Server 1', 'My Other']);
    });

    test('vless is not split at its trailing "ss://"-like suffix', () {
      expect(parseMany(vless).profiles, hasLength(1));
    });

    test('base64 subscription with mixed protocols (v2rayN style)', () {
      final vm =
          'vmess://${b64(jsonEncode({'v': '2', 'ps': 'V', 'add': 'e.example.com', 'port': 443, 'id': u, 'net': 'tcp'}))}';
      final sub = b64('$vless\n$hy2\n$tuic\n$ss\n$vm\ntrojan://pw@f.example.com:443#T\n');
      final r = parseMany(sub);
      expect(r.errors, isEmpty);
      expect(r.profiles.map((p) => p.type), [
        ProfileType.vless,
        ProfileType.hysteria2,
        ProfileType.tuic,
        ProfileType.shadowsocks,
        ProfileType.vmess,
        ProfileType.trojan,
      ]);
    });

    test('per-link errors name the link, hide secrets and say why', () {
      final xhttp = 'vless://$u@x.example.com:443?type=xhttp&path=%2F&mode=auto&security=reality&pbk=$pbk#XH';
      final r = parseMany(
        '$vless\n$xhttp\nhysteria://h.example.com:1?auth=x\nhttps://sub.example.com/sub/token123\nhello world\nwireguard://k@w.example.com:51820',
      );
      expect(r.profiles, hasLength(1));
      expect(r.errors, hasLength(5));
      expect(r.errors[0].index, 2);
      expect(r.errors[0].reason, contains('XHTTP'));
      expect(r.errors[0].preview, contains('x.example.com'));
      expect(r.errors[0].preview, isNot(contains(u)));
      expect(r.errors[0].toString(), startsWith('Ссылка №2 (vless://***@x.example.com:443 #XH)'));
      expect(r.errors[1].reason, contains('Hysteria2'));
      expect(r.errors[2].reason, contains('подписк'));
      expect(r.errors[3].reason, contains('Не похоже'));
      expect(r.errors[4].reason, contains('wireguard'));
    });

    test('comments and blank lines are ignored', () {
      final r = parseMany('# servers\n// more\n\n$hy2');
      expect(r.profiles, hasLength(1));
      expect(r.errors, isEmpty);
    });

    test('a single xhttp link yields exactly one specific error', () {
      final r = parseMany('vless://$u@x.example.com:443?type=xhttp&security=reality&pbk=$pbk&sni=a.com&sid=ab#only');
      expect(r.profiles, isEmpty);
      expect(r.errors.single.reason, contains('Xray-core'));
    });
  });
}
