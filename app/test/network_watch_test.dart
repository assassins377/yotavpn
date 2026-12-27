import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:yotavpn/core/network_watch.dart';

void main() {
  testWidgets('resume replaces a stalled sample and signals exactly once after sleep', (tester) async {
    final old = Completer<String>();
    var now = DateTime.utc(2026);
    var reads = 0;
    var changes = 0;
    var unchanged = 0;
    final watch = NetworkWatch(
      () => changes++,
      clock: () => now,
      read: () async {
        if (++reads == 2) return old.future;
        return 'wifi';
      },
    );
    watch.setEnabled(true);
    await tester.pump();
    final pending = watch.sample();
    now = now.add(const Duration(hours: 8));
    await watch.resume(() => unchanged++);
    await pending;
    old.complete('obsolete');
    await tester.pump();
    expect(changes, 1);
    expect(unchanged, 0);
    await watch.resume(() => unchanged++);
    expect(changes, 1);
    expect(unchanged, 1);
    watch.setEnabled(false);
  });

  testWidgets('the periodic tick racing resume cannot consume the sleep gap', (tester) async {
    final pending = Completer<String>();
    var now = DateTime.utc(2026);
    var reads = 0;
    var events = 0;
    final watch = NetworkWatch(
      () => events++,
      clock: () => now,
      read: () async {
        if (++reads == 2) return pending.future;
        return 'wifi';
      },
    );
    watch.setEnabled(true);
    await tester.pump();
    now = now.add(const Duration(hours: 1));
    await tester.pump(const Duration(seconds: 5));
    expect(reads, 2);
    await watch.resume(() => fail('sleep gap lost'));
    pending.complete('obsolete');
    await tester.pump();
    expect(events, 1);
    watch.setEnabled(false);
  });

  testWidgets('resume ignores disconnection and skips probes with no interfaces', (tester) async {
    final pending = Completer<String>();
    var reads = 0;
    var events = 0;
    final watch = NetworkWatch(
      () => events++,
      read: () async {
        if (++reads == 1) return 'wifi';
        if (reads == 2) return '';
        return pending.future;
      },
    );
    watch.setEnabled(true);
    await tester.pump();
    await watch.resume(() => events++);
    final resume = watch.resume(() => events++);
    watch.setEnabled(false);
    pending.complete('mobile');
    await resume;
    expect(events, 0);
  });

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
