import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:yotavpn/config/app_settings.dart';
import 'package:yotavpn/core/core_service.dart';
import 'package:yotavpn/core/fake_core_service.dart';
import 'package:yotavpn/platform/system_proxy.dart';
import 'package:yotavpn/profiles/profile_store.dart';
import 'package:yotavpn/profiles/secret_store.dart';
import 'package:yotavpn/ui/app_state.dart';

const _winKey = r'HKCU\Software\Microsoft\Windows\CurrentVersion\Internet Settings';

/// In-memory HKCU\...\Internet Settings driven through reg.exe-like commands.
class FakeRegistry {
  final Map<String, RegValue> values = {};
  int notifyCount = 0;

  /// Fail the n-th `reg add` (1-based) with a non-zero exit code.
  int? failAddNumber;
  int _adds = 0;

  String _out(String name, RegValue v) => '\r\n$_winKey\r\n    $name    ${v.type}    ${v.data}\r\n\r\n';

  Future<CommandResult> run(String exe, List<String> args) async {
    expect(exe, 'reg');
    final cmd = args[0];
    final vi = args.indexOf('/v');
    final name = args[vi + 1];
    switch (cmd) {
      case 'query':
        if (vi < 0) {
          final header = _winKey.replaceFirst('HKCU', 'HKEY_CURRENT_USER');
          final rows = values.entries.map((e) => '    ${e.key}    ${e.value.type}    ${e.value.data}');
          return CommandResult(0, '\r\n$header\r\n${rows.join("\r\n")}\r\n', '');
        }
        final v = values[name];
        if (v == null) {
          return const CommandResult(
            1,
            '',
            'ERROR: The system was unable to find the specified registry key or value.',
          );
        }
        return CommandResult(0, _out(name, v), '');
      case 'add':
        _adds++;
        if (failAddNumber == _adds) {
          return const CommandResult(1, '', 'ERROR: Access is denied.');
        }
        final type = args[args.indexOf('/t') + 1];
        final data = args[args.indexOf('/d') + 1];
        values[name] = RegValue(type, type == 'REG_DWORD' ? '0x${int.parse(data).toRadixString(16)}' : data);
        return const CommandResult(0, 'The operation completed successfully.', '');
      case 'delete':
        values.remove(name);
        return const CommandResult(0, '', '');
    }
    throw StateError('unexpected reg $cmd');
  }

  Map<String, String> dump() => {for (final e in values.entries) e.key: e.value.toString()};
}

/// In-memory gsettings.
class FakeGSettings {
  final Map<String, String> values = {};
  int? failSetNumber;
  int _sets = 0;

  Future<CommandResult> run(String exe, List<String> args) async {
    expect(exe, 'gsettings');
    final key = '${args[1]} ${args[2]}';
    if (args[0] == 'get') return CommandResult(0, '${values[key] ?? "''"}\n', '');
    if (args[0] == 'set') {
      _sets++;
      if (failSetNumber == _sets) {
        return const CommandResult(1, '', 'No such schema');
      }
      values[key] = args[3];
      return const CommandResult(0, '', '');
    }
    throw StateError('unexpected gsettings ${args[0]}');
  }
}

class _PortedCore extends FakeCoreService {
  _PortedCore() : super(delay: Duration.zero);

  @override
  int? get diagnosticsPort => currentStatus == CoreStatus.running ? 9 : null;
}

class _AlreadyRunningCore extends _PortedCore {
  @override
  Future<CoreStatus?> observe() async {
    setStatus(CoreStatus.running);
    return currentStatus;
  }
}

class _LostDuringStartup extends _AlreadyRunningCore {
  @override
  Future<CoreStatus?> observe() async {
    final observed = await super.observe();
    setStatus(CoreStatus.stopped);
    return observed;
  }
}

class ThrowingProxy implements SystemProxy {
  int disableCalls = 0;
  @override
  Future<void> enable(String host, int port) async => throw StateError('proxy boom');
  @override
  Future<void> disable() async => disableCalls++;
  @override
  Future<bool> recoverStale() async => false;
}

