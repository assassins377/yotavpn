import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:yotavpn/core/core_diagnostics.dart';
import 'package:yotavpn/core/core_service.dart';
import 'package:yotavpn/core/fake_core_service.dart';
import 'package:yotavpn/core/performance_log.dart';
import 'package:yotavpn/core/work_log.dart';
import 'package:yotavpn/platform/system_proxy.dart';
import 'package:yotavpn/profiles/profile_store.dart';
import 'package:yotavpn/profiles/secret_store.dart';
import 'package:yotavpn/ui/app_state.dart';
import 'package:yotavpn/ui/app_theme.dart';
import 'package:yotavpn/ui/logs_screen.dart';
import 'package:yotavpn/ui/logs_controller.dart';

import 'support.dart';

void main() {
  test('redacts passwords, uuid and bearer tokens', () {
    expect(redactLog('password=secret-value'), 'password=***');
    expect(redactLog('uuid: abcdef'), 'uuid: ***');
    expect(redactLog('obfs-password=hide-me'), 'obfs-password=***');
    expect(
      redactLog('Authorization Bearer tok.en'),
      'Authorization Bearer ***',
    );
    expect(redactLog('dial example.com:443'), 'dial example.com:443');
  });

  test('linux log directory follows XDG_STATE_HOME', () {
    final dir = workLogDirectory(
      operatingSystem: 'linux',
      environment: {'XDG_STATE_HOME': '/tmp/state', 'HOME': '/home/slack'},
    );
    expect(dir?.path, '/tmp/state/yotavpn');
    final fallback = workLogDirectory(
      operatingSystem: 'linux',
      environment: {'HOME': '/home/slack'},
    );
    expect(fallback?.path, '/home/slack/.local/state/yotavpn');
    final windows = workLogDirectory(
      operatingSystem: 'windows',
      environment: {'LOCALAPPDATA': r'C:\Users\slack\AppData\Local'},
    );
    expect(windows?.path, r'C:\Users\slack\AppData\Local\YotaVPN');
  });

  test('YOTAVPN_LOG_DIR overrides the platform directory', () {
    final dir = defaultWorkLogDirectory({
      'YOTAVPN_LOG_DIR': '/var/log/yotavpn',
    });
    expect(dir?.path, '/var/log/yotavpn');
  });

  test('work log rotates and hides a secret', () async {
    final dir = await Directory.systemTemp.createTemp('yotavpn-log');
    addTearDown(() => dir.delete(recursive: true));
    final log = await WorkLog.open(dir, maxBytes: 80);
    final logs = LogsController(isDisposed: () => false, workLog: log);
    logs.add(CoreLogLine('info', 'password=secret-value'));
    for (var i = 0; i < 8; i++) {
      logs.add(CoreLogLine('info', 'line $i ${'x' * 20}'));
    }
    final text = File(log.workPath).readAsStringSync();
    expect(text, isNot(contains('secret-value')));
    expect(File('${log.workPath}.1').existsSync(), isTrue);
  });

  test('performance log records status duration and delay', () async {
    final dir = await Directory.systemTemp.createTemp('yotavpn-perf');
    addTearDown(() => dir.delete(recursive: true));
    final log = await WorkLog.open(dir);
    var now = DateTime(2026, 12, 17, 12);
    final perf = PerformanceLog(log, clock: () => now);
    addTearDown(perf.dispose);
    var refreshes = 0;
    perf.addListener(() => refreshes++);
    perf.setWindowVisible(false);
    perf.prime(CoreStatus.stopped);
    now = now.add(const Duration(milliseconds: 840));
    perf.noteStatus(CoreStatus.running);
    perf.noteDelay(37);
    perf.followStream(
      Stream<TrafficSample>.value((upload: 1000, download: 2000)),
    );
    await Future<void>.delayed(Duration.zero);
    perf.followStream(
      Stream<TrafficSample>.value((upload: 3000, download: 4000)),
    );
    await Future<void>.delayed(Duration.zero);
    final text = File(log.performancePath).readAsStringSync();
    expect(text, contains('status from=stopped to=running ms=840'));
    expect(text, contains('delay ms=37'));
    expect(text, contains('traffic down=2000 up=1000'));
    expect('traffic'.allMatches(text), hasLength(1));
    expect(refreshes, 0);
    perf.setWindowVisible(true);
    expect(refreshes, 1);
    expect(perf.summary, contains('задержка 37 мс'));
    expect(perf.summary, contains('приём 32 Кбит/с'));
  });

  test('app state writes a load error into the work log', () async {
    SharedPreferences.setMockInitialValues({});
    final dir = await Directory.systemTemp.createTemp('yotavpn-app-log');
    addTearDown(() => dir.delete(recursive: true));
    final log = await WorkLog.open(dir);
    final state = AppState(
      core: FakeCoreService(delay: Duration.zero),
      store: FlakyProfileStore(secrets: MemorySecretStore())
        ..failSettings = true,
      workLog: log,
    );
    addTearDown(state.dispose);
    await state.load();
    expect(
      File(log.workPath).readAsStringSync(),
      contains('Не удалось загрузить настройки'),
    );
    expect(state.performanceSummary, 'Замеров производительности пока нет');
    expect(state.workLogPath, log.workPath);
  });

  testWidgets('logs screen shows the journal files', (tester) async {
    SharedPreferences.setMockInitialValues({});
    final opened = await tester.runAsync(() async {
      final dir = await Directory.systemTemp.createTemp('yotavpn-ui-log');
      final log = await WorkLog.open(dir);
      return (directory: dir, log: log);
    });
    final directory = opened!.directory;
    final log = opened.log;
    addTearDown(() => tester.runAsync(() => directory.delete(recursive: true)));
    final state = AppState(
      core: FakeCoreService(delay: Duration.zero),
      store: ProfileStore(secrets: MemorySecretStore()),
      systemProxy: NoopSystemProxy(),
      workLog: log,
    );
    addTearDown(state.dispose);
    await tester.pumpWidget(
      MaterialApp(
        theme: buildTheme(Brightness.light),
        home: LogsScreen(state: state),
      ),
    );
    await tester.pump();
    expect(find.textContaining(log.workPath), findsOneWidget);
    expect(find.textContaining(log.performancePath), findsOneWidget);
    expect(find.text('Замеров производительности пока нет'), findsOneWidget);
    expect(find.text('Логов пока нет'), findsOneWidget);
  });
}
