import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:yotavpn/platform/system_proxy.dart';

class _KConfig {
  final values = <String, String>{
    'ProxyType': '2',
    'Proxy Config Script': 'https://example.com/proxy.pac',
    'httpProxy': 'http://corporate.example 3128',
    'httpsProxy': '',
    'ReversedException': 'true',
    'NoProxyFor': 'example.org,localhost',
    'OtherSetting': 'keep',
  };
  final versions = {5, 6};
  final writes = <String>[];
  int signals = 0;
  String? ignoreWrite;
  bool failNotify = false;

  Future<CommandResult> run(String program, List<String> args) async {
    const success = CommandResult(0, '', '');
    if (program == 'dbus-send') {
      expect(
        args,
        containsAllInOrder(['/KIO/Scheduler', 'org.kde.KIO.Scheduler.reparseSlaveConfiguration', 'string:']),
      );
      signals++;
      return failNotify ? const CommandResult(1, '', 'no bus') : success;
    }
    if (!versions.contains(int.parse(program[program.length - 1]))) {
      throw ProcessException(program, args, 'not found', 2);
    }
    if (args.first == '--help') return success;
    expect(args.take(5), ['--file', 'kioslaverc', '--group', 'Proxy Settings', '--key']);
    final key = args[5];
    if (program.startsWith('kreadconfig')) {
      expect(args[6], '--default');
      return CommandResult(0, '${values[key] ?? args.last}\n', '');
    }
    expect(program, startsWith('kwriteconfig'));
    writes.add('$program $key');
    if (ignoreWrite == key) return success;
    if (args.last == '--delete') {
      values.remove(key);
    } else {
      expect(args[6], '--');
      values[key] = args.last;
    }
    return success;
  }
}

