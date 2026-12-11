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
    if (args[0] == 'get') return CommandResult(0, '${values[key] ?? ''}\n', '');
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

class ThrowingProxy implements SystemProxy {
  int disableCalls = 0;
  @override
  Future<void> enable(String host, int port) async => throw StateError('proxy boom');
  @override
  Future<void> disable() async => disableCalls++;
}

void main() {
  setUp(() => SharedPreferences.setMockInitialValues({}));

  group('Windows snapshot/restore', () {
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

  group('GNOME snapshot/restore', () {
    Map<String, String> manual() => {
      'org.gnome.system.proxy mode': "'manual'",
      'org.gnome.system.proxy ignore-hosts': "['localhost']",
      for (final s in ['http', 'https', 'socks']) ...{
        'org.gnome.system.proxy.$s host': "'corp.example.com'",
        'org.gnome.system.proxy.$s port': 'uint32 3128',
      },
    };

    test('pre-existing manual proxy is fully restored on disable', () async {
      final gs = FakeGSettings()..values.addAll(manual());
      final before = Map.of(gs.values);
      final p = GnomeSystemProxy(run: gs.run);
      await p.enable('127.0.0.1', 2080);
      expect(gs.values['org.gnome.system.proxy.http host'], '127.0.0.1');
      expect(gs.values['org.gnome.system.proxy mode'], 'manual');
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
      await state.updateSettings(state.settings.copyWith(mode: ConnectionMode.systemProxy));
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
      await state.updateSettings(state.settings.copyWith(mode: ConnectionMode.systemProxy));
      await state.toggle();
      expect(state.isActive, isTrue);
      await state.toggle();
      expect(state.isActive, isFalse);
      expect(reg.dump(), before);
    });
  });
}
