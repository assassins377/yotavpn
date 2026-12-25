import 'dart:async';
import 'dart:convert';

import 'dart:ui' show AppExitResponse;

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:yotavpn/config/app_settings.dart';
import 'package:yotavpn/core/core_service.dart';
import 'package:yotavpn/core/fake_core_service.dart';
import 'package:yotavpn/main.dart';
import 'package:yotavpn/platform/system_proxy.dart';
import 'package:yotavpn/profiles/profile_store.dart';
import 'package:yotavpn/profiles/secret_store.dart';
import 'package:yotavpn/profiles/subscription.dart';
import 'package:yotavpn/ui/app_state.dart';
import 'package:yotavpn/ui/profiles_screen.dart';

const _a = 'hy2://pw-a@a.example.com:443#A';
const _b = 'hy2://pw-b@b.example.com:443?obfs=salamander&obfs-password=obfs-b#B';
const _c = 'trojan://pw-c@c.example.com:443#C';

/// Secret store whose reads block until [release] — a slow keyring.
class GatedSecretStore extends MemorySecretStore {
  final gate = Completer<void>();
  int reads = 0;
  void release() => gate.complete();

  @override
  Future<String?> read(String key) async {
    reads++;
    await gate.future;
    return super.read(key);
  }
}

AppState _state(SecretStore secrets, {SystemProxy? proxy, CoreService? core}) => AppState(
  store: ProfileStore(secrets: secrets),
  core: core ?? FakeCoreService(delay: Duration.zero),
  systemProxy: proxy ?? NoopSystemProxy(),
);

/// Persists two profiles through a first "session" and returns their ids.
Future<List<String>> _seed(MemorySecretStore secrets) async {
  final s = _state(secrets);
  await s.load();
  await s.importText('$_a\n$_b');
  return s.profiles.map((p) => p.id).toList();
}

Map<String, dynamic> _secretsOf(MemorySecretStore m, String id) =>
    jsonDecode(m.values[ProfileStore.secretKey(id)]!) as Map<String, dynamic>;

class _RecordingProxy implements SystemProxy {
  final List<String> calls = [];
  @override
  Future<void> enable(String host, int port) async => calls.add('enable');
  @override
  Future<void> disable() async => calls.add('disable');
  @override
  Future<bool> recoverStale() async => false;
}

