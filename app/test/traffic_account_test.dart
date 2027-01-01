import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:yotavpn/core/core_diagnostics.dart';
import 'package:yotavpn/core/performance_log.dart';
import 'package:yotavpn/core/traffic_account.dart';

void main() {
  testWidgets('a failed traffic stream is cancelled before a single retry', (
    tester,
  ) async {
    final diagnostics = _LiveDiagnostics();
    final account = TrafficAccount()..follow(diagnostics);
    addTearDown(account.dispose);
    final old = diagnostics.streams.single;
    old.add((download: 7, upload: 1));
    old.addError(const SocketException('broken'));
    old.add((download: 100, upload: 100));
    await tester.pump();
    expect(old.hasListener, isFalse);
    expect(account.downloadTotal, 7);
    expect(account.recent.last, isNull);
    await tester.pump(const Duration(seconds: 2));
    expect(diagnostics.streams, hasLength(2));
    unawaited(old.close());
    diagnostics.streams.last.add((download: 3, upload: 2));
    await tester.pump(const Duration(seconds: 5));
    expect(account.downloadTotal, 10);
    expect(diagnostics.streams, hasLength(2));
    account.follow(null);
    await tester.pump(const Duration(minutes: 1));
    expect(diagnostics.streams.last.hasListener, isFalse);
    expect(diagnostics.streams, hasLength(2));
  });

  testWidgets(
    'hiding the window keeps the traffic stream, counters and bounded history',
    (tester) async {
      final diagnostics = _LiveDiagnostics();
      final account = TrafficAccount()..follow(diagnostics);
      var notifications = 0;
      var recorded = 0;
      account.addListener(() => notifications++);
      final logs = account.samples.listen((_) => recorded++);
      account.setWindowVisible(false);
      for (var i = 0; i < 3600; i++) {
        diagnostics.streams.single.add((download: i, upload: 1));
      }
      await tester.pump();
      expect(notifications, 0);
      expect(recorded, 3600);
      expect(account.downloadTotal, 3599 * 1800);
      expect(account.uploadTotal, 3600);
      expect(account.recent, hasLength(60));
      expect(account.recent.first?.download, 3540);
      account.setWindowVisible(true);
      expect(notifications, 1);
      expect(account.downloadRate, 3599);
      account.setWindowVisible(false);
      account.setWindowVisible(true);
      expect(notifications, 1);
      expect(diagnostics.streams, hasLength(1));
      unawaited(logs.cancel());
      account.dispose();
      expect(diagnostics.streams.single.hasListener, isFalse);
    },
  );

  testWidgets('idle traffic updates the chart until the last peak rolls off', (
    tester,
  ) async {
    final diagnostics = _LiveDiagnostics();
    final account = TrafficAccount()..follow(diagnostics);
    addTearDown(account.dispose);
    var paints = 0;
    var recorded = 0;
    account.addListener(() => paints++);
    final logs = account.samples.listen((_) => recorded++);
    final stream = diagnostics.streams.single;
    stream.add((download: 500, upload: 1));
    for (var i = 0; i < 3600; i++) {
      stream.add((download: 0, upload: 0));
    }
    await tester.pump();
    expect(account.recent, hasLength(TrafficAccount.capacity));
    expect(account.recent.every((sample) => sample?.download == 0), isTrue);
    expect(recorded, 3601);
    expect(paints, 1 + TrafficAccount.capacity);
    stream.add((download: 1, upload: 1));
    await tester.pump();
    expect(paints, 2 + TrafficAccount.capacity);
    expect(account.downloadTotal, 501);
    unawaited(logs.cancel());
  });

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

  test(
    'a socket closed before Clash headers stays inside the subscription',
    () async {
      final server = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(server.close);
      server.listen((socket) => socket.destroy());
      final account = TrafficAccount();
      addTearDown(account.dispose);
      account.follow(CoreDiagnostics(port: server.port, secret: 'x'));
      await Future<void>.delayed(const Duration(milliseconds: 500));
      expect(account.downloadTotal, 0);
      expect(account.uploadTotal, 0);
    },
  );
}

class _ScriptedDiagnostics extends CoreDiagnostics {
  _ScriptedDiagnostics(this.samples) : super(port: 1, secret: 'test');

  final List<TrafficSample> samples;

  @override
  Stream<TrafficSample> traffic() => Stream.fromIterable(samples);
}

class _LiveDiagnostics extends CoreDiagnostics {
  _LiveDiagnostics() : super(port: 1, secret: 'test');
  final streams = <StreamController<TrafficSample>>[];

  @override
  Stream<TrafficSample> traffic() {
    final stream = StreamController<TrafficSample>();
    streams.add(stream);
    return stream.stream;
  }
}
