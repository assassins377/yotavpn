import 'dart:convert';
import 'dart:io' show Platform, pid;

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:yotavpn/config/app_settings.dart';
import 'package:yotavpn/core/core_service.dart';
import 'package:yotavpn/core/fake_core_service.dart';
import 'package:yotavpn/platform/system_proxy.dart';
import 'package:yotavpn/profiles/link_parser.dart';
import 'package:yotavpn/profiles/profile.dart';
import 'package:yotavpn/profiles/profile_store.dart';
import 'package:yotavpn/profiles/secret_store.dart';
import 'package:yotavpn/ui/app_state.dart';
import 'package:yotavpn/ui/profiles_screen.dart';
import 'package:yotavpn/ui/settings_screen.dart';

import 'support.dart';

const _winKey = 'ProxyServer';

/// Minimal in-memory reg.exe / gsettings for the PID tests.
class _Reg {
  final values = <String, RegValue>{};
  Future<CommandResult> run(String exe, List<String> args) async {
    final name = args[args.indexOf('/v') + 1];
    switch (args[0]) {
      case 'query':
        if (!args.contains('/v')) {
          final header = args[1].replaceFirst('HKCU', 'HKEY_CURRENT_USER');
          return CommandResult(0, '$header\r\n${values.keys.join("\r\n")}\r\n', '');
        }
        final v = values[name];
        return v == null
            ? const CommandResult(1, '', 'not found')
            : CommandResult(0, '\r\n    $name    ${v.type}    ${v.data}\r\n', '');
      case 'add':
        values[name] = RegValue(args[args.indexOf('/t') + 1], args[args.indexOf('/d') + 1]);
        return const CommandResult(0, '', '');
      default:
        values.remove(name);
        return const CommandResult(0, '', '');
    }
  }
}

class _GSettings {
  final values = <String, String>{};
  Future<CommandResult> run(String exe, List<String> args) async {
    final key = '${args[1]} ${args[2]}';
    if (args[0] == 'get') return CommandResult(0, '${values[key] ?? "''"}\n', '');
    values[key] = args[3];
    return const CommandResult(0, '', '');
  }
}

Future<String?> _persistedSnapshot() async =>
    (await SharedPreferences.getInstance()).getString(ProxySnapshotStorage.key);