void main() {
  setUp(() => SharedPreferences.setMockInitialValues({}));

  group('startup race (finding 1)', () {
    test('importing while load() is pending keeps old profiles and their secrets', () async {
      final secrets = MemorySecretStore();
      final ids = await _seed(secrets);
      final prefsBefore = (await SharedPreferences.getInstance()).getString('profiles.v1');

      final slow = GatedSecretStore()..values.addAll(secrets.values);
      final state = _state(slow);
      final loading = state.load();
      expect(state.isLoadingProfiles, isTrue);
      expect(state.profiles, isEmpty); // the very situation of the bug

      final importing = state.importText(_c);
      await Future<void>.delayed(const Duration(milliseconds: 20));
      // Nothing may have been written while the list is still empty.
      expect((await SharedPreferences.getInstance()).getString('profiles.v1'), prefsBefore);
      expect(slow.values.keys, containsAll(ids.map(ProfileStore.secretKey)));

      slow.release();
      await loading;
      await importing;

      expect(state.isLoadingProfiles, isFalse);
      expect(state.profiles.map((p) => p.name), ['A', 'B', 'C']);
      expect(state.profiles[0].password, 'pw-a');
      expect(state.profiles[1].obfsPassword, 'obfs-b');
      for (final id in ids) {
        expect(slow.values.containsKey(ProfileStore.secretKey(id)), isTrue, reason: 'secret of $id was deleted');
      }
      expect(_secretsOf(slow, ids[0]), {'password': 'pw-a'});
      expect(slow.values, hasLength(3));
    });

    test('deleteProfile / setDetour / select / updateSettings also wait for the load', () async {
      final secrets = MemorySecretStore();
      final ids = await _seed(secrets);
      final slow = GatedSecretStore()..values.addAll(secrets.values);
      final state = _state(slow);
      final loading = state.load();
      final futures = [
        state.deleteProfile(ids[0]),
        state.select(ids[1]),
        state.updateSettings((_) => const AppSettings(proxyPort: 3456)),
        state.setDetour(ids[1], null),
      ];
      await Future<void>.delayed(const Duration(milliseconds: 20));
      expect(slow.values.keys, containsAll(ids.map(ProfileStore.secretKey)));
      slow.release();
      await loading;
      await Future.wait(futures);
      expect(state.profiles.map((p) => p.id), [ids[1]]);
      expect(slow.values.containsKey(ProfileStore.secretKey(ids[0])), isFalse);
      expect(_secretsOf(slow, ids[1])['password'], 'pw-b');
      expect(state.selectedId, ids[1]);
      expect(state.settings.proxyPort, 3456);
    });

    test('a mutation without any load() first starts and awaits the load', () async {
      final secrets = MemorySecretStore();
      final ids = await _seed(secrets);
      final state = _state(secrets);
      await state.importText(_c);
      expect(state.profiles.map((p) => p.name), ['A', 'B', 'C']);
      expect(secrets.values.keys, containsAll(ids.map(ProfileStore.secretKey)));
    });

    test('concurrent imports are serialized and lose nothing', () async {
      final secrets = MemorySecretStore();
      final state = _state(secrets);
      await state.init();
      await Future.wait([state.importText(_a), state.importText(_b), state.importText(_c)]);
      expect(state.profiles, hasLength(3));
      expect(secrets.values, hasLength(3));
      final reloaded = _state(secrets);
      await reloaded.load();
      expect(reloaded.profiles.map((p) => p.password), ['pw-a', 'pw-b', 'pw-c']);
    });

    test('a connect request during loading waits for the selected profile', () async {
      final secrets = MemorySecretStore();
      await _seed(secrets);
      final slow = GatedSecretStore()..values.addAll(secrets.values);
      final state = _state(slow);
      final init = state.init();
      final toggling = state.toggle();
      slow.release();
      await init;
      await toggling;
      expect(state.lastError, isNull);
      expect(state.isActive, isTrue);
    });

    test('init() is idempotent and a failing load is logged, not thrown, and blocks mutations', () async {
      SharedPreferences.setMockInitialValues({'profiles.v1': '{broken'});
      final state = _state(MemorySecretStore());
      await state.init();
      await state.init();
      expect(state.isLoadingProfiles, isFalse);
      expect(state.logs.where((l) => l.level == 'error'), hasLength(1));
      expect(state.hasProfilesLoadError, isTrue);
      // Unreadable stored data must not be overwritten by a new import.
      await expectLater(state.importText(_a), throwsA(isA<ProfilesUnavailableException>()));
      expect(state.profiles, isEmpty);
    });

    test('unreadable settings and subscriptions are kept and not replaced', () async {
      SharedPreferences.setMockInitialValues({
        'settings.v1': '{broken-settings',
        'subscriptions.v1': '{broken-subscriptions',
      });
      final state = _state(MemorySecretStore());
      await state.init();
      expect(state.settingsLoadError, isNotNull);
      expect(state.subscriptionsLoadFailed, isTrue);
      await expectLater(
        state.updateSettings((settings) => settings.copyWith(autoReconnect: false)),
        throwsA(isA<ProfilesUnavailableException>()),
      );
      await expectLater(state.addSubscription('https://example.com/sub'), throwsA(isA<SubscriptionException>()));
      final prefs = await SharedPreferences.getInstance();
      expect(prefs.getString('settings.v1'), '{broken-settings');
      expect(prefs.getString('subscriptions.v1'), '{broken-subscriptions');
    });

    testWidgets('profiles screen shows a spinner and disables add/delete while loading', (tester) async {
      final secrets = MemorySecretStore();
      await _seed(secrets);
      final slow = GatedSecretStore()..values.addAll(secrets.values);
      final state = _state(slow);
      final loading = state.load();
      await tester.pumpWidget(
        MaterialApp(
          home: ListenableBuilder(
            listenable: state,
            builder: (_, _) => ProfilesScreen(state: state),
          ),
        ),
      );
      expect(find.byKey(const Key('profiles-loading')), findsOneWidget);
      expect(find.text('Профилей пока нет.\nСкопируйте ссылку и нажмите «Вставить».'), findsNothing);
      for (final fab in tester.widgetList<FloatingActionButton>(find.byType(FloatingActionButton))) {
        expect(fab.onPressed, isNull);
      }
      slow.release();
      await loading;
      await tester.pump();
      expect(find.byKey(const Key('profiles-loading')), findsNothing);
      expect(find.text('A'), findsOneWidget);
      for (final fab in tester.widgetList<FloatingActionButton>(find.byType(FloatingActionButton))) {
        expect(fab.onPressed, isNotNull);
      }
    });
  });

  group('storage warning (finding 4)', () {
    test('load with unreadable storage exposes storageWarning, a later clean load clears it', () async {
      final secrets = MemorySecretStore();
      await _seed(secrets);
      secrets.failReads = true;
      final state = _state(secrets);
      await state.load();
      expect(state.storageWarning, isNotNull);
      expect(state.logs.where((l) => l.level == 'warn'), hasLength(1));
      secrets.failReads = false;
      await state.load();
      expect(state.storageWarning, isNull);
    });

    test('import with failing storage sets storageWarning; the next successful save clears it', () async {
      final secrets = MemorySecretStore()..failWrites = true;
      final state = _state(secrets);
      await state.load();
      await expectLater(state.importText(_a), throwsA(isA<ProfileStorageException>()));
      expect(state.storageWarning, contains('не сохранены'));
      await expectLater(state.importText(_b), throwsA(isA<ProfileStorageException>()));
      expect(state.profiles, isEmpty);
      expect(state.logs.where((l) => l.level == 'warn'), hasLength(1));
      secrets.failWrites = false;
      await state.importText('$_a\n$_b\n$_c');
      expect(state.storageWarning, isNull);
      expect(state.profiles, hasLength(3));
    });

    test('healthy storage never sets a warning', () async {
      final state = _state(MemorySecretStore());
      await state.load();
      await state.importText(_a);
      expect(state.storageWarning, isNull);
    });

    Future<void> pumpScreen(WidgetTester tester, AppState state) async {
      await tester.pumpWidget(
        MaterialApp(
          home: ListenableBuilder(
            listenable: state,
            builder: (_, _) => ProfilesScreen(state: state),
          ),
        ),
      );
    }

    testWidgets('banner is shown on load when storage is broken', (tester) async {
      final secrets = MemorySecretStore();
      await _seed(secrets);
      secrets.failReads = true;
      final state = _state(secrets);
      await state.load();
      await pumpScreen(tester, state);
      expect(find.byKey(const Key('storage-warning')), findsOneWidget);
      expect(find.textContaining('не прочитаны'), findsOneWidget);
    });

    testWidgets('no banner with healthy storage', (tester) async {
      final state = _state(MemorySecretStore());
      await state.load();
      await pumpScreen(tester, state);
      expect(find.byKey(const Key('storage-warning')), findsNothing);
    });

    Future<void> addManually(WidgetTester tester, String link) async {
      await tester.tap(find.byTooltip('Ввести вручную'));
      await tester.pumpAndSettle();
      await tester.enterText(find.byType(EditableText), link);
      await tester.tap(find.text('Добавить'));
      await tester.pumpAndSettle();
    }

    testWidgets('import with failing storage: banner appears and the SnackBar warns instead of plain success', (
      tester,
    ) async {
      final secrets = MemorySecretStore()..failWrites = true;
      final state = _state(secrets);
      await state.load();
      await pumpScreen(tester, state);
      expect(find.byKey(const Key('storage-warning')), findsNothing);
      await addManually(tester, _a);
      expect(find.byKey(const Key('storage-warning')), findsOneWidget);
      expect(find.textContaining('Изменения не сохранены'), findsNWidgets(2));
      expect(state.profiles, isEmpty);
      expect(find.text('Добавлено профилей: 1'), findsNothing);
    });

    testWidgets('import with healthy storage shows the plain success SnackBar', (tester) async {
      final state = _state(MemorySecretStore());
      await state.load();
      await pumpScreen(tester, state);
      await addManually(tester, _a);
      expect(find.text('Добавлено профилей: 1'), findsOneWidget);
      expect(find.byKey(const Key('storage-warning')), findsNothing);
    });
  });

  group('window close and unmount (finding 2)', () {
    // The fake core uses timers, so state interactions run in real async
    // (setup before the host is pumped, the exit request itself in runAsync).
    Future<void> connectInProxyMode(AppState state) async {
      await state.importText(_a);
      await state.updateSettings((s) => s.copyWith(mode: ConnectionMode.systemProxy));
      await state.toggle();
    }

    testWidgets('exit request restores the proxy and stops the core before exiting', (tester) async {
      final core = FakeCoreService(delay: Duration.zero);
      final proxy = _RecordingProxy();
      final state = _state(MemorySecretStore(), proxy: proxy, core: core);
      await tester.runAsync(() => connectInProxyMode(state));
      expect(core.currentStatus, CoreStatus.running);
      await tester.pumpWidget(YotaHost(stateFactory: () => state));
      final response = await tester.runAsync(() => tester.binding.handleRequestAppExit());
      expect(response, AppExitResponse.exit);
      expect(proxy.calls, ['enable', 'disable']);
      expect(core.currentStatus, CoreStatus.stopped);
    });

    testWidgets('exit never hangs: a stuck shutdown is cut off by the timeout', (tester) async {
      final proxy = _HangingProxy();
      final state = _state(MemorySecretStore(), proxy: proxy);
      await tester.runAsync(() => connectInProxyMode(state));
      proxy.hang = true;
      await tester.pumpWidget(YotaHost(stateFactory: () => state, exitTimeout: const Duration(milliseconds: 50)));
      final response = await tester.runAsync(() => tester.binding.handleRequestAppExit());
      expect(response, AppExitResponse.exit);
    });

    testWidgets('YotaHost starts init() and disposes the state (restoring the proxy) on unmount', (tester) async {
      final proxy = _RecordingProxy();
      final state = _state(MemorySecretStore(), proxy: proxy);
      await tester.runAsync(() => connectInProxyMode(state));
      await tester.pumpWidget(YotaHost(stateFactory: () => state));
      await tester.pumpWidget(const SizedBox());
      await tester.pump();
      expect(proxy.calls, ['enable', 'disable']);
      expect(() => state.addListener(() {}), throwsFlutterError); // disposed
    });

    testWidgets('YotaHost runs init(): loading flag stays set while storage is slow, then profiles appear', (
      tester,
    ) async {
      final seeded = MemorySecretStore();
      await tester.runAsync(() => _seed(seeded));
      final slow = GatedSecretStore()..values.addAll(seeded.values);
      final state = _state(slow);
      await tester.pumpWidget(YotaHost(stateFactory: () => state));
      expect(state.isLoadingProfiles, isTrue);
      slow.release();
      await tester.runAsync(() => state.init());
      await tester.pump();
      expect(state.isLoadingProfiles, isFalse);
      expect(state.profiles, hasLength(2));
    });
  });
}

class _HangingProxy extends _RecordingProxy {
  bool hang = false;
  @override
  Future<void> disable() => hang ? Completer<void>().future : super.disable();
}
