import 'dart:async';
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:yotavpn/config/app_settings.dart';
import 'package:yotavpn/core/core_diagnostics.dart';
import 'package:yotavpn/core/core_service.dart';
import 'package:yotavpn/core/profile_probe.dart';
import 'package:yotavpn/core/smart_select.dart';
import 'package:yotavpn/platform/system_proxy.dart';
import 'package:yotavpn/profiles/link_parser.dart';
import 'package:yotavpn/profiles/profile.dart';
import 'package:yotavpn/profiles/profile_stats.dart';
import 'package:yotavpn/profiles/profile_store.dart';
import 'package:yotavpn/profiles/secret_store.dart';
import 'package:yotavpn/ui/app_state.dart';
import 'package:yotavpn/ui/home_screen.dart';
import 'package:yotavpn/ui/profiles_screen.dart';

class _Core extends CoreServiceBase {
  final started = <String>[];
  var succeed = 100;

  @override
  int? diagnosticsPort = 9;

  @override
  Future<void> start(String configJson) async {
    started.add(configJson);
    setStatus(CoreStatus.starting);
    if (succeed <= 0) {
      setStatus(CoreStatus.error);
      throw StateError('down');
    }
    succeed--;
    setStatus(CoreStatus.running);
  }

  @override
  Future<void> reconnect(String configJson) => start(configJson);

  @override
  Future<void> stop() async => setStatus(CoreStatus.stopped);

  @override
  Future<String> version() async => 'test';
}

class _StatsStore extends ProfileStore {
  _StatsStore() : super(secrets: MemorySecretStore());

  var profileSaves = 0;
  var failStats = false;

  @override
  Future<void> saveProfiles(List<Profile> profiles) async {
    profileSaves++;
    await super.saveProfiles(profiles);
  }

  @override
  Future<void> saveStats(Map<String, ProfileStat> stats) async {
    if (failStats) throw StateError('disk');
    await super.saveStats(stats);
  }
}

