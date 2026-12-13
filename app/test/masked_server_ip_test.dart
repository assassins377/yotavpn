import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:yotavpn/core/masked_server_ip.dart';

void main() {
  test('masks both address families including mapped IPv4', () async {
    expect(await maskedServerIp('203.0.113.25'), '203.0.***.***');
    expect(await maskedServerIp('2001:0db8:f00d::42'), '2001:db8:****');
    expect(await maskedServerIp('::ffff:203.0.113.25'), '203.0.***.***');
    expect(maskServerInLabel('Профиль 203.0.113.25:443', '203.0.113.25'), 'Профиль 203.0.***.***:443');
  });

  test('returns only the masked result of a hostname lookup', () async {
    final masked = await maskedServerIp(
      'vpn.example.org',
      lookup: (name) async {
        expect(name, 'vpn.example.org');
        return [InternetAddress('192.0.2.61')];
      },
    );
    expect(masked, '192.0.***.***');
  });

  test('a failed lookup leaves the server address hidden', () async {
    final masked = await maskedServerIp(
      'vpn.example.org',
      lookup: (_) async {
        throw const SocketException('DNS unavailable');
      },
    );
    expect(masked, isNull);
  });
}