void main() {
  setUp(() => SharedPreferences.setMockInitialValues({}));

  group('Windows snapshot/restore', () {
    for (final failure in [
      const CommandResult(1, '', 'Отказано в доступе.'),
      const CommandResult(0, 'unexpected output', ''),
    ]) {
      test('unreadable ProxyServer (exit ${failure.exitCode}) prevents any writes', () async {
        final reg = FakeRegistry()..values['ProxyServer'] = const RegValue('REG_SZ', 'corp.example:8080');
        final before = reg.dump();
        final proxy = WindowsSystemProxy(
          notify: () => fail('unexpected WinINet change'),
          run: (exe, args) async {
            if (args.first == 'query' && args.last == 'ProxyServer') return failure;
            return reg.run(exe, args);
          },
        );
        await expectLater(proxy.enable('127.0.0.1', 2080), throwsStateError);
        await proxy.disable();
        expect(reg.dump(), before);
        expect(await ProxySnapshotStorage.load('windows'), isNull);
      });
    }

    test('a failed parent query cannot confirm absence during restore', () async {
      final reg = FakeRegistry();
      var failReads = false;
      final proxy = WindowsSystemProxy(
        notify: () {},
        run: (exe, args) async {
          if (failReads && args.first == 'query') return const CommandResult(1, '', 'Access denied');
          return reg.run(exe, args);
        },
      );
      await proxy.enable('127.0.0.1', 2080);
      failReads = true;
      await expectLater(proxy.disable(), throwsStateError);
      expect(await ProxySnapshotStorage.load('windows'), isNotNull);
      failReads = false;
      await proxy.disable();
      expect(reg.dump(), isEmpty);
      expect(await ProxySnapshotStorage.load('windows'), isNull);
    });

    test('pre-existing proxy is fully restored on disable', () async {
      final reg = FakeRegistry()
        ..values['ProxyEnable'] = const RegValue('REG_DWORD', '0x1')
        ..values['ProxyServer'] = const RegValue('REG_SZ', 'corp-proxy.example.com:8080')
        ..values['ProxyOverride'] = const RegValue('REG_SZ', '*.example.com;<local>');
      final before = reg.dump();
      final p = WindowsSystemProxy(run: reg.run, notify: () => reg.notifyCount++);
      await p.enable('127.0.0.1', 2080);
      expect(reg.values['ProxyServer']!.data, '127.0.0.1:2080');
      expect(reg.values['ProxyEnable']!.data, '0x1');
      expect(reg.notifyCount, 1);
      // A second enable before disable must not overwrite the snapshot.
      await p.enable('127.0.0.1', 2080);
      await p.disable();
      expect(reg.dump(), before);
      expect(p.hasSnapshot, isFalse);
      expect(reg.notifyCount, 3);
    });

    test('previously disabled proxy keeps its old server after restore', () async {
      final reg = FakeRegistry()
        ..values['ProxyEnable'] = const RegValue('REG_DWORD', '0x0')
        ..values['ProxyServer'] = const RegValue('REG_SZ', 'old.example.com:3128');
      final before = reg.dump();
      final p = WindowsSystemProxy(run: reg.run, notify: () {});
      await p.enable('127.0.0.1', 2080);
      await p.disable();
      expect(reg.dump(), before);
    });

    test('absent values (ProxyEnable=0, no server/override) are deleted again', () async {
      final reg = FakeRegistry()..values['ProxyEnable'] = const RegValue('REG_DWORD', '0x0');
      final before = reg.dump();
      final p = WindowsSystemProxy(run: reg.run, notify: () {});
      await p.enable('127.0.0.1', 2080);
      expect(reg.values.containsKey('ProxyServer'), isTrue);
      await p.disable();
      expect(reg.dump(), before);
      expect(reg.values.containsKey('ProxyServer'), isFalse);
      expect(reg.values.containsKey('ProxyOverride'), isFalse);
    });

    test('completely empty key: everything we created is removed', () async {
      final reg = FakeRegistry();
      final p = WindowsSystemProxy(run: reg.run, notify: () {});
      await p.enable('127.0.0.1', 2080);
      await p.disable();
      expect(reg.values, isEmpty);
    });

    test('partial failure inside enable rolls back to the snapshot', () async {
      final reg = FakeRegistry()
        ..values['ProxyEnable'] = const RegValue('REG_DWORD', '0x1')
        ..values['ProxyServer'] = const RegValue('REG_SZ', 'corp.example.com:8080')
        ..values['ProxyOverride'] = const RegValue('REG_SZ', '<local>');
      final before = reg.dump();
      reg.failAddNumber = 2; // ProxyOverride write fails after ProxyServer was written
      final p = WindowsSystemProxy(run: reg.run, notify: () {});
      await expectLater(p.enable('127.0.0.1', 2080), throwsA(anything));
      expect(reg.dump(), before);
      expect(p.hasSnapshot, isFalse);
    });

    test('disable without enable changes nothing', () async {
      final reg = FakeRegistry()..values['ProxyEnable'] = const RegValue('REG_DWORD', '0x1');
      final before = reg.dump();
      await WindowsSystemProxy(run: reg.run, notify: () {}).disable();
      expect(reg.dump(), before);
    });
  });

  group('Windows bypass list (ProxyOverride)', () {
    /// Approximates WinINet bypass matching: the list is ';'-separated, each
    /// entry may contain '*' (any run of characters) or '?' (one character),
    /// matching is case-insensitive and must cover the whole host.
    bool winInetBypassed(String list, String host) {
      for (final raw in list.split(';')) {
        final entry = raw.trim();
        if (entry.isEmpty || entry == '<local>') continue;
        final re = RegExp(
          '^${RegExp.escape(entry).replaceAll(r'\*', '.*').replaceAll(r'\?', '.')}\$',
          caseSensitive: false,
        );
        if (re.hasMatch(host)) return true;
      }
      return false;
    }

    test('enable writes a bypass list with 172.16.*-172.31.* listed explicitly', () async {
      final reg = FakeRegistry();
      final p = WindowsSystemProxy(run: reg.run, notify: () {});
      await p.enable('127.0.0.1', 2080);
      final written = reg.values['ProxyOverride']!.data;
      expect(written, WindowsSystemProxy.bypass);
      final entries = written.split(';');
      for (var i = 16; i <= 31; i++) {
        expect(entries, contains('172.$i.*'), reason: '172.$i.* must be bypassed');
      }
      expect(entries, isNot(contains('172.2*')));
      expect(entries, containsAll(['localhost', '127.*', '10.*', '192.168.*', '<local>']));
    });

    test('WinINet wildcards bypass the private 172.16/12 range only', () {
      const list = WindowsSystemProxy.bypass;
      for (final ip in ['172.16.0.1', '172.20.1.1', '172.29.255.1', '172.31.255.254']) {
        expect(winInetBypassed(list, ip), isTrue, reason: '$ip is private and must bypass');
      }
      for (final ip in ['172.15.0.1', '172.2.1.1', '172.200.1.1', '172.32.0.1']) {
        expect(winInetBypassed(list, ip), isFalse, reason: '$ip is public and must use the proxy');
      }
      // Other entries still behave as before.
      for (final ip in ['localhost', '127.0.0.1', '10.1.2.3', '192.168.1.1']) {
        expect(winInetBypassed(list, ip), isTrue);
      }
      expect(winInetBypassed(list, '8.8.8.8'), isFalse);
    });

    test('the old 172.2* pattern would have bypassed public 172.200.x/172.2.x', () {
      expect(winInetBypassed('172.2*', '172.200.1.1'), isTrue);
      expect(winInetBypassed('172.2*', '172.2.1.1'), isTrue);
    });
  });

  group('GNOME snapshot/restore', () {
    Map<String, String> manual() => {
      'org.gnome.system.proxy mode': "'manual'",
      'org.gnome.system.proxy ignore-hosts': "['localhost']",
      for (final s in ['http', 'https', 'socks']) ...{
        'org.gnome.system.proxy.$s host': "'corp.example.com'",
        'org.gnome.system.proxy.$s port': 'uint32 3128',
      },
    };

    test('missing or blank fields prevent every write and preserve the original snapshot', () async {
      final original = {for (final e in manual().entries) e.key.replaceFirst(' ', '|'): e.value};
      for (final field in original.keys) {
        for (final invalid in [null, '   ']) {
          final values = Map.of(original);
          if (invalid == null) {
            values.remove(field);
          } else {
            values[field] = invalid;
          }
          await ProxySnapshotStorage.save('gnome', values);
          final proxy = GnomeSystemProxy(run: (_, _) => fail('partial restore of $field'));
          await expectLater(proxy.recoverStale(), throwsStateError);
          expect(proxy.hasSnapshot, isFalse);
          expect((await ProxySnapshotStorage.load('gnome'))?.values, values);
        }
      }
    });

    test('a blank gsettings read aborts capture before the first write', () async {
      final proxy = GnomeSystemProxy(run: (_, args) async {
        expect(args.first, 'get');
        return const CommandResult(0, '\n', '');
      });
      await expectLater(proxy.enable('127.0.0.1', 2080), throwsStateError);
      expect(await ProxySnapshotStorage.load('gnome'), isNull);
    });

    test('pre-existing manual proxy is fully restored on disable', () async {
      final gs = FakeGSettings()..values.addAll(manual());
      final before = Map.of(gs.values);
      final p = GnomeSystemProxy(run: gs.run);
      await p.enable('127.0.0.1', 2080);
      expect(gs.values['org.gnome.system.proxy.http host'], '127.0.0.1');
      expect(gs.values['org.gnome.system.proxy mode'], 'manual');
      expect(gs.values['org.gnome.system.proxy ignore-hosts'], contains('172.16.0.0/12'));
      expect(gs.values['org.gnome.system.proxy ignore-hosts'], GnomeSystemProxy.ignoreHosts);
      await p.enable('127.0.0.1', 2080);
      await p.disable();
      expect(gs.values, before);
      expect(p.hasSnapshot, isFalse);
    });

    test('pre-existing none mode restores cleanly', () async {
      final gs = FakeGSettings()
        ..values.addAll(manual())
        ..values['org.gnome.system.proxy mode'] = "'none'";
      final before = Map.of(gs.values);
      final p = GnomeSystemProxy(run: gs.run);
      await p.enable('127.0.0.1', 2080);
      await p.disable();
      expect(gs.values, before);
    });

    test('partial failure inside enable rolls back', () async {
      final gs = FakeGSettings()..values.addAll(manual());
      final before = Map.of(gs.values);
      gs.failSetNumber = 4;
      final p = GnomeSystemProxy(run: gs.run);
      await expectLater(p.enable('127.0.0.1', 2080), throwsA(anything));
      expect(gs.values, before);
      expect(p.hasSnapshot, isFalse);
    });
  });

  group('snapshot retention and retry (finding 3)', () {
    RegValue d(String v) => RegValue('REG_DWORD', v);
    FakeRegistry corp() => FakeRegistry()
      ..values['ProxyEnable'] = d('0x1')
      ..values['ProxyServer'] = const RegValue('REG_SZ', 'corp.example.com:8080')
      ..values['ProxyOverride'] = const RegValue('REG_SZ', '<local>');

    test('Windows: failed restore keeps the snapshot (memory + persisted), retry restores and clears', () async {
      final reg = corp();
      final before = reg.dump();
      final p = WindowsSystemProxy(run: reg.run, notify: () {});
      await p.enable('127.0.0.1', 2080); // reg adds 1..3
      reg.failAddNumber = 4; // first restore write fails
      await expectLater(p.disable(), throwsA(anything));
      expect(p.hasSnapshot, isTrue);
      expect((await SharedPreferences.getInstance()).getString(ProxySnapshotStorage.key), isNotNull);
      expect(reg.dump(), isNot(before));
      await p.disable(); // retry
      expect(reg.dump(), before);
      expect(p.hasSnapshot, isFalse);
      expect((await SharedPreferences.getInstance()).getString(ProxySnapshotStorage.key), isNull);
    });

    test('Windows: a failing change notification also keeps the snapshot', () async {
      final reg = corp();
      var failNotify = false;
      final p = WindowsSystemProxy(
        run: reg.run,
        notify: () {
          if (failNotify) throw StateError('wininet');
        },
      );
      await p.enable('127.0.0.1', 2080);
      failNotify = true;
      await expectLater(p.disable(), throwsA(isA<StateError>()));
      expect(p.hasSnapshot, isTrue);
      failNotify = false;
      await p.disable();
      expect(p.hasSnapshot, isFalse);
    });

    test('Windows: enable after a failed restore reuses the original snapshot', () async {
      final reg = corp();
      final before = reg.dump();
      final p = WindowsSystemProxy(run: reg.run, notify: () {});
      await p.enable('127.0.0.1', 2080);
      reg.failAddNumber = 4;
      await expectLater(p.disable(), throwsA(anything));
      await p.enable('127.0.0.1', 2081); // must not snapshot our own proxy as "original"
      await p.disable();
      expect(reg.dump(), before);
    });

    test('GNOME: failed restore keeps the snapshot (memory + persisted), retry restores and clears', () async {
      final gs = FakeGSettings()
        ..values.addAll({
          'org.gnome.system.proxy mode': "'manual'",
          'org.gnome.system.proxy ignore-hosts': "['localhost']",
          for (final s in ['http', 'https', 'socks']) ...{
            'org.gnome.system.proxy.$s host': "'corp.example.com'",
            'org.gnome.system.proxy.$s port': 'uint32 3128',
          },
        });
      final before = Map.of(gs.values);
      final p = GnomeSystemProxy(run: gs.run);
      await p.enable('127.0.0.1', 2080); // 8 sets
      gs.failSetNumber = 9; // first restore set fails
      await expectLater(p.disable(), throwsA(anything));
      expect(p.hasSnapshot, isTrue);
      expect((await SharedPreferences.getInstance()).getString(ProxySnapshotStorage.key), isNotNull);
      expect(gs.values, isNot(before));
      await p.disable();
      expect(gs.values, before);
      expect(p.hasSnapshot, isFalse);
      expect((await SharedPreferences.getInstance()).getString(ProxySnapshotStorage.key), isNull);
    });
  });

  group('snapshot persistence and crash recovery (finding 2)', () {
    test('Windows: enable persists the ORIGINAL values before changing anything', () async {
      final reg = FakeRegistry()
        ..values['ProxyEnable'] = const RegValue('REG_DWORD', '0x1')
        ..values['ProxyServer'] = const RegValue('REG_SZ', 'corp.example.com:8080');
      final p = WindowsSystemProxy(run: reg.run, notify: () {});
      await p.enable('127.0.0.1', 2080);
      final saved = jsonDecode((await SharedPreferences.getInstance()).getString('yotavpn.system_proxy.snapshot')!);
      expect(saved['kind'], 'windows');
      expect(saved['values']['ProxyServer'], {'present': true, 'type': 'REG_SZ', 'data': 'corp.example.com:8080'});
      expect(saved['values']['ProxyOverride']['present'], isFalse);
      expect(jsonEncode(saved), isNot(contains('127.0.0.1')));
    });

    test('Windows: crash after enable, new process restores the original settings on startup', () async {
      final reg = FakeRegistry()
        ..values['ProxyEnable'] = const RegValue('REG_DWORD', '0x0')
        ..values['ProxyServer'] = const RegValue('REG_SZ', 'corp.example.com:8080');
      final before = reg.dump();
      await WindowsSystemProxy(run: reg.run, notify: () {}).enable('127.0.0.1', 2080);
      // ... process killed here: the instance above is gone, only prefs + registry remain.
      expect(reg.values['ProxyServer']!.data, '127.0.0.1:2080');
      final fresh = WindowsSystemProxy(run: reg.run, notify: () {});
      expect(await fresh.recoverStale(), isTrue);
      expect(reg.dump(), before);
      expect(fresh.hasSnapshot, isFalse);
      expect((await SharedPreferences.getInstance()).getString(ProxySnapshotStorage.key), isNull);
      expect(await fresh.recoverStale(), isFalse); // nothing left
    });

    test('GNOME: crash after enable, new process restores the original settings on startup', () async {
      final gs = FakeGSettings()
        ..values['org.gnome.system.proxy mode'] = "'none'"
        ..values['org.gnome.system.proxy.http host'] = "''"
        ..values['org.gnome.system.proxy.http port'] = 'uint32 0';
      await GnomeSystemProxy(run: gs.run).enable('127.0.0.1', 2080);
      expect(gs.values['org.gnome.system.proxy mode'], 'manual');
      final fresh = GnomeSystemProxy(run: gs.run);
      expect(await fresh.recoverStale(), isTrue);
      expect(gs.values['org.gnome.system.proxy mode'], "'none'");
      expect(gs.values['org.gnome.system.proxy.http port'], 'uint32 0');
      expect(fresh.hasSnapshot, isFalse);
      expect((await SharedPreferences.getInstance()).getString(ProxySnapshotStorage.key), isNull);
    });

    test('failed recovery keeps the persisted snapshot for the next start', () async {
      final reg = FakeRegistry()..values['ProxyServer'] = const RegValue('REG_SZ', 'corp.example.com:8080');
      final before = reg.dump();
      await WindowsSystemProxy(run: reg.run, notify: () {}).enable('127.0.0.1', 2080);
      reg.failAddNumber = 4;
      final p = WindowsSystemProxy(run: reg.run, notify: () {});
      await expectLater(p.recoverStale(), throwsA(anything));
      expect((await SharedPreferences.getInstance()).getString(ProxySnapshotStorage.key), isNotNull);
      expect(await WindowsSystemProxy(run: reg.run, notify: () {}).recoverStale(), isTrue); // next start
      expect(reg.dump(), before);
    });

    test('recoverStale ignores a snapshot of another kind and clears a corrupt one', () async {
      final gs = FakeGSettings();
      await GnomeSystemProxy(run: gs.run).enable('127.0.0.1', 2080);
      final reg = FakeRegistry();
      expect(await WindowsSystemProxy(run: reg.run, notify: () {}).recoverStale(), isFalse);
      expect((await SharedPreferences.getInstance()).getString(ProxySnapshotStorage.key), isNotNull);
      SharedPreferences.setMockInitialValues({ProxySnapshotStorage.key: '{not json'});
      expect(await WindowsSystemProxy(run: reg.run, notify: () {}).recoverStale(), isFalse);
      expect((await SharedPreferences.getInstance()).getString(ProxySnapshotStorage.key), isNull);
    });

    test('a damaged Windows snapshot is not applied and is kept', () async {
      final reg = FakeRegistry()..values['ProxyEnable'] = const RegValue('REG_DWORD', '0x1');
      final before = reg.dump();
      await ProxySnapshotStorage.save('windows', {
        'ProxyEnable': {'present': 'yes'},
        'ProxyServer': {'present': true, 'type': 'REG_SZ', 'data': 'corp.example.com:8080'},
        'ProxyOverride': {'present': false, 'type': '', 'data': ''},
      });
      var notified = 0;
      await expectLater(
        WindowsSystemProxy(run: reg.run, notify: () => notified++).recoverStale(),
        throwsA(isA<StateError>()),
      );
      expect(reg.dump(), before);
      expect(notified, 0);
      expect((await SharedPreferences.getInstance()).getString(ProxySnapshotStorage.key), isNotNull);
    });

    test('a GNOME snapshot without a values map is retained', () async {
      final prefs = await SharedPreferences.getInstance();
      const raw = '{"kind":"gnome","values":null}';
      await prefs.setString(ProxySnapshotStorage.key, raw);
      final proxy = GnomeSystemProxy(run: (_, _) => fail('unexpected write'));
      await expectLater(proxy.recoverStale(), throwsStateError);
      expect(prefs.getString(ProxySnapshotStorage.key), raw);
    });

    test('a damaged GNOME snapshot is not applied and is kept', () async {
      var calls = 0;
      final proxy = GnomeSystemProxy(
        run: (exe, args) async {
          calls++;
          return const CommandResult(0, '', '');
        },
      );
      await ProxySnapshotStorage.save('gnome', {'org.gnome.system.proxy|mode': 1});
      await expectLater(proxy.recoverStale(), throwsA(isA<StateError>()));
      expect(calls, 0);
      expect((await SharedPreferences.getInstance()).getString(ProxySnapshotStorage.key), isNotNull);
    });

    test('a live snapshot of this instance is not treated as stale', () async {
      final reg = FakeRegistry();
      final p = WindowsSystemProxy(run: reg.run, notify: () {});
      await p.enable('127.0.0.1', 2080);
      expect(await p.recoverStale(), isFalse);
      expect(reg.values['ProxyServer']!.data, '127.0.0.1:2080');
    });

    test('Noop proxy has nothing to recover', () async {
      expect(await NoopSystemProxy().recoverStale(), isFalse);
    });

    test('AppState.init shows a tunnel the service still holds and puts the proxy back', () async {
      final secrets = MemorySecretStore();
      final first = AppState(
        store: ProfileStore(secrets: secrets),
        core: _PortedCore(),
        systemProxy: NoopSystemProxy(),
        diagnosticsEnabled: true,
      );
      await first.load();
      await first.importText('hy2://pw@hy.example.com:443#H');
      await first.updateSettings((s) => s.copyWith(mode: ConnectionMode.systemProxy));
      await first.toggle();
      final id = first.activeProfile!.id;
      final secret = first.diagnostics!.secret;

      final reg = FakeRegistry()
        ..values['ProxyEnable'] = const RegValue('REG_DWORD', '0x0')
        ..values['ProxyServer'] = const RegValue('REG_SZ', 'corp.example.com:8080');
      await WindowsSystemProxy(run: reg.run, notify: () {}, currentPid: 1).enable('127.0.0.1', 2080);
      final state = AppState(
        store: ProfileStore(secrets: secrets),
        core: _AlreadyRunningCore(),
        systemProxy: WindowsSystemProxy(run: reg.run, notify: () {}, currentPid: 2, isPidAlive: (_) => false),
        diagnosticsEnabled: true,
      );
      await state.init();

      expect(state.status, CoreStatus.running);
      expect(state.isActive, isTrue);
      expect(state.activeProfile?.id, id);
      expect(state.diagnostics?.secret, secret);
      expect(reg.values['ProxyEnable']!.data, '0x1');
      expect(reg.values['ProxyServer']!.data, '127.0.0.1:2080');
      expect(state.logs.map((line) => line.message), contains(contains('уже держит туннель')));
    });

    test('a daemon lost after hello cannot leave a new proxy on its old port', () async {
      final reg = FakeRegistry()..values['ProxyServer'] = const RegValue('REG_SZ', 'corp.example:8080');
      final before = reg.dump();
      final store = ProfileStore(secrets: MemorySecretStore());
      await store.saveSettings(const AppSettings(mode: ConnectionMode.systemProxy));
      await WindowsSystemProxy(run: reg.run, notify: () {}).enable('127.0.0.1', 2080);
      final state = AppState(
        store: store,
        core: _LostDuringStartup(),
        systemProxy: WindowsSystemProxy(run: reg.run, notify: () {}),
      );
      addTearDown(state.dispose);
      await state.init();
      expect(state.isActive, isFalse);
      expect(reg.dump(), before);
      expect(await ProxySnapshotStorage.load('windows'), isNull);
    });

    test('AppState.init restores stale proxy settings and logs it', () async {
      final reg = FakeRegistry()..values['ProxyServer'] = const RegValue('REG_SZ', 'corp.example.com:8080');
      final before = reg.dump();
      await WindowsSystemProxy(run: reg.run, notify: () {}).enable('127.0.0.1', 2080);
      final state = AppState(
        store: ProfileStore(secrets: MemorySecretStore()),
        core: FakeCoreService(delay: Duration.zero),
        systemProxy: WindowsSystemProxy(run: reg.run, notify: () {}),
      );
      await state.init();
      expect(reg.dump(), before);
      expect(state.logs.map((l) => l.message), contains(contains('некорректного завершения')));
      expect(state.isLoadingProfiles, isFalse);
    });

    test('AppState.init logs (and survives) a failing recovery', () async {
      final reg = FakeRegistry()..values['ProxyServer'] = const RegValue('REG_SZ', 'corp.example.com:8080');
      await WindowsSystemProxy(run: reg.run, notify: () {}).enable('127.0.0.1', 2080);
      reg.failAddNumber = 4;
      final state = AppState(
        store: ProfileStore(secrets: MemorySecretStore()),
        core: FakeCoreService(delay: Duration.zero),
        systemProxy: WindowsSystemProxy(run: reg.run, notify: () {}),
      );
      await state.init();
      expect(state.logs.where((l) => l.level == 'error').map((l) => l.message), isNotEmpty);
      expect(state.isLoadingProfiles, isFalse);
    });
  });

  group('AppState.shutdown (window close)', () {
    test('restores the proxy, then stops the core, awaiting both', () async {
      final core = FakeCoreService(delay: Duration.zero);
      final reg = FakeRegistry()..values['ProxyServer'] = const RegValue('REG_SZ', 'corp.example.com:8080');
      final before = reg.dump();
      final state = AppState(
        store: ProfileStore(secrets: MemorySecretStore()),
        core: core,
        systemProxy: WindowsSystemProxy(run: reg.run, notify: () {}),
      );
      await state.init();
      await state.importText('hy2://pw@hy.example.com:443#H');
      await state.updateSettings((s) => s.copyWith(mode: ConnectionMode.systemProxy));
      await state.toggle();
      expect(state.isActive, isTrue);
      await state.shutdown();
      expect(reg.dump(), before);
      expect(core.currentStatus, CoreStatus.stopped);
    });

    test('a failed restore on exit is logged and keeps the persisted snapshot', () async {
      final core = FakeCoreService(delay: Duration.zero);
      final reg = FakeRegistry()..values['ProxyServer'] = const RegValue('REG_SZ', 'corp.example.com:8080');
      final state = AppState(
        store: ProfileStore(secrets: MemorySecretStore()),
        core: core,
        systemProxy: WindowsSystemProxy(run: reg.run, notify: () {}),
      );
      await state.init();
      await state.importText('hy2://pw@hy.example.com:443#H');
      await state.updateSettings((s) => s.copyWith(mode: ConnectionMode.systemProxy));
      await state.toggle();
      reg.failAddNumber = 4;
      await state.shutdown(); // must not throw
      expect(core.currentStatus, CoreStatus.stopped);
      expect(state.logs.any((l) => l.level == 'error'), isTrue);
      expect((await SharedPreferences.getInstance()).getString(ProxySnapshotStorage.key), isNotNull);
    });

    test('shutdown when nothing is running is a no-op', () async {
      final proxy = ThrowingProxy();
      final state = AppState(
        store: ProfileStore(secrets: MemorySecretStore()),
        core: FakeCoreService(delay: Duration.zero),
        systemProxy: proxy,
      );
      await state.shutdown();
      expect(proxy.disableCalls, 0);
    });
  });

  group('AppState.toggle rollback', () {
    test('proxy enable fails after core start: core stopped, proxy disable called, not active', () async {
      final core = FakeCoreService(delay: Duration.zero);
      final proxy = ThrowingProxy();
      final state = AppState(
        store: ProfileStore(secrets: MemorySecretStore()),
        core: core,
        systemProxy: proxy,
      );
      await state.load();
      await state.importText('hy2://pw@hy.example.com:443#H');
      await state.updateSettings((s) => s.copyWith(mode: ConnectionMode.systemProxy));
      await state.toggle();
      expect(core.currentStatus, CoreStatus.stopped);
      expect(proxy.disableCalls, 1);
      expect(state.isActive, isFalse);
      expect(state.status, isNot(CoreStatus.running));
      expect(state.lastError, contains('Не удалось включить системный прокси'));
      expect(state.lastError, contains('proxy boom'));
    });

    test('normal connect/disconnect in system proxy mode restores proxy', () async {
      final core = FakeCoreService(delay: Duration.zero);
      final reg = FakeRegistry()..values['ProxyServer'] = const RegValue('REG_SZ', 'corp.example.com:8080');
      final before = reg.dump();
      final state = AppState(
        store: ProfileStore(secrets: MemorySecretStore()),
        core: core,
        systemProxy: WindowsSystemProxy(run: reg.run, notify: () {}),
      );
      await state.load();
      await state.importText('hy2://pw@hy.example.com:443#H');
      await state.updateSettings((s) => s.copyWith(mode: ConnectionMode.systemProxy));
      await state.toggle();
      expect(state.isActive, isTrue);
      await state.toggle();
      expect(state.isActive, isFalse);
      expect(reg.dump(), before);
    });
  });
}