Profile _profile(
  String name, {
  String? id,
  String? subscriptionId,
  String? group,
  bool favorite = false,
  int? delayMs,
  int errors = 0,
  DateTime? checkedAt,
  DateTime? connectedAt,
  String? password,
}) {
  final parsed = parseLink('hy2://${password ?? 'pw-$name'}@${name.toLowerCase()}.example.com:443#$name');
  final json = parsed.toJson();
  if (id != null) json['id'] = id;
  if (subscriptionId != null) json['subscriptionId'] = subscriptionId;
  return Profile.fromJson(json).copyWith(
    customGroup: group,
    favorite: favorite,
    delayMs: delayMs,
    checkedAt: checkedAt,
    connectedAt: connectedAt,
    consecutiveErrors: errors,
  );
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final now = DateTime.utc(2026, 6, 1, 12);

  setUp(() => SharedPreferences.setMockInitialValues({}));

  group('ranking', () {
    test('an unstable low delay loses to a slower clean server', () {
      final fresh = now.subtract(const Duration(minutes: 5));
      final twitchy = _profile('Fast', id: 'b', delayMs: 20, errors: 3, checkedAt: fresh);
      final steady = _profile('Steady', id: 'a', delayMs: 400, checkedAt: fresh);
      final plan = chooseSmartPlan(
        mode: SmartConnectMode.favorites,
        profiles: [twitchy.copyWith(favorite: true), steady.copyWith(favorite: true)],
        stats: const {},
        now: now,
      );
      expect(plan.profile?.name, 'Steady');
      expect(plan.explanation, contains('не только минимальная задержка'));
      expect(plan.chain, hasLength(2));
    });

    test('a fresh server outranks a stale faster one and unchecked ties break by id', () {
      final fresh = _profile('Fresh', id: 'c', delayMs: 300, checkedAt: now.subtract(const Duration(minutes: 1)));
      final stale = _profile('Stale', id: 'b', delayMs: 10, checkedAt: now.subtract(const Duration(hours: 7)));
      final first = _profile('A', id: 'a');
      final second = _profile('B', id: 'd');
      final plan = chooseSmartPlan(
        mode: SmartConnectMode.favorites,
        profiles: [stale, second, fresh, first].map((profile) => profile.copyWith(favorite: true)).toList(),
        stats: const {},
        now: now,
      );
      expect(plan.chain.map((profile) => profile.name).take(2), ['Fresh', 'Stale']);
      final unchecked = chooseSmartPlan(
        mode: SmartConnectMode.favorites,
        profiles: [second.copyWith(favorite: true), first.copyWith(favorite: true)],
        stats: const {},
        now: now,
      );
      expect(unchecked.chain.map((profile) => profile.id), ['a', 'd']);
    });

    test('subscription mode does not mix sources, while a chosen group may', () {
      final left = _profile('Left', id: 'l', subscriptionId: 'sub-1', delayMs: 500, checkedAt: now);
      final right = _profile('Right', id: 'r', subscriptionId: 'sub-2', delayMs: 10, checkedAt: now);
      final onlyLeft = chooseSmartPlan(
        mode: SmartConnectMode.subscription,
        profiles: [left, right],
        stats: const {},
        now: now,
        subscriptionId: 'sub-1',
      );
      expect(onlyLeft.chain.map((profile) => profile.id), ['l']);
      final grouped = chooseSmartPlan(
        mode: SmartConnectMode.group,
        profiles: [left.copyWith(customGroup: 'eu'), right.copyWith(customGroup: 'eu')],
        stats: const {},
        now: now,
        group: 'eu',
      );
      expect(grouped.chain.map((profile) => profile.id), ['r', 'l']);
      expect(
        chooseSmartPlan(
          mode: SmartConnectMode.subscription,
          profiles: const [],
          stats: const {},
          now: now,
          subscriptionId: 'missing',
        ).explanation,
        contains('Нет профилей'),
      );
    });

    test('bad config is skipped when any other candidate exists, and the chain stops at 3', () {
      final profiles = [
        for (var i = 0; i < 5; i++) _profile('N$i', id: 'n$i', delayMs: 100 + i, checkedAt: now, favorite: true),
      ];
      final broken = _profile('Broken', id: 'z', favorite: true);
      final stats = {
        broken.id: ProfileStat(
          stamp: connectionStamp(broken),
          state: ProfileCheckState.badConfig,
          startedAt: now,
          checkedAt: now,
        ),
      };
      final plan = chooseSmartPlan(
        mode: SmartConnectMode.favorites,
        profiles: [...profiles, broken],
        stats: stats,
        now: now,
      );
      expect(plan.chain, hasLength(smartCandidateLimit));
      expect(plan.chain.map((profile) => profile.id), ['n0', 'n1', 'n2']);
    });

    test('a rename keeps the stamp and a new password drops the old verdict', () {
      final profile = _profile('Old', id: '1', password: 'secret-one', delayMs: 30, checkedAt: now);
      final renamed = profile.copyWith(name: 'New');
      final stat = ProfileStat(
        stamp: connectionStamp(profile),
        state: ProfileCheckState.available,
        startedAt: now,
        delayMs: 30,
        checkedAt: now,
        consecutiveErrors: 2,
      );
      expect(connectionStamp(renamed), connectionStamp(profile));
      expect(effectiveCheckState(renamed, stat, now), ProfileCheckState.available);
      final edited = Profile.fromJson(profile.toJson()..['password'] = 'secret-two');
      expect(effectiveCheckState(edited, stat, now), ProfileCheckState.unchecked);
      final stale = nextStat(
        profile: profile,
        current: stat,
        outcome: ProfileCheckState.available,
        startedAt: now.subtract(const Duration(hours: 1)),
        finishedAt: now,
        delayMs: 999,
        stampAtStart: stat.stamp,
      );
      expect(stale?.delayMs, 30);
    });

    test('cancel, offline and a manual gap are not server errors', () {
      final profile = _profile('Node', id: '1', delayMs: 40, checkedAt: now);
      final current = ProfileStat(
        stamp: connectionStamp(profile),
        state: ProfileCheckState.available,
        startedAt: now,
        delayMs: 40,
        checkedAt: now,
      );
      final offline = nextStat(
        profile: profile,
        current: current,
        outcome: ProfileCheckState.offline,
        startedAt: now.add(const Duration(seconds: 1)),
        finishedAt: now.add(const Duration(seconds: 2)),
        stampAtStart: current.stamp,
      );
      expect(offline?.consecutiveErrors, 0);
      expect(offline?.delayMs, 40);
      expect(
        nextStat(
          profile: profile,
          current: current,
          outcome: ProfileCheckState.checking,
          startedAt: now,
          finishedAt: now,
          stampAtStart: current.stamp,
        ),
        same(current),
      );
      final connected = recordConnection(profile, current, now);
      expect(connected.consecutiveErrors, 0);
      expect(connected.connectedAt, now);
      expect(connected.delayMs, 40);
    });
  });

  group('checks and failover', () {
    late bool online;
    late int calls;
    late int inFlight;
    late int maxInFlight;
    late _Core core;
    Completer<int>? gate;

    Future<AppState> open(List<Profile> profiles, {SmartConnectMode mode = SmartConnectMode.manual, _StatsStore? store}) async {
      online = true;
      calls = 0;
      inFlight = 0;
      maxInFlight = 0;
      gate = null;
      core = _Core();
      final state = AppState(
        core: core,
        store: store ?? ProfileStore(secrets: MemorySecretStore()),
        systemProxy: NoopSystemProxy(),
        diagnosticsEnabled: true,
        hasInternet: () async => online,
        clock: () => now,
        measureTag: (CoreDiagnostics diagnostics, String tag) {
          calls++;
          inFlight++;
          if (inFlight > maxInFlight) maxInFlight = inFlight;
          final pending = gate;
          inFlight--;
          if (pending != null) return pending.future;
          return Future<int>.value(40);
        },
      );
      addTearDown(state.dispose);
      await state.load();
      state.profiles = profiles;
      if (mode != SmartConnectMode.manual) {
        await state.updateSettings((current) => current.copyWith(smartMode: mode, smartGroup: 'eu', probeParallelism: 3));
      }
      return state;
    }

    test('init does not check servers, and a check uses the real outbound', () async {
      final profile = _profile('Alpha', id: 'a', password: 'secret-alpha');
      final state = await open(const []);
      await state.init();
      expect(calls, 0);
      expect(core.started, isEmpty);
      state.profiles = [profile];
      await state.checkServer(profile.id);
      expect(calls, 1);
      expect(state.checkState(state.profiles.single), ProfileCheckState.available);
      expect(state.profiles.single.delayMs, 40);
      final config = jsonDecode(core.started.single) as Map<String, dynamic>;
      expect(config['inbounds'], isNot(contains(containsPair('type', 'tun'))));
      expect((config['route'] as Map)['final'], 'direct');
      expect(jsonEncode(config['outbounds']), contains('alpha.example.com'));
      final saved = (await SharedPreferences.getInstance()).getString('profile-stats.v1')!;
      expect(saved, isNot(contains('secret-alpha')));
      expect(saved, contains('40'));
    });

    test('a busy tunnel measures only its own profile and says why', () async {
      final first = _profile('Alpha', id: 'a');
      final second = _profile('Beta', id: 'b');
      final state = await open([first, second]);
      await state.connect();
      final starts = core.started.length;
      await state.checkProfiles(state.profiles);
      expect(core.started, hasLength(starts));
      expect(state.checkState(state.profiles[1]), isNot(ProfileCheckState.available));
      expect(state.checkLimitation, contains('туннель'));
      expect(state.isActive, isTrue);
      expect(state.status, CoreStatus.running);
    });

    test('the user can cancel, and a late sample is not a failure', () async {
      final profile = _profile('Alpha', id: 'a');
      final state = await open([profile]);
      gate = Completer<int>();
      final pending = state.checkServer(profile.id);
      for (var i = 0; i < 20 && calls == 0; i++) {
        await Future<void>.delayed(Duration.zero);
      }
      expect(state.checkingServers, isTrue);
      expect(state.status, isNot(CoreStatus.running));
      expect(state.isActive, isFalse);
      final stopping = state.cancelChecks();
      gate!.complete(10);
      await stopping;
      await pending;
      expect(state.checkingServers, isFalse);
      expect(state.profiles.single.consecutiveErrors, 0);
      expect(state.profiles.single.delayMs, isNull);
    });

    test('no internet is offline, not a server failure, and a removed profile drops its sample', () async {
      final first = _profile('Alpha', id: 'a');
      final second = _profile('Beta', id: 'b');
      final state = await open([first, second]);
      online = false;
      await state.checkServer(first.id);
      expect(core.started, isEmpty);
      expect(state.checkState(state.profiles.first), ProfileCheckState.offline);
      expect(state.profiles.first.consecutiveErrors, 0);
      online = true;
      gate = Completer<int>();
      final pending = state.checkServer(second.id);
      await Future<void>.delayed(Duration.zero);
      state.profiles = [first];
      gate!.complete(12);
      await pending;
      expect(state.profiles.single.consecutiveErrors, 0);
      expect(state.profiles.single.delayMs, isNull);
    });

    test('a changed password ignores the sample and a newer result beats an older one', () async {
      final profile = _profile('Alpha', id: 'a', password: 'before');
      final state = await open([profile]);
      gate = Completer<int>();
      final pending = state.checkServer(profile.id);
      await Future<void>.delayed(Duration.zero);
      state.profiles = [Profile.fromJson(profile.toJson()..['password'] = 'after')];
      gate!.complete(15);
      await pending;
      expect(state.profiles.single.delayMs, isNull);
      expect(state.checkState(state.profiles.single), ProfileCheckState.unchecked);

      final kept = ProfileStat(
        stamp: connectionStamp(profile),
        state: ProfileCheckState.available,
        startedAt: now,
        delayMs: 20,
        checkedAt: now,
      );
      final older = nextStat(
        profile: profile,
        current: kept,
        outcome: ProfileCheckState.unavailable,
        startedAt: now.subtract(const Duration(minutes: 5)),
        finishedAt: now,
        stampAtStart: kept.stamp,
      );
      expect(older, same(kept));
    });

    test('a stats write failure keeps the memory result and does not rewrite every profile', () async {
      final store = _StatsStore()..failStats = true;
      final profile = _profile('Alpha', id: 'a', password: 'secret-alpha');
      final state = await open([profile], store: store);
      final saves = store.profileSaves;
      await state.checkServer(profile.id);
      expect(state.profiles.single.delayMs, 40);
      expect(state.statsSaveError, contains('статистику'));
      expect(store.profileSaves, saves);
    });

    test('manual connect stays on the selected profile and a repeated press starts once', () async {
      final slow = _profile('Slow', id: 's', delayMs: 900, checkedAt: now);
      final fast = _profile('Fast', id: 'f', delayMs: 10, checkedAt: now);
      final state = await open([slow, fast]);
      state.selectedId = slow.id;
      final first = state.connect();
      final second = state.connect();
      expect(identical(first, second), isTrue);
      await first;
      expect(state.activeProfile?.id, slow.id);
      expect(calls, 0);
      await state.disconnect();
      expect(state.profiles.firstWhere((profile) => profile.id == slow.id).consecutiveErrors, 0);
      expect(state.reconnecting, isFalse);
    });

    test('automatic connect uses a stored chain and does not change the manual selection', () async {
      final picked = _profile('Picked', id: 'p', group: 'eu', delayMs: 800, checkedAt: now);
      final better = _profile('Better', id: 'b', group: 'eu', delayMs: 50, checkedAt: now);
      final other = _profile('Other', id: 'o', subscriptionId: 'elsewhere', delayMs: 1, checkedAt: now);
      final state = await open([picked, better, other], mode: SmartConnectMode.group);
      state.selectedId = picked.id;
      await state.connect();
      expect(state.selectedId, picked.id);
      expect(state.activeProfile?.id, better.id);
      expect(calls, 0);
      expect(core.started, hasLength(1));
    });

    test('no internet refuses automatic connect without blaming a server', () async {
      final profile = _profile('Alpha', id: 'a', group: 'eu');
      final state = await open([profile], mode: SmartConnectMode.group);
      online = false;
      await state.connect();
      expect(core.started, isEmpty);
      expect(state.lastError, contains('интернет'));
      expect(state.profiles.single.consecutiveErrors, 0);
      expect(state.reconnecting, isFalse);
    });

    testWidgets('a dropped auto session retries the same server, then a backup, and then stops', (tester) async {
      final profiles = [
        _profile('A', id: 'a', group: 'eu', delayMs: 30, checkedAt: now),
        _profile('B', id: 'b', group: 'eu', delayMs: 40, checkedAt: now),
        _profile('C', id: 'c', group: 'eu', delayMs: 50, checkedAt: now),
        _profile('D', id: 'd', group: 'eu', delayMs: 60, checkedAt: now),
      ];
      final state = await open(profiles, mode: SmartConnectMode.group);
      await state.connect();
      expect(state.activeProfile?.id, 'a');
      core.succeed = 0;
      core.setStatus(CoreStatus.error);
      await tester.pump();
      expect(state.reconnecting, isTrue);
      await tester.pump(const Duration(seconds: 2));
      await tester.pump();
      await tester.pump(const Duration(seconds: 2));
      await tester.pump();
      await tester.pump(const Duration(seconds: 2));
      await tester.pump();
      expect(state.reconnecting, isFalse);
      expect(state.recoveryExhausted, isTrue);
      expect(state.failoverReason, contains('не переведено на прямое'));
      expect(state.failoverReason, contains('Kill Switch'));
      expect(state.profiles.every((profile) => profile.consecutiveErrors == 0), isTrue);
      await tester.pumpWidget(MaterialApp(home: Scaffold(body: HomeScreen(state: state, onOpenProfiles: () {}))));
      expect(find.byKey(const Key('failover-reason')), findsOneWidget);
      expect(find.text('Подключено'), findsNothing);
    });

    testWidgets('offline recovery waits and then retries the same server', (tester) async {
      final profiles = [
        _profile('A', id: 'a', group: 'eu', delayMs: 30, checkedAt: now),
        _profile('B', id: 'b', group: 'eu', delayMs: 40, checkedAt: now),
      ];
      final state = await open(profiles, mode: SmartConnectMode.group);
      await state.connect();
      online = false;
      core.setStatus(CoreStatus.error);
      await tester.pump(const Duration(seconds: 2));
      await tester.pump();
      expect(state.activeProfile?.id, isNot('b'));
      expect(state.failoverReason, contains('интернет'));
      online = true;
      await tester.pump(const Duration(seconds: 15));
      await tester.pump();
      expect(state.activeProfile?.id, 'a');
      expect(state.profiles.firstWhere((profile) => profile.id == 'a').consecutiveErrors, 0);
    });

    testWidgets('one dead control page restarts the same server and then stops restarting it', (tester) async {
      final profiles = [
        _profile('A', id: 'a', group: 'eu', delayMs: 30, checkedAt: now),
        _profile('B', id: 'b', group: 'eu', delayMs: 400, checkedAt: now),
      ];
      var healthy = true;
      final localCore = _Core();
      final local = AppState(
        core: localCore,
        store: ProfileStore(secrets: MemorySecretStore()),
        systemProxy: NoopSystemProxy(),
        diagnosticsEnabled: true,
        hasInternet: () async => true,
        clock: () => now,
        measureConnection: (_) async {
          if (!healthy) throw TimeoutException('page');
          return 30;
        },
        measureTag: (_, _) async => 30,
      );
      addTearDown(local.dispose);
      await local.load();
      local.profiles = profiles;
      await local.updateSettings((current) => current.copyWith(smartMode: SmartConnectMode.group, smartGroup: 'eu'));
      await local.connect();
      await local.checkConnection();
      healthy = false;
      await local.checkConnection();
      expect(local.reconnecting, isFalse);
      await tester.pump(const Duration(seconds: 5));
      expect(local.reconnecting, isTrue);
      await tester.pump(const Duration(seconds: 2));
      await tester.pump();
      expect(local.activeProfile?.id, 'a');
      await tester.pump(const Duration(seconds: 5));
      await tester.pump(const Duration(seconds: 5));
      expect(local.activeProfile?.id, 'a');
      expect(local.failoverReason, contains('Контрольный сайт'));
      expect(local.reconnecting, isFalse);
    });

    test('parallel checks stay at the configured width', () async {
      final profiles = [for (var i = 0; i < 7; i++) _profile('N$i', id: 'n$i', group: 'eu')];
      var current = 0;
      var seen = 0;
      final local = AppState(
        core: _Core(),
        store: ProfileStore(secrets: MemorySecretStore()),
        systemProxy: NoopSystemProxy(),
        diagnosticsEnabled: true,
        hasInternet: () async => true,
        clock: () => now,
        measureTag: (_, _) async {
          current++;
          if (current > seen) seen = current;
          await Future<void>.delayed(const Duration(milliseconds: 20));
          current--;
          return 5;
        },
      );
      addTearDown(local.dispose);
      await local.load();
      local.profiles = profiles;
      await local.updateSettings((current) => current.copyWith(probeParallelism: 3));
      await local.checkProfiles(profiles);
      expect(seen, lessThanOrEqualTo(3));
      expect(local.profiles.every((profile) => profile.delayMs == 5), isTrue);
    });
  });

  group('mock scale', () {
    Future<void> runSize(int count) async {
      var max = 0;
      var inFlight = 0;
      final profiles = [for (var i = 0; i < count; i++) _profile('N$i', id: 'id$i')];
      final probe = ProfileProbe(
        parallelism: 3,
        measure: (batch, cancelled) async {
          inFlight += batch.length;
          if (inFlight > max) max = inFlight;
          inFlight -= batch.length;
          return [
            for (final profile in batch)
              ProbeSample(
                id: profile.id,
                outcome: ProfileCheckState.available,
                startedAt: now,
                stamp: connectionStamp(profile),
                delayMs: 1,
              ),
          ];
        },
      );
      final started = DateTime.now();
      await probe.check(profiles: profiles, apply: (_) async {});
      expect(max, lessThanOrEqualTo(3));
      expect(probe.running, isFalse);
      expect(DateTime.now().difference(started).inSeconds, lessThan(5));
    }

    test('10, 100, 1000 and 4096 mock checks release the coordinator', () async {
      for (final count in [10, 100, 1000, 4096]) {
        await runSize(count);
      }
    });

    test('cancel stops the remaining mock batches', () async {
      final gate = Completer<void>();
      var calls = 0;
      final probe = ProfileProbe(
        parallelism: 3,
        measure: (batch, cancelled) async {
          calls++;
          await gate.future;
          return const [];
        },
      );
      final profiles = [for (var i = 0; i < 30; i++) _profile('N$i', id: 'id$i')];
      final pending = probe.check(profiles: profiles, apply: (_) async {});
      for (var i = 0; i < 20 && calls == 0; i++) {
        await Future<void>.delayed(Duration.zero);
      }
      final stopping = probe.cancel();
      gate.complete();
      await stopping;
      await pending;
      expect(calls, 1);
      expect(probe.running, isFalse);
    });

    testWidgets('a long profile list builds a frame without laying out every row', (tester) async {
      final state = AppState(
        core: _Core(),
        store: ProfileStore(secrets: MemorySecretStore()),
        systemProxy: NoopSystemProxy(),
        hasInternet: () async => true,
      );
      addTearDown(state.dispose);
      state.profiles = [for (var i = 0; i < 4096; i++) _profile('N$i', id: 'id$i')];
      final started = DateTime.now();
      await tester.pumpWidget(MaterialApp(home: ProfilesScreen(state: state)));
      await tester.pump();
      expect(DateTime.now().difference(started).inSeconds, lessThan(5));
      expect(find.text('N0'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });
  });

  testWidgets('home shows the mode, and settings keep smart mode out of the tunnel comparison', (tester) async {
    final state = AppState(
      core: _Core(),
      store: ProfileStore(secrets: MemorySecretStore()),
      systemProxy: NoopSystemProxy(),
      hasInternet: () async => true,
    );
    addTearDown(state.dispose);
    await state.load();
    expect(state.settings.sameConnectionAs(state.settings.copyWith(smartMode: SmartConnectMode.favorites)), isTrue);
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: HomeScreen(state: state, onOpenProfiles: () {}),
        ),
      ),
    );
    expect(find.text('Сервер: Вручную'), findsOneWidget);
    expect(find.text('Подключено'), findsNothing);
    expect(tester.takeException(), isNull);
  });
}
