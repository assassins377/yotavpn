import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:yotavpn/platform/app_http_client.dart';

void main() {
  tearDown(() => bindAppLocalProxyPort(null));

  test('HTTP follows the live proxy and refuses a direct redirect after disconnect', () async {
    final proxy = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    final destination = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    final client = createAppHttpClient();
    addTearDown(() async {
      client.close(force: true);
      await proxy.close(force: true);
      await destination.close(force: true);
    });
    var direct = 0;
    destination.listen((request) {
      direct++;
      request.response.close();
    });
    final target = Uri.parse('http://127.0.0.1:${destination.port}/next');
    final observed = <String>[];
    int? port = proxy.port;
    bindAppLocalProxyPort(() => port);
    proxy.listen((request) {
      observed.add(request.uri.toString());
      port = null;
      request.response.redirect(target);
    });
    final first = Uri.parse('http://lookup.invalid/subscription');
    final request = await client.getUrl(first).timeout(const Duration(seconds: 5));
    await expectLater(request.close().timeout(const Duration(seconds: 5)), throwsA(isA<HttpException>()));
    expect(observed, [first.toString()]);
    expect(direct, 0);
  });

  test('a previous app instance cannot unbind a newer proxy', () {
    int? first() => 10001;
    int? next() => 10002;
    bindAppLocalProxyPort(first);
    bindAppLocalProxyPort(next);
    unbindAppLocalProxyPort(first);
    expect(activeAppLocalProxyPort(), 10002);
    unbindAppLocalProxyPort(next);
    expect(activeAppLocalProxyPort(), isNull);
  });
}
