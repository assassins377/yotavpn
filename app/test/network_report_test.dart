import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:yotavpn/core/core_service.dart';
import 'package:yotavpn/core/network_report.dart';
import 'package:yotavpn/core/core_diagnostics.dart';
import 'package:yotavpn/profiles/link_parser.dart';

void main() {
  test('local API errors cannot turn into a negative outbound verdict', () async {
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    addTearDown(() => server.close(force: true));
    var code = 401;
    var body = 'broken';
    var calls = 0;
    server.listen((request) async {
      calls++;
      request.response.statusCode = code;
      request.response.write(body);
      await request.response.close();
    });
    final core = CoreDiagnostics(port: server.port, secret: 'private');
    for (final status in [401, 404, 500, 200, 200]) {
      code = status;
      calls = 0;
      await expectLater(core.measureHealth(), throwsA(isA<ProbeUnavailable>()));
      expect(calls, 1);
      if (code == 200) body = '{"delay":0}';
    }
    for (final status in [503, 504]) {
      calls = 0;
      code = status;
      await expectLater(core.measureHealth(dnsProbe: false), throwsA(isA<TunnelProbeException>()
          .having((e) => e.kind, 'kind', code == 503 ? TunnelProbeKind.controlUnreachable : TunnelProbeKind.timedOut)));
      expect(calls, 3);
    }
  });

  for (final success in [true, false]) {
    test(
      'local Clash checks DNS once and omits secrets, success=$success',
      () async {
        final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
        addTearDown(() => server.close(force: true));
        final paths = <String>[];
        server.listen((r) async {
          paths.add(r.uri.path);
          expect(r.headers.value('authorization'), 'Bearer private-token');
          if (r.uri.path == '/dns/query') {
            r.response.write(
              success ? '{"Answer":["private-address"]}' : '{"Answer":[]}',
            );
          } else if (success) {
            r.response.write('{"delay":24,"name":"private-url"}');
          } else {
            r.response.statusCode = 504;
            r.response.write('private-password');
          }
          await r.response.close();
        });
        final report = await tunnelReport(
          CoreDiagnostics(port: server.port, secret: 'private-token'),
        );
        expect(report, isNot(contains('private')));
        expect(
          report,
          contains(
            success ? 'получен ответ через VPN' : 'время ожидания истекло',
          ),
        );
        expect(
          report,
          contains(success ? 'DNS ядра · есть ответ' : 'ответ не подтверждён'),
        );
        expect(paths, [
          '/dns/query',
          ...List.filled(success ? 1 : 3, '/proxies/proxy/delay'),
        ]);
      },
    );
  }
  test(
    'external IP goes through loopback CONNECT without direct fallback',
    () async {
      final server = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(server.close);
      var requested = false;
      server.listen((s) async {
        final first = String.fromCharCodes(await s.first);
        requested = first.startsWith('CONNECT api64.ipify.org:443 ');
        s.write('HTTP/1.1 403 Forbidden\r\nContent-Length: 0\r\n\r\n');
        await s.close();
      });
      await expectLater(proxyAddress(server.port), throwsA(isA<Exception>()));
      expect(requested, isTrue);
    },
  );
  test('malformed port has a useful hint without echoing input', () {
    expect(
      () => parseLink('vless://xxx@example.org:secret'),
      throwsA(
        isA<LinkParseException>().having(
          (e) => e.message,
          'hint',
          allOf(contains('65535'), isNot(contains('secret'))),
        ),
      ),
    );
  });
}
