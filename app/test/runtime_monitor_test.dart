import 'dart:async';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:yotavpn/core/core_service.dart';
import 'package:yotavpn/core/daemon_core_service.dart';
import 'package:yotavpn/core/daemon_transport.dart';
import 'package:yotavpn/core/process_usage.dart';
import 'package:yotavpn/core/runtime_monitor.dart';
import 'package:yotavpn/ui/app_theme.dart';
import 'package:yotavpn/ui/performance_screen.dart';

const net = (tun: true, delayMs: 42, down: 1024, up: 22);
ProcessCounters counters(int cpu, [int generation = 1]) =>
    (cpuUs: cpu, rssBytes: 4194304, generation: generation);

void main() {
  final binary = Platform.environment['YOTAVPN_TEST_DAEMON'];
  if (Platform.isLinux && binary != null) {
    test(
      'real yotavpnd reports separately over a private Unix socket',
      () async {
        final dir = await Directory.systemTemp.createTemp('usage-');
        addTearDown(() => dir.delete(recursive: true));
        final socket = '${dir.path}/yotavpn/control.sock';
        final process = await Process.start(
          binary,
          ['run', '--socket', socket],
          environment: {
            'XDG_RUNTIME_DIR': dir.path,
            'XDG_STATE_HOME': dir.path,
            'HOME': dir.path,
          },
        );
        addTearDown(() async {
          process.kill();
          expect(await process.exitCode.timeout(const Duration(seconds: 5)), 0);
        });
        final core = DaemonCoreService(
          transport: UnixSocketTransport(path: socket),
        );
        addTearDown(core.dispose);
        for (var i = 0; i < 80 && await core.observe() == null; i++) {
          await Future<void>.delayed(const Duration(milliseconds: 50));
        }
        await core.start(
          '{"outbounds":[{"type":"direct","tag":"private-profile"}]}',
        );
        expect(core.currentStatus, CoreStatus.running);
        final monitor = RuntimeMonitor(
          location: () => coreLocation(core),
          readCore: () => coreCounters(core),
          connection: () => (tun: false, delayMs: null, down: null, up: null),
        );
        addTearDown(monitor.dispose);
        final done = Completer<void>();
        monitor.addListener(() {
          if (monitor.samples.length == 2 && !done.isCompleted) done.complete();
        });
        monitor.firstFrame(Duration.zero);
        monitor.setStatus(core.currentStatus);
        await done.future.timeout(const Duration(seconds: 8));
        final sample = monitor.latest!;
        expect(sample.location, CoreLocation.daemon);
        expect(sample.app.cpu, isNotNull);
        expect(sample.core.cpu, isNotNull);
        expect(sample.core.bytes, greaterThan(0));
        expect(monitor.report(), isNot(contains('private-profile')));
        expect(monitor.report(), isNot(contains(dir.path)));
        expect(core.currentStatus, CoreStatus.running);
        await core.stop();
      },
    );
  }

  testWidgets(
    'window transitions never count as a full hidden or visible interval',
    (tester) async {
      var seconds = 0;
      var cpu = 0;
      final monitor = RuntimeMonitor(
        location: () => CoreLocation.shared,
        connection: () => net,
        elapsed: () => Duration(seconds: seconds),
        readApp: () => counters(cpu),
        readCore: () async => fail('no separate process'),
      );
      addTearDown(monitor.dispose);
      monitor.firstFrame(Duration.zero);
      monitor.setStatus(CoreStatus.running);
      await tester.pump(Duration.zero);
      Future<void> step(int span, int percent) async {
        seconds += span;
        cpu += span * percent * 10000;
        await tester.pump(Duration(seconds: span));
      }

      await step(2, 20);
      monitor.setWindowVisible(false);
      await step(10, 80);
      monitor.setWindowVisible(false);
      await step(10, 1);
      monitor.setWindowVisible(true);
      monitor.setWindowVisible(false);
      await step(10, 40);
      monitor.setWindowVisible(true);
      await step(10, 60);
      await step(10, 10);
      final report = monitor.report();
      expect(
        report,
        contains('замеров 3 · Окно видно\nОбщий процесс · CPU % 11.67 / 20.00'),
      );
      expect(
        report,
        contains('замеров 1 · Окно скрыто\nОбщий процесс · CPU % 1.00 / 1.00'),
      );
      expect(
        report,
        contains(
          'замеров 3 · Смена видимости\nОбщий процесс · CPU % 60.00 / 80.00',
        ),
      );
      expect(monitor.sampleCount, 7);
    },
  );

  testWidgets(
    'visibility changing while a daemon responds spans two readings',
    (tester) async {
      final pending = Completer<ProcessCounters?>();
      var reads = 0;
      final monitor = RuntimeMonitor(
        location: () => CoreLocation.daemon,
        connection: () => net,
        readApp: () => counters(1),
        readCore: () async => ++reads == 2 ? pending.future : counters(1),
      );
      addTearDown(monitor.dispose);
      monitor.firstFrame(Duration.zero);
      monitor.setStatus(CoreStatus.running);
      await tester.pump(Duration.zero);
      await tester.pump(const Duration(seconds: 2));
      monitor.setWindowVisible(false);
      pending.complete(counters(1));
      await tester.pump(Duration.zero);
      await tester.pump(const Duration(seconds: 20));
      expect(monitor.samples.map((s) => s.window), [
        WindowPeriod.visible,
        WindowPeriod.mixed,
        WindowPeriod.mixed,
        WindowPeriod.hidden,
      ]);
    },
  );

  test('reads real process time and current RSS', () async {
    final first = currentCounters();
    expect(first.cpuUs, isNotNull);
    expect(first.rssBytes, greaterThan(0));
    if (Platform.isLinux) {
      final child = await linuxTunCounters(pid);
      expect(child?.cpuUs, isNotNull);
      expect(child?.rssBytes, greaterThan(0));
      expect(await linuxTunCounters(-1), isNull);
    }
    expect(currentCounters().cpuUs, greaterThanOrEqualTo(first.cpuUs!));
  });

  testWidgets('measures separate CPU, handles restarts and stops when idle', (
    tester,
  ) async {
    var seconds = 0;
    var generation = 9;
    final monitor = RuntimeMonitor(
      location: () => CoreLocation.daemon,
      readApp: () => counters(seconds * 1500000),
      readCore: () async => counters(seconds * 125000, generation),
      elapsed: () => Duration(seconds: seconds),
      connection: () => net,
    );
    addTearDown(monitor.dispose);
    monitor.firstFrame(const Duration(milliseconds: 742));
    await tester.pump(const Duration(seconds: 12));
    expect(monitor.samples, isEmpty);
    monitor.setStatus(CoreStatus.running);
    await tester.pump(Duration.zero);
    expect(monitor.latest!.app.cpu, isNull);
    expect(monitor.latest!.core.cpu, isNull);
    seconds = 2;
    await tester.pump(const Duration(seconds: 2));
    expect(monitor.latest!.app.cpu, 150);
    expect(monitor.latest!.core.cpu, 12.5);
    expect(monitor.report(), contains('Приложение · CPU % 150.00 / 150.00'));
    expect(monitor.report(), contains('Ядро · CPU % 12.50 / 12.50'));
    expect(monitor.latest!.network, net);
    expect(monitor.report(), contains('742'));
    expect(
      monitor.report(),
      contains('150.00 | 4.0 | 12.50 | 4.0 | TUN | 42 | 1024 | 22'),
    );
    seconds += 10;
    generation++;
    await tester.pump(const Duration(seconds: 10));
    expect(monitor.latest!.core.cpu, isNull);
    expect(monitor.latest!.app.cpu, 150);
    monitor.setStatus(CoreStatus.stopped);
    await tester.pump(const Duration(minutes: 2));
    expect(monitor.samples, hasLength(3));
    monitor.setVisible(true);
    await tester.pump(Duration.zero);
    expect(monitor.latest!.network, isNull);
    expect(monitor.latest!.app.cpu, isNull);
    await tester.pump(const Duration(minutes: 15));
    expect(monitor.samples, hasLength(RuntimeMonitor.capacity));
    monitor.setVisible(false);
  });

  testWidgets(
    'summary weights CPU intervals, skips missing readings and splits modes',
    (tester) async {
      var seconds = 0;
      var tun = false;
      final monitor = RuntimeMonitor(
        location: () => tun ? CoreLocation.daemon : CoreLocation.shared,
        connection: () => (
          tun: tun,
          delayMs: seconds == 0 ? null : 30,
          down: seconds == 12 ? 200 : 0,
          up: null,
        ),
        elapsed: () => Duration(seconds: seconds),
        readApp: () => (
          cpuUs: seconds == 0 ? 0 : 1200000,
          rssBytes: seconds == 2 ? null : (seconds == 0 ? 2 : 6) * 1048576,
          generation: 1,
        ),
        readCore: () async => null,
      );
      monitor.firstFrame(Duration.zero);
      monitor.setStatus(CoreStatus.running);
      await tester.pump(Duration.zero);
      seconds = 2;
      await tester.pump(const Duration(seconds: 2));
      seconds = 12;
      await tester.pump(const Duration(seconds: 10));
      final summary = monitor.report();
      expect(summary, contains('Прокси · shared · замеров 3'));
      expect(
        summary,
        contains('Общий процесс · CPU % 10.00 / 60.00 · RAM МиБ 4.0 / 6.0'),
      );
      expect(
        summary,
        contains(
          'Пинг мс 30.0 / 30.0 · приём Б/с 66.7 / 200.0 · передача Б/с —',
        ),
      );
      expect(summary, isNot(contains('Ядро ·')));
      monitor.setStatus(CoreStatus.stopped);
      tun = true;
      monitor.setStatus(CoreStatus.running);
      seconds = 13;
      await tester.pump(Duration.zero);
      expect(monitor.report(), contains('TUN · daemon · замеров 1'));
      expect(monitor.report(), contains('Ядро · CPU % — · RAM МиБ —'));
      seconds = 15;
      await tester.pump(const Duration(seconds: 2));
      for (var i = 0; i < 60; i++) {
        seconds += 10;
        await tester.pump(const Duration(seconds: 10));
      }
      expect(monitor.report(), contains('TUN · daemon · замеров 60'));
      expect(monitor.report(), isNot(contains('Прокси ·')));
      expect(monitor.report(), isNot(contains('60.00 · RAM')));
      monitor.dispose();
    },
  );

  testWidgets(
    'hidden monitor sleeps without VPN but retains 60 running points for an hour',
    (tester) async {
      var reads = 0;
      var updates = 0;
      final monitor = RuntimeMonitor(
        location: () => CoreLocation.shared,
        connection: () => net,
        readApp: () => counters(++reads),
        readCore: () async => fail('no separate process'),
      );
      monitor.firstFrame(Duration.zero);
      monitor.setVisible(true);
      monitor.setWindowVisible(false);
      monitor.addListener(() => updates++);
      await tester.pump(const Duration(hours: 1));
      expect(reads, 0);
      monitor.setStatus(CoreStatus.running);
      await tester.pump(const Duration(hours: 1));
      expect(reads, 361);
      expect(monitor.sampleCount, 60);
      expect(updates, 0);
      monitor.setWindowVisible(true);
      monitor.setWindowVisible(true);
      expect(updates, 1);
      await tester.pump(const Duration(seconds: 10));
      expect(reads, 362);
      monitor.setWindowVisible(false);
      monitor.setStatus(CoreStatus.stopped);
      await tester.pump(const Duration(minutes: 5));
      expect(reads, 362);
      monitor.setWindowVisible(true);
      await tester.pump(Duration.zero);
      expect(reads, 363);
      monitor.dispose();
      await tester.pump(const Duration(minutes: 1));
      expect(reads, 363);
    },
  );

  testWidgets('late reads cannot cross sessions or update after dispose', (
    tester,
  ) async {
    final pending = Completer<ProcessCounters?>();
    final monitor = RuntimeMonitor(
      location: () => CoreLocation.daemon,
      connection: () => net,
      readApp: () => counters(10),
      readCore: () => pending.future,
    );
    monitor.firstFrame(Duration.zero);
    monitor.setStatus(CoreStatus.running);
    await tester.pump(Duration.zero);
    monitor.setStatus(CoreStatus.stopped);
    pending.complete(counters(1));
    await tester.pump(Duration.zero);
    expect(monitor.samples, isEmpty);
    monitor.dispose();
    await tester.pump(const Duration(minutes: 1));
  });

  testWidgets(
    'compact screen previews and copies the same allowlisted report',
    (tester) async {
      tester.view.physicalSize = const Size(340, 580);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      String? copied;
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        SystemChannels.platform,
        (call) async {
          if (call.method == 'Clipboard.setData') {
            copied = call.arguments['text'] as String;
          }
          return null;
        },
      );
      final monitor = RuntimeMonitor(
        location: () => CoreLocation.shared,
        connection: () => net,
        readCore: () async => fail('no separate process'),
        readApp: () => counters(456, 7654321),
      );
      addTearDown(monitor.dispose);
      monitor.firstFrame(const Duration(milliseconds: 330));
      monitor.initialLoadFinished(failed: false);
      await tester.pumpWidget(
        MaterialApp(
          theme: buildTheme(Brightness.light),
          home: Scaffold(body: PerformanceScreen(monitor: monitor)),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.textContaining('Профили и настройки:'), findsOneWidget);
      expect(find.textContaining('в одном процессе'), findsOneWidget);
      expect(find.text('RAM: 4.0 МиБ'), findsOneWidget);
      final show = find.text('Посмотреть отчёт');
      await tester.scrollUntilVisible(show, 175);
      await tester.pumpAndSettle();
      await tester.tap(show);
      await tester.pumpAndSettle();
      final preview = tester
          .widget<SelectableText>(find.byType(SelectableText))
          .data!;
      expect(preview, isNot(contains('7654321')));
      expect(preview, contains('shared'));
      expect(copied, isNull);
      await tester.pump(const Duration(seconds: 10));
      await tester.tap(find.text('Скопировать'));
      await tester.pumpAndSettle();
      expect(copied, preview);
      await tester.pumpWidget(const SizedBox());
    },
  );
}