void main() {
  setUp(() => SharedPreferences.setMockInitialValues({}));

  // ---------------------------------------------------------------- 1
  group('1. second instance does not steal the proxy snapshot', () {
    test('snapshot records the owning pid and os', () async {
      final reg = _Reg()..values[_winKey] = const RegValue('REG_SZ', 'corp.example.com:8080');
      await WindowsSystemProxy(run: reg.run, notify: () {}, currentPid: 4242).enable('127.0.0.1', 2080);
      final saved = jsonDecode((await _persistedSnapshot())!) as Map<String, dynamic>;
      expect(saved['pid'], 4242);
      expect(saved['os'], isA<String>());
    });

    test('default pid is this process', () async {
      final gs = _GSettings();
      await GnomeSystemProxy(run: gs.run).enable('127.0.0.1', 2080);
      expect((jsonDecode((await _persistedSnapshot())!) as Map)['pid'], pid);
    });

    group('Windows', () {
      Future<(_Reg, Map<String, String>)> firstInstanceConnected() async {
        final reg = _Reg()..values[_winKey] = const RegValue('REG_SZ', 'corp.example.com:8080');
        final before = {for (final e in reg.values.entries) e.key: e.value.toString()};
        await WindowsSystemProxy(run: reg.run, notify: () {}, currentPid: 100).enable('127.0.0.1', 2080);
        return (reg, before);
      }

      test('live owner pid: skip restore, keep snapshot and the active proxy', () async {
        final (reg, _) = await firstInstanceConnected();
        final snapshotBefore = await _persistedSnapshot();
        final second = WindowsSystemProxy(run: reg.run, notify: () {}, currentPid: 200, isPidAlive: (p) => p == 100);
        expect(await second.recoverStale(), isFalse);
        expect(await _persistedSnapshot(), snapshotBefore);
        expect(reg.values[_winKey]!.data, '127.0.0.1:2080');
        expect(second.hasSnapshot, isFalse);
      });

      test('dead owner pid: restore and clear', () async {
        final (reg, before) = await firstInstanceConnected();
        final second = WindowsSystemProxy(run: reg.run, notify: () {}, currentPid: 200, isPidAlive: (_) => false);
        expect(await second.recoverStale(), isTrue);
        expect({for (final e in reg.values.entries) e.key: e.value.toString()}, before);
        expect(await _persistedSnapshot(), isNull);
      });

      test('legacy snapshot without pid is stale and recovered (even if every pid looks alive)', () async {
        final (reg, before) = await firstInstanceConnected();
        final m = jsonDecode((await _persistedSnapshot())!) as Map<String, dynamic>..remove('pid');
        SharedPreferences.setMockInitialValues({ProxySnapshotStorage.key: jsonEncode(m)});
        final second = WindowsSystemProxy(run: reg.run, notify: () {}, currentPid: 200, isPidAlive: (_) => true);
        expect(await second.recoverStale(), isTrue);
        expect({for (final e in reg.values.entries) e.key: e.value.toString()}, before);
        expect(await _persistedSnapshot(), isNull);
      });

      test('pid equal to ours without an in-memory snapshot (pid reuse after reboot) is stale', () async {
        final (reg, before) = await firstInstanceConnected();
        final again = WindowsSystemProxy(run: reg.run, notify: () {}, currentPid: 100, isPidAlive: (_) => true);
        expect(await again.recoverStale(), isTrue);
        expect({for (final e in reg.values.entries) e.key: e.value.toString()}, before);
      });

      test('liveness check that throws is treated conservatively: nothing restored', () async {
        final (reg, _) = await firstInstanceConnected();
        final second = WindowsSystemProxy(
          run: reg.run,
          notify: () {},
          currentPid: 200,
          isPidAlive: (_) => throw StateError('tasklist missing'),
        );
        expect(await second.recoverStale(), isFalse);
        expect(await _persistedSnapshot(), isNotNull);
        expect(reg.values[_winKey]!.data, '127.0.0.1:2080');
      });

      test('after the first instance exits cleanly the second one has nothing to recover', () async {
        final reg = _Reg();
        final first = WindowsSystemProxy(run: reg.run, notify: () {}, currentPid: 100);
        await first.enable('127.0.0.1', 2080);
        await first.disable();
        expect(await WindowsSystemProxy(run: reg.run, notify: () {}, currentPid: 200).recoverStale(), isFalse);
      });

      test('a live second instance refuses to enable and keeps the original snapshot', () async {
        final (reg, _) = await firstInstanceConnected();
        final snapshotBefore = await _persistedSnapshot();
        final second = WindowsSystemProxy(run: reg.run, notify: () {}, currentPid: 200, isPidAlive: (p) => p == 100);
        await expectLater(
          second.enable('127.0.0.1', 2080),
          throwsA(
            isA<StateError>().having(
              (e) => e.message,
              'message',
              'Системный прокси уже используется другим экземпляром YotaVPN.',
            ),
          ),
        );
        expect(second.hasSnapshot, isFalse);
        expect(await _persistedSnapshot(), snapshotBefore);
        expect(reg.values[_winKey]!.data, '127.0.0.1:2080');
      });
    });

    group('GNOME', () {
      _GSettings seeded() => _GSettings()
        ..values['org.gnome.system.proxy mode'] = "'none'"
        ..values['org.gnome.system.proxy.http host'] = "''";

      test('live owner pid: skip restore, keep snapshot', () async {
        final gs = seeded();
        await GnomeSystemProxy(run: gs.run, currentPid: 100).enable('127.0.0.1', 2080);
        final snap = await _persistedSnapshot();
        final second = GnomeSystemProxy(run: gs.run, currentPid: 200, isPidAlive: (p) => p == 100);
        expect(await second.recoverStale(), isFalse);
        expect(await _persistedSnapshot(), snap);
        expect(gs.values['org.gnome.system.proxy mode'], 'manual');
      });

      test('dead owner pid: restore and clear', () async {
        final gs = seeded();
        await GnomeSystemProxy(run: gs.run, currentPid: 100).enable('127.0.0.1', 2080);
        final second = GnomeSystemProxy(run: gs.run, currentPid: 200, isPidAlive: (_) => false);
        expect(await second.recoverStale(), isTrue);
        expect(gs.values['org.gnome.system.proxy mode'], "'none'");
        expect(await _persistedSnapshot(), isNull);
      });

      test('legacy snapshot without pid recovers', () async {
        final gs = seeded();
        await GnomeSystemProxy(run: gs.run, currentPid: 100).enable('127.0.0.1', 2080);
        final m = jsonDecode((await _persistedSnapshot())!) as Map<String, dynamic>..remove('pid');
        SharedPreferences.setMockInitialValues({ProxySnapshotStorage.key: jsonEncode(m)});
        final second = GnomeSystemProxy(run: gs.run, currentPid: 200, isPidAlive: (_) => true);
        expect(await second.recoverStale(), isTrue);
        expect(gs.values['org.gnome.system.proxy mode'], "'none'");
      });

      test('a live second instance refuses to enable and keeps the original snapshot', () async {
        final gs = seeded();
        await GnomeSystemProxy(run: gs.run, currentPid: 100).enable('127.0.0.1', 2080);
        final snapshotBefore = await _persistedSnapshot();
        final second = GnomeSystemProxy(run: gs.run, currentPid: 200, isPidAlive: (p) => p == 100);
        await expectLater(
          second.enable('127.0.0.1', 2090),
          throwsA(
            isA<StateError>().having(
              (e) => e.message,
              'message',
              'Системный прокси уже используется другим экземпляром YotaVPN.',
            ),
          ),
        );
        expect(second.hasSnapshot, isFalse);
        expect(await _persistedSnapshot(), snapshotBefore);
        expect(gs.values['org.gnome.system.proxy.http host'], '127.0.0.1');
        expect(gs.values['org.gnome.system.proxy.http port'], '2080');
      });
    });

    test('AppState.init with a live first instance neither restores nor logs a recovery', () async {
      final reg = _Reg()..values[_winKey] = const RegValue('REG_SZ', 'corp.example.com:8080');
      await WindowsSystemProxy(run: reg.run, notify: () {}, currentPid: 100).enable('127.0.0.1', 2080);
      final state = newState(
        ProfileStore(secrets: MemorySecretStore()),
        proxy: WindowsSystemProxy(run: reg.run, notify: () {}, currentPid: 200, isPidAlive: (_) => true),
      );
      await state.init();
      expect(reg.values[_winKey]!.data, '127.0.0.1:2080');
      expect(state.logs.where((l) => l.message.contains('некорректного завершения')), isEmpty);
      expect(await _persistedSnapshot(), isNotNull);
    });

    group('liveness helpers', () {
      test('tasklist output: yotavpn with the pid is alive', () {
        const out = '"yotavpn.exe","1234","Console","1","85,420 K"\r\n';
        expect(tasklistShowsYotavpn(out, 1234), isTrue);
      });
      test('tasklist: no tasks / other program (recycled pid) / other pid are not alive', () {
        expect(
          tasklistShowsYotavpn('INFO: No tasks are running which match the specified criteria.\r\n', 1234),
          isFalse,
        );
        expect(tasklistShowsYotavpn('"chrome.exe","1234","Console","1","85,420 K"\r\n', 1234), isFalse);
        expect(tasklistShowsYotavpn('"yotavpn.exe","999","Console","1","85,420 K"\r\n', 1234), isFalse);
        expect(tasklistShowsYotavpn('', 1234), isFalse);
      });
      test('/proc comm or cmdline identify yotavpn, other programs do not', () {
        expect(procLooksLikeYotavpn(comm: 'yotavpn\n'), isTrue);
        expect(procLooksLikeYotavpn(cmdline: '/opt/yotavpn/yotavpn\u0000--flag\u0000'), isTrue);
        expect(procLooksLikeYotavpn(comm: 'bash\n', cmdline: '/usr/bin/bash\u0000'), isFalse);
        expect(procLooksLikeYotavpn(), isFalse);
      });
      test('default check on Linux: this process is alive, a bogus pid is not', () {
        expect(defaultIsPidAlive(pid), isTrue);
        expect(defaultIsPidAlive(4194303), isFalse);
      }, skip: !Platform.isLinux);
    });
  });

  // ---------------------------------------------------------------- 2
  group('2. a failed profile load never lets later changes overwrite stored data', () {
    late MemorySecretStore secrets;
    late FlakyProfileStore store;
    late List<String> ids;
    late String prefsBefore;
    late Map<String, String> secretsBefore;

    setUp(() async {
      secrets = MemorySecretStore();
      ids = await seedProfiles(secrets, '$linkA\n$linkB');
      prefsBefore = (await SharedPreferences.getInstance()).getString('profiles.v1')!;
      secretsBefore = Map.of(secrets.values);
      store = FlakyProfileStore(secrets: secrets)..failProfiles = true;
    });

    Future<void> expectStoredDataUntouched() async {
      expect((await SharedPreferences.getInstance()).getString('profiles.v1'), prefsBefore);
      expect(secrets.values, secretsBefore);
    }

    test('error is exposed and add/import/delete/detour/select are refused without touching storage', () async {
      final state = newState(store);
      await state.init();
      expect(state.hasProfilesLoadError, isTrue);
      expect(state.profilesLoadError, contains('storage unavailable'));
      expect(state.isLoadingProfiles, isFalse);
      for (final op in <Future<Object?> Function()>[
        () => state.importText(linkC),
        () => state.deleteProfile(ids.first),
        () => state.setDetour(ids.first, ids.last),
        () => state.select(ids.last),
      ]) {
        await expectLater(op(), throwsA(isA<ProfilesUnavailableException>()));
      }
      expect(state.profiles, isEmpty);
      await expectStoredDataUntouched();
    });

    test('connect reports the load error instead of "add a profile"', () async {
      final state = newState(store);
      await state.init();
      await state.toggle();
      expect(state.lastError, contains('Профили не загружены'));
      expect(state.isActive, isFalse);
    });

    test('retry after the problem is gone loads the old profiles intact and unblocks changes', () async {
      final state = newState(store);
      await state.init();
      store.failProfiles = false;
      await state.retryLoadProfiles();
      expect(state.hasProfilesLoadError, isFalse);
      expect(state.profiles.map((p) => p.name), ['A', 'B']);
      expect(state.profiles[0].password, 'pw-a');
      expect(state.profiles[1].obfsPassword, 'obfs-b');
      await state.importText(linkC);
      expect(state.profiles.map((p) => p.name), ['A', 'B', 'C']);
      expect(secrets.values.keys, containsAll(secretsBefore.keys));
    });

    test('a retry that fails again keeps everything blocked', () async {
      final state = newState(store);
      await state.init();
      await state.retryLoadProfiles();
      expect(state.hasProfilesLoadError, isTrue);
      await expectLater(state.importText(linkC), throwsA(isA<ProfilesUnavailableException>()));
      await expectStoredDataUntouched();
    });

    test('a mutation queued while a retry is loading waits for it and then succeeds', () async {
      final state = newState(store);
      await state.init();
      store.failProfiles = false;
      final retry = state.retryLoadProfiles();
      final importing = state.importText(linkC);
      await retry;
      await importing;
      expect(state.profiles.map((p) => p.name), ['A', 'B', 'C']);
    });

    test('unreadable stored settings block settings changes and leave them untouched', () async {
      final seed = ProfileStore(secrets: secrets);
      await seed.saveSettings(const AppSettings(enableIpv6: true, hy2UpMbps: 50));
      final settingsBefore = (await SharedPreferences.getInstance()).getString('settings.v1');
      store.failProfiles = false;
      store.failSettings = true;
      final state = newState(store);
      await state.init();
      expect(state.settingsLoadError, isNotNull);
      await expectLater(
        state.updateSettings((s) => s.copyWith(blockQuic: true)),
        throwsA(isA<ProfilesUnavailableException>()),
      );
      expect((await SharedPreferences.getInstance()).getString('settings.v1'), settingsBefore);
      // Profiles themselves are fine.
      expect(state.hasProfilesLoadError, isFalse);
      expect(state.profiles, hasLength(2));
    });

    Future<AppState> pumpScreen(WidgetTester tester) async {
      final state = newState(store);
      await tester.runAsync(state.init);
      await tester.pumpWidget(
        MaterialApp(
          home: ListenableBuilder(
            listenable: state,
            builder: (_, _) => ProfilesScreen(state: state),
          ),
        ),
      );
      return state;
    }

    testWidgets('screen shows the error banner with Повторить and disables add/import', (tester) async {
      final state = await pumpScreen(tester);
      expect(find.byKey(const Key('profiles-load-error')), findsOneWidget);
      expect(find.text('Повторить'), findsOneWidget);
      expect(find.textContaining('storage unavailable'), findsOneWidget);
      for (final fab in tester.widgetList<FloatingActionButton>(find.byType(FloatingActionButton))) {
        expect(fab.onPressed, isNull);
      }
      expect(state.profiles, isEmpty);
      await expectStoredDataUntouched();
    });

    testWidgets('tapping Повторить after the problem is fixed loads the profiles and removes the banner', (
      tester,
    ) async {
      final state = await pumpScreen(tester);
      store.failProfiles = false;
      await tester.runAsync(() async {
        await tester.tap(find.byKey(const Key('profiles-retry')));
        await state.retryLoadProfiles();
      });
      await tester.pump();
      expect(find.byKey(const Key('profiles-load-error')), findsNothing);
      expect(find.text('A'), findsOneWidget);
      expect(find.text('B'), findsOneWidget);
      for (final fab in tester.widgetList<FloatingActionButton>(find.byType(FloatingActionButton))) {
        expect(fab.onPressed, isNotNull);
      }
      await expectStoredDataUntouched();
    });
  });

  // ---------------------------------------------------------------- 3
  group('3. fast disconnect while the proxy is being configured', () {
    Future<(AppState, ControlledProxy, FakeCoreService)> connecting({Duration delay = Duration.zero}) async {
      final core = FakeCoreService(delay: delay);
      final proxy = ControlledProxy();
      final state = newState(
        ProfileStore(secrets: MemorySecretStore()),
        proxy: proxy,
        core: core,
      );
      await state.init();
      await state.importText(linkA);
      await state.updateSettings((s) => s.copyWith(mode: ConnectionMode.systemProxy));
      return (state, proxy, core);
    }

    test('toggle (disconnect) during enable(): disable runs only after enable finished, core ends stopped', () async {
      final (state, proxy, core) = await connecting();
      final connect = state.toggle();
      await waitFor(() => proxy.calls.contains('enable:start'));
      final disconnect = state.toggle();
      await Future<void>.delayed(const Duration(milliseconds: 30));
      expect(proxy.calls, ['enable:start']); // nothing ran concurrently with enable
      expect(core.currentStatus, CoreStatus.running);
      proxy.enableGate.complete();
      await Future.wait([connect, disconnect]);
      expect(proxy.calls, ['enable:start', 'enable:done', 'disable']);
      expect(proxy.enabled, isFalse);
      expect(core.currentStatus, CoreStatus.stopped);
      expect(state.isActive, isFalse);
      expect(state.lastError, isNull);
    });

    test('disconnect() during enable() behaves the same', () async {
      final (state, proxy, core) = await connecting();
      final connect = state.connect();
      await waitFor(() => proxy.calls.contains('enable:start'));
      final disconnect = state.disconnect();
      proxy.enableGate.complete();
      await Future.wait([connect, disconnect]);
      expect(proxy.enabled, isFalse);
      expect(proxy.calls.last, 'disable');
      expect(core.currentStatus, CoreStatus.stopped);
    });

    test('shutdown() during enable(): waits, then restores the proxy and stops the core', () async {
      final (state, proxy, core) = await connecting();
      final connect = state.toggle();
      await waitFor(() => proxy.calls.contains('enable:start'));
      final shutdown = state.shutdown();
      await Future<void>.delayed(const Duration(milliseconds: 30));
      expect(proxy.calls, ['enable:start']);
      proxy.enableGate.complete();
      await Future.wait([connect, shutdown]);
      expect(proxy.calls, ['enable:start', 'enable:done', 'disable']);
      expect(proxy.enabled, isFalse);
      expect(core.currentStatus, CoreStatus.stopped);
    });

    test('dispose during enable restores the proxy after enable finishes', () async {
      final (state, proxy, core) = await connecting();
      final connect = state.connect();
      await waitFor(() => proxy.calls.contains('enable:start'));
      state.dispose();
      expect(proxy.calls, ['enable:start']);

      proxy.enableGate.complete();
      await connect;
      await waitFor(() => proxy.calls.contains('disable'));
      expect(proxy.calls, ['enable:start', 'enable:done', 'disable']);
      expect(proxy.enabled, isFalse);
      await core.dispose();
    });

    test('enable() failing while a disconnect is pending still ends disconnected', () async {
      final (state, proxy, core) = await connecting();
      proxy.enableError = StateError('denied');
      final connect = state.toggle();
      await waitFor(() => proxy.calls.contains('enable:start'));
      final disconnect = state.toggle();
      proxy.enableGate.complete();
      await Future.wait([connect, disconnect]);
      expect(proxy.enabled, isFalse);
      expect(core.currentStatus, CoreStatus.stopped);
      expect(state.isActive, isFalse);
    });

    test('disconnect while the core is still starting: proxy is never enabled and the core is stopped', () async {
      final (state, proxy, core) = await connecting(delay: const Duration(milliseconds: 60));
      final connect = state.toggle();
      await waitFor(() => core.currentStatus == CoreStatus.starting);
      final disconnect = state.toggle();
      await Future.wait([connect, disconnect]);
      expect(proxy.calls.where((c) => c.startsWith('enable')), isEmpty);
      expect(core.currentStatus, CoreStatus.stopped);
      expect(state.isActive, isFalse);
    });

    test('disconnect requested immediately (before the core call) cancels the connect', () async {
      final (state, proxy, core) = await connecting();
      final connect = state.toggle();
      final disconnect = state.toggle();
      await Future.wait([connect, disconnect]);
      expect(core.currentStatus, CoreStatus.stopped);
      expect(proxy.calls.where((c) => c.startsWith('enable')), isEmpty);
    });

    test('toggling three times quickly ends connected (each toggle flips the intent)', () async {
      final (state, proxy, core) = await connecting();
      proxy.enableGate.complete();
      final all = [state.toggle(), state.toggle(), state.toggle()];
      await Future.wait(all);
      expect(core.currentStatus, CoreStatus.running);
      expect(proxy.enabled, isTrue);
      await state.toggle();
      expect(core.currentStatus, CoreStatus.stopped);
      expect(proxy.enabled, isFalse);
    });

    test('four quick toggles cancel both queued starts and end disconnected', () async {
      final (state, proxy, core) = await connecting();
      proxy.enableGate.complete();
      await Future.wait(List.generate(4, (_) => state.toggle()));
      expect(core.currentStatus, CoreStatus.stopped);
      expect(proxy.calls, isEmpty);
    });

    test('normal connect then disconnect still restores the proxy', () async {
      final (state, proxy, core) = await connecting();
      proxy.enableGate.complete();
      await state.toggle();
      expect(proxy.enabled, isTrue);
      await state.toggle();
      expect(proxy.enabled, isFalse);
      expect(core.currentStatus, CoreStatus.stopped);
    });

    test('shutdown without any connection does nothing', () async {
      final (state, proxy, core) = await connecting();
      await state.shutdown();
      expect(proxy.calls, isEmpty);
      expect(core.currentStatus, CoreStatus.stopped);
    });
  });

  // ---------------------------------------------------------------- 4
  group('4. settings changes never clobber loaded values with defaults', () {
    const saved = AppSettings(enableIpv6: true, hy2UpMbps: 50, hy2DownMbps: 80, theme: ThemePreference.dark);

    Future<(GatedSecretStore, AppState)> slowStartup() async {
      final plain = MemorySecretStore();
      await seedProfiles(plain, linkA);
      await ProfileStore(secrets: plain).saveSettings(saved);
      final slow = GatedSecretStore()..values.addAll(plain.values);
      return (slow, newState(ProfileStore(secrets: slow)));
    }

    test('updateSettings issued while loading is applied to the LOADED settings', () async {
      final (slow, state) = await slowStartup();
      final loading = state.load();
      expect(state.settings.enableIpv6, isFalse); // defaults until loaded: the old stale-copy trap
      final update = state.updateSettings((s) => s.copyWith(blockQuic: true));
      slow.release();
      await loading;
      await update;
      expect(state.settings.blockQuic, isTrue);
      expect(state.settings.enableIpv6, isTrue);
      expect(state.settings.hy2UpMbps, 50);
      expect(state.settings.hy2DownMbps, 80);
      expect(state.settings.theme, ThemePreference.dark);
      final persisted = AppSettings.fromJson(
        jsonDecode((await SharedPreferences.getInstance()).getString('settings.v1')!) as Map<String, dynamic>,
      );
      expect(
        [persisted.blockQuic, persisted.enableIpv6, persisted.hy2UpMbps, persisted.hy2DownMbps, persisted.theme],
        [true, true, 50, 80, ThemePreference.dark],
      );
    });

    test('several updates queued during loading compose, none is lost', () async {
      final (slow, state) = await slowStartup();
      final loading = state.load();
      final ups = [
        state.updateSettings((s) => s.copyWith(blockQuic: true)),
        state.updateSettings((s) => s.copyWith(hy2UpMbps: s.hy2UpMbps + 1)),
        state.updateSettings((s) => s.copyWith(logLevel: 'debug')),
      ];
      slow.release();
      await loading;
      await Future.wait(ups);
      expect(state.settings.blockQuic, isTrue);
      expect(state.settings.hy2UpMbps, 51);
      expect(state.settings.logLevel, 'debug');
      expect(state.settings.enableIpv6, isTrue);
      expect(state.settings.theme, ThemePreference.dark);
    });

    testWidgets('settings screen: controls are disabled while loading and a later change keeps other values', (
      tester,
    ) async {
      // Test storage gating independently of platform-specific row heights.
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(900, 3200);
      addTearDown(tester.view.resetDevicePixelRatio);
      addTearDown(tester.view.resetPhysicalSize);
      final (slow, state) = await slowStartup();
      final loading = state.load();
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: ListenableBuilder(
              listenable: state,
              builder: (_, _) => SettingsScreen(state: state),
            ),
          ),
        ),
      );
      final ipv6 = find.byKey(const Key('ipv6-switch'));
      final quic = find.byKey(const Key('block-quic-switch'));
      expect(tester.widget<SwitchListTile>(ipv6).onChanged, isNull);
      expect(tester.widget<SwitchListTile>(quic).onChanged, isNull);
      slow.release();
      await tester.runAsync(() => loading);
      await tester.pump();
      expect(tester.widget<SwitchListTile>(ipv6).value, isTrue); // loaded value shown
      expect(tester.widget<SwitchListTile>(quic).onChanged, isNotNull);
      await tester.tap(quic);
      await tester.pumpAndSettle();
      expect(state.settings.blockQuic, isTrue);
      expect(state.settings.enableIpv6, isTrue);
      expect(state.settings.hy2UpMbps, 50);
      expect(state.settings.theme, ThemePreference.dark);
    });

    testWidgets('settings screen stays locked when stored settings could not be read', (tester) async {
      final secrets = MemorySecretStore();
      final store = FlakyProfileStore(secrets: secrets)..failSettings = true;
      final state = newState(store);
      await tester.runAsync(state.init);
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: ListenableBuilder(
              listenable: state,
              builder: (_, _) => SettingsScreen(state: state),
            ),
          ),
        ),
      );
      final ipv6 = find.byKey(const Key('ipv6-switch'));
      await tester.scrollUntilVisible(ipv6, 180, scrollable: find.byType(Scrollable).first);
      expect(tester.widget<SwitchListTile>(ipv6).onChanged, isNull);
    });
  });

  // ---------------------------------------------------------------- 5
  group('5. unread-password warning survives saving another profile', () {
    late MemorySecretStore secrets;

    setUp(() async {
      secrets = MemorySecretStore();
      await seedProfiles(secrets, '$linkA\n$linkB');
    });

    test('store: loadWarning persists, saveWarning is separate and combined in warning', () async {
      secrets.failReads = true;
      final store = ProfileStore(secrets: secrets);
      final loaded = await store.loadProfiles();
      expect(store.loadWarning, contains('не прочитаны'));
      expect(store.saveWarning, isNull);
      secrets.failReads = false;
      await store.saveProfiles([...loaded, (await _parse(linkC))]);
      expect(store.loadWarning, isNotNull);
      expect(store.saveWarning, isNull);
      secrets.failWrites = true;
      await expectLater(store.saveProfiles([...loaded, (await _parse(linkC))]), throwsA(isA<ProfileStorageException>()));
      expect(store.warning, allOf(contains('не прочитаны'), contains('не сохранены')));
      secrets.failWrites = false;
      await store.saveProfiles([...loaded, (await _parse(linkC))]);
      expect(store.saveWarning, isNull);
      expect(store.warning, contains('не прочитаны'));
    });

    test('AppState: saving another profile does NOT dismiss the unread-passwords warning', () async {
      secrets.failReads = true;
      final state = newState(ProfileStore(secrets: secrets));
      await state.init();
      expect(state.storageWarning, contains('не прочитаны'));
      expect(state.profiles.map((p) => p.password), ['', '']);
      secrets.failReads = false; // storage is back, but the loaded profiles still lack their passwords
      await state.importText(linkC);
      expect(state.profiles, hasLength(3));
      expect(state.storageWarning, contains('не прочитаны'));
      expect(state.saveWarning, isNull);
      // and the stored secrets of the unread profiles are still there
      expect(secrets.values, hasLength(3)); // A, B (untouched) + C
    });

    test('both warnings are reported while both apply; a clean save clears only the save error', () async {
      secrets.failReads = true;
      final state = newState(ProfileStore(secrets: secrets));
      await state.init();
      secrets.failReads = false;
      secrets.failWrites = true;
      await expectLater(state.importText(linkC), throwsA(isA<ProfileStorageException>()));
      expect(state.profiles, hasLength(2));
      expect(state.storageWarning, allOf(contains('не прочитаны'), contains('не сохранены')));
      expect(state.saveWarning, contains('не сохранены'));
      secrets.failWrites = false;
      await state.importText('hy2://pw-d@d.example.com:443#D');
      expect(state.saveWarning, isNull);
      expect(state.storageWarning, allOf(contains('не прочитаны'), isNot(contains('не сохранены'))));
    });

    test('warning ends after a clean reload', () async {
      secrets.failReads = true;
      final state = newState(ProfileStore(secrets: secrets));
      await state.init();
      secrets.failReads = false;
      await state.load();
      expect(state.storageWarning, isNull);
      expect(state.profiles.map((p) => p.password), ['pw-a', 'pw-b']);
    });

    test('warning ends when every affected profile has been deleted', () async {
      secrets.failReads = true;
      final state = newState(ProfileStore(secrets: secrets));
      await state.init();
      secrets.failReads = false;
      await state.importText(linkC);
      expect(state.storageWarning, isNotNull);
      for (final p in state.profiles.where((p) => p.name != 'C').toList()) {
        await state.deleteProfile(p.id);
      }
      expect(state.storageWarning, isNull);
    });

    test('legacy plaintext that could not be migrated keeps its warning until it can be', () async {
      final legacy = [await _parse(linkA)];
      SharedPreferences.setMockInitialValues({'profiles.v1': jsonEncode(legacy.map((p) => p.toJson()).toList())});
      final fresh = MemorySecretStore()..failWrites = true;
      final state = newState(ProfileStore(secrets: fresh));
      await state.init();
      expect(state.storageWarning, contains('остаются в настройках'));
      fresh.failWrites = false;
      await state.importText(linkC); // saving writes A's credentials to the store too
      expect(state.storageWarning, isNull);
      expect(fresh.values, hasLength(2));
    });

    testWidgets('screen: the banner stays after another profile was imported successfully', (tester) async {
      secrets.failReads = true;
      final state = newState(ProfileStore(secrets: secrets));
      await tester.runAsync(state.init);
      secrets.failReads = false;
      await tester.pumpWidget(
        MaterialApp(
          home: ListenableBuilder(
            listenable: state,
            builder: (_, _) => ProfilesScreen(state: state),
          ),
        ),
      );
      expect(find.byKey(const Key('storage-warning')), findsOneWidget);
      await tester.tap(find.byTooltip('Ввести вручную'));
      await tester.pumpAndSettle();
      await tester.enterText(
        find.descendant(of: find.byType(AlertDialog), matching: find.byType(EditableText)),
        linkC,
      );
      await tester.tap(find.text('Добавить'));
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 30)));
      await tester.pumpAndSettle();
      expect(find.text('Добавлено профилей: 1'), findsOneWidget); // saved fine, not "unencrypted"
      expect(find.byKey(const Key('storage-warning')), findsOneWidget);
      expect(find.textContaining('не прочитаны'), findsOneWidget);
    });
  });
}

Future<Profile> _parse(String link) async => parseMany(link).profiles.single;
