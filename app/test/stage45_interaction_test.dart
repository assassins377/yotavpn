import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:yotavpn/config/app_settings.dart';
import 'package:yotavpn/config/route_rule.dart';
import 'package:yotavpn/config/rule_set_store.dart';
import 'package:yotavpn/core/core_service.dart';
import 'package:yotavpn/core/fake_core_service.dart';
import 'package:yotavpn/platform/system_proxy.dart';
import 'package:yotavpn/profiles/profile_store.dart';
import 'package:yotavpn/profiles/secret_store.dart';
import 'package:yotavpn/profiles/subscription.dart';
import 'package:yotavpn/ui/app_state.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() => SharedPreferences.setMockInitialValues({}));

  AppState open({
    FakeCoreService? core,
    PrepareRuleSets? prepareRuleSets,
    Future<SubscriptionDocument> Function(Uri uri)? fetchSubscription,
    bool diagnosticsEnabled = false,
    Future<bool> Function()? hasInternet,
  }) {
    final state = AppState(
      core: core ?? FakeCoreService(delay: Duration.zero),
      store: ProfileStore(secrets: MemorySecretStore()),
      systemProxy: NoopSystemProxy(),
      diagnosticsEnabled: diagnosticsEnabled,
      prepareRuleSets: prepareRuleSets,
      fetchSubscription: fetchSubscription,
      hasInternet: hasInternet,
    );
    addTearDown(state.dispose);
    return state;
  }

  test('cancel during rule-set prepare does not start the core', () async {
    final entered = Completer<void>();
    final release = Completer<void>();
    final core = FakeCoreService(delay: Duration.zero);
    final state = open(
      core: core,
      prepareRuleSets: (settings, {required bool force}) async {
        if (!entered.isCompleted) entered.complete();
        await release.future;
        return const RuleSetPrepareResult(files: {r'geosite-youtube': r'C:\rules\geosite-youtube.srs'});
      },
    );
    await state.init();
    await state.importText('hy2://pw@a.example.com:443#A');
    await state.updateSettings(
      (current) => current.copyWith(
        routeMode: RouteMode.exclusions,
        categories: const [CategoryChoice(id: 'youtube', enabled: true, action: RouteAction.vpn)],
      ),
    );
    final pending = state.connect();
    await entered.future;
    final stopping = state.disconnect();
    release.complete();
    await pending.timeout(const Duration(seconds: 5));
    await stopping.timeout(const Duration(seconds: 5));
    expect(core.lastConfig, isNull);
    expect(state.status, CoreStatus.stopped);
  });

  test('deleting the active profile leaves the running tunnel on its last config', () async {
    final core = FakeCoreService(delay: Duration.zero);
    final state = open(core: core);
    await state.init();
    await state.importText('hy2://pw@a.example.com:443#A\nhy2://pw@b.example.com:443#B');
    await state.connect();
    final started = core.lastConfig;
    final active = state.selected!.id;
    expect(started, contains('a.example.com'));
    await state.deleteProfile(active);
    expect(state.profiles.any((profile) => profile.id == active), isFalse);
    expect(core.lastConfig, started);
    expect(state.status, CoreStatus.running);
  });

  test('a subscription refresh while connected keeps the old tunnel config', () async {
    var body = 'hy2://pw@old.example.com:443#Old';
    final core = FakeCoreService(delay: Duration.zero);
    final state = open(core: core, fetchSubscription: (_) async => SubscriptionDocument(body));
    await state.init();
    await state.addSubscription('https://updates.example.com/list');
    expect(state.profiles.single.server, 'old.example.com');
    await state.connect();
    final started = core.lastConfig;
    body = 'hy2://pw@new.example.com:443#New';
    await state.refreshSubscription(state.subscriptions.single.id);
    expect(state.profiles.single.server, 'new.example.com');
    expect(core.lastConfig, started);
    expect(started, contains('old.example.com'));
    expect(state.status, CoreStatus.running);
  });

  test('closing during a subscription refresh does not start the core', () async {
    final hold = Completer<SubscriptionDocument>();
    var holdNext = false;
    final core = FakeCoreService(delay: Duration.zero);
    final state = AppState(
      core: core,
      store: ProfileStore(secrets: MemorySecretStore()),
      systemProxy: NoopSystemProxy(),
      fetchSubscription: (_) {
        if (holdNext) return hold.future;
        return Future<SubscriptionDocument>.value(SubscriptionDocument('hy2://pw@old.example.com:443#Old'));
      },
    );
    await state.init();
    await state.addSubscription('https://updates.example.com/list');
    holdNext = true;
    final refresh = state.refreshSubscription(state.subscriptions.single.id);
    await Future<void>.delayed(Duration.zero);
    state.dispose();
    hold.complete(SubscriptionDocument('hy2://pw@x.example.com:443#X'));
    await refresh.timeout(const Duration(seconds: 5));
    expect(core.lastConfig, isNull);
    expect(state.status, CoreStatus.stopped);
  });

  test('a check started immediately before connect both finish with the tunnel up', () async {
    final core = FakeCoreService(delay: Duration.zero);
    final state = open(core: core, diagnosticsEnabled: true, hasInternet: () async => true);
    await state.init();
    await state.importText('hy2://pw@a.example.com:443#A');
    final check = state.checkProfiles(state.profiles);
    await Future<void>.delayed(Duration.zero);
    final connect = state.connect();
    await Future.wait([check, connect]).timeout(const Duration(seconds: 5));
    expect(state.status, CoreStatus.running);
    expect(core.lastConfig, isNotNull);
  });

  test('closing during a server check does not leave the core running', () async {
    final online = Completer<bool>();
    final core = FakeCoreService(delay: Duration.zero);
    final state = AppState(
      core: core,
      store: ProfileStore(secrets: MemorySecretStore()),
      systemProxy: NoopSystemProxy(),
      diagnosticsEnabled: true,
      hasInternet: () => online.future,
    );
    await state.init();
    await state.importText('hy2://pw@a.example.com:443#A');
    final check = state.checkProfiles(state.profiles);
    await Future<void>.delayed(Duration.zero);
    state.dispose();
    online.complete(true);
    await check.timeout(const Duration(seconds: 5));
    expect(core.lastConfig, isNull);
  });

  test('a missing rule-set during favorites failover does not move traffic to direct', () async {
    final core = FakeCoreService(delay: Duration.zero);
    var attempted = false;
    final state = open(
      hasInternet: () async => true,
      core: core,
      prepareRuleSets: (settings, {required bool force}) async {
        attempted = true;
        throw RuleSetUnavailable('Список «geosite-ru» не скачан. Маршрут не заменён на «напрямую», подключение не запущено.');
      },
    );
    await state.init();
    await state.importText('hy2://pw@a.example.com:443#A\nhy2://pw@b.example.com:443#B');
    final selected = state.selected!.id;
    for (final item in state.profiles) {
      await state.updateProfile(item.id, favorite: true);
    }
    await state.updateSettings(
      (current) => current.copyWith(routeMode: RouteMode.exclusions, ruDirect: true, smartMode: SmartConnectMode.favorites),
    );
    await state.connect();
    expect(attempted, isTrue);
    expect(core.lastConfig, isNull);
    expect(state.status, CoreStatus.stopped);
    expect(state.selected!.id, selected);
    expect(state.lastError, contains('напрямую'));
  });
}
