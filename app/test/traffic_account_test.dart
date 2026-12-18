import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:yotavpn/core/core_diagnostics.dart';
import 'package:yotavpn/core/performance_log.dart';
import 'package:yotavpn/core/traffic_account.dart';

void main() {
  test(
    'session totals add each sample and reset when the core goes away',
    () async {
      final account = TrafficAccount();
      addTearDown(account.dispose);
      account.follow(_ScriptedDiagnostics([(upload: 1000, download: 2048)]));
      await Future<void>.delayed(Duration.zero);
      expect(account.downloadTotal, 2048);
      expect(account.uploadTotal, 1000);
      expect(formatBytes(account.downloadTotal), '2,0 КБ');
      expect(formatBytes(0), '0 Б');
      expect(formatBytes(4000000), '3,8 МБ');

      account.follow(_ScriptedDiagnostics([(upload: 1, download: 1)]));
      await Future<void>.delayed(Duration.zero);
      expect(account.downloadTotal, 1);
      expect(account.uploadTotal, 1);

      account.follow(null);
      expect(account.downloadTotal, 0);
      expect(account.downloadRate, isNull);
    },
  );

  test('a socket closed before Clash headers stays inside the subscription', () async {
    final server = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
    addTearDown(server.close);
    server.listen((socket) => socket.destroy());
    final account = TrafficAccount();
    addTearDown(account.dispose);
    account.follow(CoreDiagnostics(port: server.port, secret: 'x'));
    await Future<void>.delayed(const Duration(milliseconds: 500));
    expect(account.downloadTotal, 0);
    expect(account.uploadTotal, 0);
  });
}

class _ScriptedDiagnostics extends CoreDiagnostics {
  _ScriptedDiagnostics(this.samples) : super(port: 1, secret: 'test');

  final List<TrafficSample> samples;

  @override
  Stream<TrafficSample> traffic() => Stream.fromIterable(samples);
}