void main() {
  setUp(() => SharedPreferences.setMockInitialValues({}));

  test('selects KDE from the desktop list or session, with GNOME taking precedence over stale hints', () {
    for (final env in [
      {'XDG_CURRENT_DESKTOP': 'KDE'},
      {'XDG_CURRENT_DESKTOP': 'other:KDE'},
      {'XDG_SESSION_DESKTOP': 'plasma'},
      {'DESKTOP_SESSION': 'plasmawayland'},
      {'KDE_FULL_SESSION': 'true'},
      {'KDE_SESSION_VERSION': '6'},
    ]) {
      expect(SystemProxy.forLinux(env), isA<KdeSystemProxy>());
    }
    expect(
      SystemProxy.forLinux({'XDG_CURRENT_DESKTOP': 'ubuntu:GNOME', 'KDE_FULL_SESSION': 'true'}),
      isA<GnomeSystemProxy>(),
    );
    expect(SystemProxy.forLinux({}), isA<GnomeSystemProxy>());
  });

  test('enables manual KDE proxies and restores PAC mode, empty values and absent keys', () async {
    final config = _KConfig();
    final before = Map.of(config.values);
    final proxy = KdeSystemProxy(run: config.run);
    await proxy.enable('127.0.0.1', 3174);
    expect(config.writes.last, 'kwriteconfig6 ProxyType');
    expect(config.values['ProxyType'], '1');
    expect(config.values['httpProxy'], 'http://127.0.0.1 3174');
    expect(config.values['httpsProxy'], 'http://127.0.0.1 3174');
    expect(config.values['socksProxy'], 'socks://127.0.0.1 3174');
    expect(config.values['ReversedException'], 'false');
    expect(config.values['NoProxyFor']!.split(','), containsAll(['localhost', '::1', '172.16.0.0/12']));
    expect(config.values['Proxy Config Script'], before['Proxy Config Script']);
    await proxy.enable('127.0.0.1', 3175);
    await proxy.disable();
    expect(config.values, before);
    expect(config.signals, 3);
    expect(await ProxySnapshotStorage.load('kde'), isNull);
  });

  test('falls back to the installed KConfig pair and fails clearly if both are missing', () async {
    final config = _KConfig();
    config.versions.remove(6);
    final proxy = KdeSystemProxy(run: config.run);
    await proxy.enable('127.0.0.1', 2080);
    expect(config.writes.first, 'kwriteconfig5 httpProxy');
    await proxy.disable();
    config.versions.clear();
    await expectLater(
      KdeSystemProxy(run: config.run).enable('127.0.0.1', 2080),
      throwsA(isA<StateError>().having((e) => e.message, 'message', contains('kwriteconfig'))),
    );
    expect(await ProxySnapshotStorage.load('kde'), isNull);
  });

  test('detects a silently ignored KConfig write and rolls back earlier keys', () async {
    final config = _KConfig()..ignoreWrite = 'socksProxy';
    final before = Map.of(config.values);
    await expectLater(KdeSystemProxy(run: config.run).enable('127.0.0.1', 2080), throwsStateError);
    expect(config.values, before);
    expect(await ProxySnapshotStorage.load('kde'), isNull);
  });

  test('a failed restore is retried with the original settings after restart', () async {
    final config = _KConfig();
    final before = Map.of(config.values);
    final proxy = KdeSystemProxy(run: config.run, preferPlasma5: true);
    await proxy.enable('127.0.0.1', 2080);
    expect(config.writes.first, 'kwriteconfig5 httpProxy');
    config.ignoreWrite = 'httpProxy';
    await expectLater(proxy.disable(), throwsStateError);
    expect(config.values['ProxyType'], before['ProxyType']);
    expect((await ProxySnapshotStorage.load('kde'))!.values['httpProxy'], before['httpProxy']);
    config.ignoreWrite = null;
    expect(await KdeSystemProxy(run: config.run).recoverStale(), isTrue);
    expect(config.values, before);
  });

  test('failed notification keeps backup for retry without losing a GNOME snapshot', () async {
    final config = _KConfig();
    final before = Map.of(config.values);
    await ProxySnapshotStorage.save('gnome', {'mode': 'none'});
    final proxy = KdeSystemProxy(run: config.run);
    await proxy.enable('127.0.0.1', 2080);
    config.failNotify = true;
    await expectLater(proxy.disable(), throwsStateError);
    expect(await ProxySnapshotStorage.load('kde'), isNotNull);
    config.failNotify = false;
    await proxy.disable();
    expect(config.values, before);
    expect(await ProxySnapshotStorage.load('kde'), isNull);
    expect((await ProxySnapshotStorage.load('gnome'))!.values['mode'], 'none');
  });

  test('protects another live session and recovers after a crash', () async {
    final config = _KConfig();
    final before = Map.of(config.values);
    await KdeSystemProxy(run: config.run, currentPid: 12).enable('127.0.0.1', 2080);
    var alive = true;
    final second = KdeSystemProxy(run: config.run, currentPid: 34, isPidAlive: (pid) => pid == 12 && alive);
    expect(await second.recoverStale(), isFalse);
    await expectLater(second.enable('127.0.0.1', 2081), throwsStateError);
    expect((await ProxySnapshotStorage.load('kde'))!.pid, 12);
    alive = false;
    expect(await second.recoverStale(), isTrue);
    expect(config.values, before);
    expect(await second.recoverStale(), isFalse);
  });

  if (Platform.isLinux && Platform.environment['YOTAVPN_TEST_KCONFIG'] == '1') {
    test('KConfig and D-Bus round trip in an isolated Plasma configuration', () async {
      final dir = await Directory.systemTemp.createTemp('yotavpn-kde-');
      addTearDown(() => dir.delete(recursive: true));
      final file = File('${dir.path}/kioslaverc');
      await file.writeAsString(
        '[Proxy Settings]\nProxyType=2\nProxy Config Script=https://example.com/test.pac\n'
        'httpProxy=http://corp.example 3128\nhttpsProxy=\n\n[Other]\nKey=keep\n',
      );
      Future<CommandResult> run(String program, List<String> args) async {
        final result = await Process.run(
          program,
          args,
          environment: {'XDG_CONFIG_HOME': dir.path, 'XDG_CONFIG_DIRS': dir.path},
        );
        return CommandResult(result.exitCode, result.stdout as String, result.stderr as String);
      }

      final proxy = KdeSystemProxy(run: run);
      await proxy.enable('127.0.0.1', 2080);
      final active = await file.readAsLines();
      expect(
        active,
        containsAll([
          'ProxyType=1',
          'httpProxy=http://127.0.0.1 2080',
          'httpsProxy=http://127.0.0.1 2080',
          'socksProxy=socks://127.0.0.1 2080',
        ]),
      );
      await proxy.disable();
      final restored = await file.readAsLines();
      expect(
        restored,
        containsAll([
          'ProxyType=2',
          'Proxy Config Script=https://example.com/test.pac',
          'httpProxy=http://corp.example 3128',
          'httpsProxy=',
          'Key=keep',
        ]),
      );
      expect(restored.any((line) => line.startsWith('socksProxy=')), isFalse);
    });
  }
}
