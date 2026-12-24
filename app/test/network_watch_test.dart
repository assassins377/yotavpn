import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:yotavpn/core/network_watch.dart';

void main() {
  testWidgets('disable releases a stalled sample and cancels its deadline', (
    tester,
  ) async {
    final stuck = Completer<String>();
    final watch = NetworkWatch(
      () => fail('late change'),
      read: () => stuck.future,
    );
    watch.setEnabled(true);
    watch.setEnabled(false);
    await tester.pump();
    expect(stuck.isCompleted, isFalse);
  });

  testWidgets('a stalled pre-sleep read cannot mask the new network', (
    tester,
  ) async {
    final old = Completer<String>();
    var reads = 0;
    var events = 0;
    final watch = NetworkWatch(
      () => events++,
      read: () async {
        if (++reads == 1) return 'wifi';
        if (reads == 2) return old.future;
        return 'mobile';
      },
    );
    watch.setEnabled(true);
    await tester.pump();
    unawaited(watch.sample());
    await tester.pump(const Duration(seconds: 4));
    expect(events, 0);
    await tester.pump(const Duration(seconds: 1));
    expect(events, 1);
    old.complete('wifi');
    await tester.pump();
    await watch.sample();
    expect(events, 1);
    watch.setEnabled(false);
  });

  testWidgets('network change, offline return and sleep gap each signal once', (
    tester,
  ) async {
    var now = DateTime.utc(2026);
    var addr = 'wifi';
    var events = 0;
    final watch = NetworkWatch(
      () => events++,
      read: () async => addr,
      clock: () => now,
    );
    watch.setEnabled(true);
    await tester.pump();
    await watch.sample();
    expect(events, 0);
    addr = '';
    await watch.sample();
    expect(events, 0);
    addr = 'wifi';
    await watch.sample();
    expect(events, 1);
    addr = 'mobile';
    await tester.pump(const Duration(seconds: 5));
    expect(events, 2);
    now = now.add(const Duration(hours: 1));
    await watch.sample();
    await watch.sample();
    expect(events, 3);
    watch.setEnabled(false);
    addr = 'wifi';
    await tester.pump(const Duration(minutes: 1));
    expect(events, 3);
  });

  testWidgets(
    'enumeration errors and late samples after disconnect are ignored',
    (tester) async {
      final pending = Completer<String>();
      var reads = 0;
      var events = 0;
      final watch = NetworkWatch(
        () => events++,
        read: () async {
          if (++reads == 1) return 'wifi';
          if (reads == 2) throw UnsupportedError('unavailable');
          return pending.future;
        },
      );
      watch.setEnabled(true);
      await tester.pump();
      await watch.sample();
      unawaited(watch.sample());
      await watch.sample();
      expect(reads, 3);
      watch.setEnabled(false);
      pending.complete('mobile');
      await tester.pump();
      expect(events, 0);
    },
  );
}
