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
  bool Function(String configJson)? reject;
  Completer<void>? startGate;
  bool lateStopOnReconnect = false;

  @override
  int? diagnosticsPort = 9;

  @override
  Future<void> start(String configJson) async {
    started.add(configJson);
    setStatus(CoreStatus.starting);
    final gate = startGate;
    if (gate != null) await gate.future;
    if ((reject?.call(configJson) ?? false) || succeed <= 0) {
      setStatus(CoreStatus.error);
      throw StateError('down');
    }
    succeed--;
    setStatus(CoreStatus.running);
  }

  @override
  Future<void> reconnect(String configJson) async {
    if (lateStopOnReconnect) {
      // The stop reply can arrive before events from the same operation.
      setStatus(CoreStatus.stopping);
      setStatus(CoreStatus.stopped);
      await Future<void>.delayed(Duration.zero);
    }
    await start(configJson);
  }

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

    test('experimental xhttp stays out of automatic choice until allowed', () {
      final plain = _profile('Plain', id: 'p', favorite: true, delayMs: 100, checkedAt: now);
      final xhttp = parseLink(
        'vless://11111111-2222-3333-4444-555555555555@x.example.com:443?type=xhttp&security=tls#X',
      ).copyWith(favorite: true);
      final blocked = chooseSmartPlan(
        mode: SmartConnectMode.favorites,
        profiles: [xhttp, plain],
        stats: const {},
        now: now,
      );
      expect(blocked.chain.map((profile) => profile.name), ['Plain']);
      final allowed = chooseSmartPlan(
        mode: SmartConnectMode.favorites,
        profiles: [xhttp, plain],
        stats: const {},
        now: now,
        allowExperimental: true,
      );
      expect(allowed.chain.map((profile) => profile.name), contains('X'));
      final only = chooseSmartPlan(
        mode: SmartConnectMode.favorites,
        profiles: [xhttp],
        stats: const {},
        now: now,
      );
      expect(only.chain, isEmpty);
      expect(only.explanation, 'Экспериментальные профили не выбираются автоматически.');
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

    Future<AppState> open(
      List<Profile> profiles, {
      SmartConnectMode mode = SmartConnectMode.manual,
      _StatsStore? store,
      DateTime Function()? clock,
      Future<bool> Function()? internet,
      Future<int> Function(CoreDiagnostics)? measure,
      bool Function(String configJson)? reject,
    }) async {
      online = true;
      calls = 0;
      inFlight = 0;
      maxInFlight = 0;
      gate = null;
      core = _Core()..reject = reject;
      final state = AppState(
        core: core,
        store: store ?? ProfileStore(secrets: MemorySecretStore()),
        systemProxy: NoopSystemProxy(),
        diagnosticsEnabled: true,
        hasInternet: internet ?? () async => online,
        clock: clock ?? () => now,
        measureConnection: measure ?? (_) async => 30,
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
      expect(config.containsKey('inbounds'), isFalse);
      expect(jsonEncode(config), isNot(contains('47821')));
      expect(jsonEncode(config), isNot(contains('0.0.0.0')));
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

    test('an unrelated measurement reuses rows until the catalog changes', () async {
      final hop = _profile('Hop', id: 'hop', password: 'initial');
      final exit = _profile('Exit', id: 'exit').copyWith(detourId: hop.id);
      final other = _profile('Other', id: 'other');
      final state = await open([exit, hop, other]);
      await state.checkServer(exit.id);
      final measured = state.profiles.first;
      expect(measured.delayMs, 40);
      await state.checkServer(other.id);
      expect(state.profiles.first, same(measured));
      expect(state.profiles.last.delayMs, 40);
      state.profiles = [measured, _profile('Hop', id: 'hop', password: 'changed'), other];
      await state.checkServer(other.id);
      expect(state.profiles.first.delayMs, isNull);
      expect(state.checkState(state.profiles.first), ProfileCheckState.unchecked);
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

    test('broken cascades skip two windows without starting an invalid core', () async {
      final profiles = [
        for (var i = 0; i < 6; i++)
          _profile('Broken$i', id: 'a$i', group: 'eu').copyWith(detourId: 'missing'),
        _profile('Working', id: 'b', group: 'eu'),
        _profile('Outside', id: 'c', group: 'other', checkedAt: now, delayMs: 1),
      ];
      final state = await open(profiles, mode: SmartConnectMode.group);
      await state.connect();
      expect(state.activeProfile?.id, 'b');
      expect(core.started, hasLength(1));
      expect(state.smartExplanation, contains('Working'));
      expect(state.smartExplanation, isNot(contains('Broken')));
    });

    test('invalid candidates still consume the bounded search windows', () async {
      final profiles = [
        for (var i = 0; i < smartGroupLimit * smartCandidateLimit; i++)
          _profile('Broken$i', id: 'a$i', group: 'eu').copyWith(detourId: 'missing'),
        _profile('OutsideBudget', id: 'b', group: 'eu'),
      ];
      final state = await open(profiles, mode: SmartConnectMode.group);
      await state.connect();
      expect(core.started, isEmpty);
      expect(state.lastError, isNotNull);
      expect(state.reconnecting, isFalse);
    });

    test('the first health measurement updates the active profile without another dial', () async {
      final state = await open([_profile('Alpha', id: 'a', group: 'eu')], mode: SmartConnectMode.group);
      await state.connect();
      expect(state.profiles.single.delayMs, isNull);
      await state.checkConnection();
      expect(state.profiles.single.delayMs, 30);
      expect(state.profiles.single.checkedAt, now);
      expect(core.started, hasLength(1));
      expect(calls, 0);
      await state.checkServer('a');
      expect(state.profiles.single.delayMs, 40);
      await state.checkConnection();
      expect(state.profiles.single.delayMs, 40);
      expect(core.started, hasLength(1));
    });

    test('changing a hop while a probe is in flight discards its delay', () async {
      final entry = _profile('Entry', id: 'entry');
      final exit = _profile('Exit', id: 'exit').copyWith(detourId: entry.id);
      final state = await open([exit, entry]);
      gate = Completer<int>();
      final pending = state.checkServer(exit.id);
      for (var i = 0; i < 20 && calls == 0; i++) {
        await Future<void>.delayed(Duration.zero);
      }
      expect(calls, 1);
      state.profiles = [exit, _profile('Entry', id: entry.id, password: 'changed')];
      gate!.complete(4);
      await pending;
      expect(state.profiles.first.delayMs, isNull);
      expect(state.checkState(state.profiles.first), ProfileCheckState.unchecked);
    });

    test('a changed cascade cannot inherit delay or errors from the old route', () {
      final exit = _profile('Exit', id: 'exit', delayMs: 42, checkedAt: now).copyWith(detourId: 'via');
      final old = _profile('Via', id: 'via', password: 'old');
      final changed = _profile('Via', id: 'via', password: 'new');
      final byId = {'via': changed};
      final previous = ProfileStat(
        stamp: connectionStamp(exit, byId: {'via': old}),
        state: ProfileCheckState.timeout, delayMs: 42, startedAt: now, consecutiveErrors: 3,
      );
      final next = nextStat(
        profile: exit, current: previous, byId: byId, outcome: ProfileCheckState.timeout,
        startedAt: now, finishedAt: now, stampAtStart: connectionStamp(exit, byId: byId),
      );
      expect(next!.delayMs, isNull);
      expect(next.consecutiveErrors, 1);
    });

    test('future connections never win by bonus or tie break', () {
      final future = _profile('Future', id: 'b', favorite: true, connectedAt: now.add(const Duration(minutes: 5)));
      final other = _profile('Other', id: 'a', favorite: true);
      expect(smartScore(future, ProfileCheckState.unchecked, now), smartScore(other, ProfileCheckState.unchecked, now));
      final plan = chooseSmartPlan(mode: SmartConnectMode.favorites, profiles: [future, other], stats: {}, now: now);
      expect(plan.profile?.id, 'a');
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

    testWidgets('a late stop event cannot erase a successfully started reserve', (tester) async {
      final state = await open([
        _profile('A', id: 'a', group: 'eu', delayMs: 20, checkedAt: now),
        _profile('B', id: 'b', group: 'eu', delayMs: 40, checkedAt: now),
      ], mode: SmartConnectMode.group);
      await state.connect();
      core.reject = (config) => config.contains('a.example.com');
      core.setStatus(CoreStatus.error);
      await tester.pump();
      await tester.pump(const Duration(seconds: 2));
      expect(state.effectiveProfile?.name, 'B');
      core.lateStopOnReconnect = true;
      await tester.pump(const Duration(seconds: 2));
      await tester.pump(const Duration(milliseconds: 1));
      expect(state.status, CoreStatus.running);
      expect(state.activeProfile?.name, 'B');
      expect(state.diagnostics, isNotNull);
      expect(state.reconnecting, isFalse);
      await state.checkConnection();
      expect(state.connectionDelayMs, 30);
      await state.shutdown();
    });

    testWidgets('a cancelled reconnect cannot reclaim the session after a late stop', (tester) async {
      final state = await open([_profile('A', group: 'eu')], mode: SmartConnectMode.group);
      await state.connect();
      core.lateStopOnReconnect = true;
      final gate = core.startGate = Completer<void>();
      core.setStatus(CoreStatus.error);
      await tester.pump();
      await tester.pump(const Duration(seconds: 2));
      await tester.pump(const Duration(milliseconds: 1));
      expect(core.started, hasLength(2));
      final disconnect = state.disconnect();
      gate.complete();
      await tester.pump();
      await disconnect;
      await tester.pump(const Duration(seconds: 10));
      expect(state.status, CoreStatus.stopped);
      expect(state.activeProfile, isNull);
      expect(state.diagnostics, isNull);
      expect(state.reconnecting, isFalse);
      expect(state.profiles.single.connectedAt, isNull);
      expect(core.started, hasLength(2));
      await state.shutdown();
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
      for (var step = 0; step < 3; step++) {
        await tester.pump(const Duration(seconds: 2));
        await tester.pump();
      }
      expect(state.recoveryExhausted, isFalse);
      expect(core.started.any((config) => config.contains('d.example.com')), isFalse);
      await tester.pump(const Duration(seconds: 2));
      await tester.pump();
      expect(core.started.any((config) => config.contains('d.example.com')), isTrue);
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

    testWidgets('a network switch during offline lookup rechecks once before waiting', (tester) async {
      final result = Completer<bool>();
      var lookups = 0;
      final state = await open(
        [_profile('A', id: 'a', group: 'eu')],
        mode: SmartConnectMode.group,
        internet: () async {
          if (++lookups == 2) return result.future;
          return true;
        },
      );
      await state.connect();
      core.setStatus(CoreStatus.error);
      await tester.pump();
      await tester.pump(const Duration(seconds: 2));
      expect(lookups, 2);
      await state.networkChanged();
      await state.networkChanged();
      result.complete(false);
      await tester.pump();
      expect(lookups, 3);
      expect(core.started, hasLength(2));
      expect(state.activeProfile?.id, 'a');
      await tester.pump(const Duration(seconds: 16));
      expect(core.started, hasLength(2));
      await state.shutdown();
    });

    testWidgets('disabling recovery during the connectivity lookup prevents a late dial', (tester) async {
      final result = Completer<bool>();
      var lookups = 0;
      final state = await open(
        [_profile('A', id: 'a', group: 'eu')],
        mode: SmartConnectMode.group,
        internet: () async => ++lookups == 1 ? true : result.future,
      );
      await state.connect();
      core.setStatus(CoreStatus.error);
      await tester.pump();
      await tester.pump(const Duration(seconds: 2));
      expect(lookups, 2);
      await state.updateSettings((s) => s.copyWith(autoReconnect: false));
      result.complete(true);
      await tester.pump();
      await tester.pump(const Duration(minutes: 1));
      expect(core.started, hasLength(1));
      expect(state.reconnecting, isFalse);
      expect(state.isActive, isFalse);
    });

    testWidgets('Smart Connect waits for traffic before claiming success', (tester) async {
      final profile = _profile('A', id: 'a', group: 'eu', errors: 2);
      var reachable = false;
      final state = await open(
        [profile],
        mode: SmartConnectMode.group,
        measure: (_) async {
          if (!reachable) throw const TunnelProbeException(TunnelProbeKind.controlUnreachable);
          return 31;
        },
      );
      await state.connect();
      await tester.pumpWidget(MaterialApp(home: Scaffold(body: HomeScreen(state: state, onOpenProfiles: () {}))));
      expect(find.text('Связь не подтверждена'), findsOneWidget);
      expect(find.text('Подключено'), findsNothing);
      await state.checkConnection();
      await tester.pump(const Duration(seconds: 5));
      expect(state.profiles.single.connectedAt, isNull);
      expect(state.profiles.single.consecutiveErrors, 2);
      expect(state.failoverReason, isNotNull);
      expect(state.reconnecting, isFalse);
      expect(core.started, hasLength(1));

      reachable = true;
      await state.networkChanged();
      await tester.pump();
      expect(find.text('Подключено'), findsOneWidget);
      expect(state.failoverReason, isNull);
      expect(state.profiles.single.connectedAt, now);
      expect(state.profiles.single.consecutiveErrors, 0);
      expect(state.profiles.single.delayMs, 31);
      expect(core.started, hasLength(1));
      await state.shutdown();
    });

    testWidgets('a cached success cannot label the current unverified profile as connected', (tester) async {
      final profile = _profile('A', group: 'eu', delayMs: 42, checkedAt: now);
      final state = await open([profile], mode: SmartConnectMode.group);
      await state.connect();
      await tester.pumpWidget(MaterialApp(home: ProfilesScreen(state: state)));
      expect(find.textContaining('Связь не подтверждена'), findsOneWidget);
      expect(find.textContaining('Подключено'), findsNothing);
      expect(find.textContaining('Доступен'), findsNothing);
      await state.checkConnection();
      await tester.pump();
      expect(find.textContaining('Подключено'), findsOneWidget);
      expect(find.textContaining('Связь не подтверждена'), findsNothing);
      await state.shutdown();
    });

    test('an idle profile probe does not confirm a Smart Connect session', () async {
      final state = await open([_profile('A', group: 'eu')], mode: SmartConnectMode.group);
      await state.checkProfiles(state.profiles);
      expect(state.profiles.single.delayMs, 40);
      expect(state.profiles.single.connectedAt, isNull);
      await state.connect();
      expect(state.smartConnectionUnconfirmed, isTrue);
      expect(state.profiles.single.connectedAt, isNull);
      await state.checkConnection();
      expect(state.smartConnectionUnconfirmed, isFalse);
      expect(state.profiles.single.connectedAt, now);
      await state.shutdown();
    });

    testWidgets('a dead control page does not replace a running server', (tester) async {
      final profiles = [
        _profile('A', id: 'a', group: 'eu', delayMs: 30, checkedAt: now),
        _profile('B', id: 'b', group: 'eu', delayMs: 400, checkedAt: now),
      ];
      var healthy = true;
      final localCore = _Core();
      var lookups = 0;
      final local = AppState(
        core: localCore,
        store: ProfileStore(secrets: MemorySecretStore()),
        systemProxy: NoopSystemProxy(),
        diagnosticsEnabled: true,
        hasInternet: () async {
          lookups++;
          return true;
        },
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
      final lookupsAfterConnect = lookups;
      await local.checkConnection();
      healthy = false;
      await local.checkConnection();
      expect(local.reconnecting, isFalse);
      await tester.pump(const Duration(seconds: 5));
      await tester.pump();
      expect(local.reconnecting, isFalse);
      expect(local.activeProfile?.id, 'a');
      expect(local.failoverReason, contains('не заменяем'));
      expect(localCore.started, hasLength(1));
      expect(lookups, lookupsAfterConnect);
      await tester.pump(const Duration(seconds: 45));
      expect(local.reconnecting, isFalse);
      expect(local.activeProfile?.id, 'a');
    });

    testWidgets('an empty subscription reaches the fourth profile and then stops', (tester) async {
      final profiles = [
        for (var i = 0; i < 100; i++)
          _profile(
            'N${i.toString().padLeft(3, '0')}',
            id: 'n${i.toString().padLeft(3, '0')}',
            subscriptionId: 'sub',
          ),
      ];
      final down = {'n000.example.com', 'n001.example.com', 'n002.example.com'};
      final state = await open(
        profiles,
        mode: SmartConnectMode.subscription,
        reject: (config) => down.any(config.contains),
      );
      await state.updateSettings((current) => current.copyWith(smartSubscriptionId: 'sub'));
      await state.connect();
      expect(state.activeProfile, isNull);
      for (var step = 0; step < 4; step++) {
        await tester.pump(const Duration(seconds: 2));
        await tester.pump();
      }
      expect(state.activeProfile?.id, 'n003');
      expect(state.reconnecting, isFalse);
      expect(core.started, hasLength(lessThanOrEqualTo(smartAttemptLimit)));
      expect(core.started.any((config) => config.contains('n004.example.com')), isFalse);
      expect(core.started.any((config) => config.contains('n099.example.com')), isFalse);
      expect(core.started.where((config) => config.contains('n000.example.com')), hasLength(2));
      expect(state.profiles.every((profile) => profile.consecutiveErrors == 0), isTrue);
    });

    testWidgets('the search keeps its subscription when the setting changes', (tester) async {
      final profiles = [
        for (var i = 0; i < 6; i++)
          _profile(
            'N${i.toString().padLeft(3, '0')}',
            id: 'n${i.toString().padLeft(3, '0')}',
            subscriptionId: 'sub-a',
          ),
        _profile('Best', id: 'best', subscriptionId: 'sub-b', delayMs: 1, checkedAt: now),
      ];
      final down = {'n000.example.com', 'n001.example.com', 'n002.example.com'};
      final state = await open(
        profiles,
        mode: SmartConnectMode.subscription,
        reject: (config) => down.any(config.contains),
      );
      await state.updateSettings((current) => current.copyWith(smartSubscriptionId: 'sub-a'));
      await state.connect();
      await state.updateSettings((current) => current.copyWith(smartSubscriptionId: 'sub-b'));
      for (var step = 0; step < 4; step++) {
        await tester.pump(const Duration(seconds: 2));
        await tester.pump();
      }
      expect(state.activeProfile?.id, 'n003');
      expect(core.started.any((config) => config.contains('best.example.com')), isFalse);
    });

    testWidgets('a moved clock stops the search without another start', (tester) async {
      var clock = now;
      final state = await open(
        [_profile('Alpha', id: 'a', group: 'eu')],
        mode: SmartConnectMode.group,
        clock: () => clock,
      );
      core.succeed = 0;
      await state.connect();
      expect(core.started, hasLength(1));
      clock = now.add(const Duration(minutes: 3));
      await tester.pump(const Duration(seconds: 2));
      await tester.pump();
      expect(state.recoveryExhausted, isTrue);
      expect(state.failoverReason, contains('Лимит попыток или времени'));
      expect(core.started, hasLength(1));
    });

    testWidgets('disconnect cancels the rest of the search', (tester) async {
      final state = await open(
        [_profile('Alpha', id: 'a', group: 'eu'), _profile('Beta', id: 'b', group: 'eu')],
        mode: SmartConnectMode.group,
      );
      core.succeed = 0;
      await state.connect();
      final starts = core.started.length;
      expect(state.reconnecting, isTrue);
      await state.disconnect();
      await tester.pump(const Duration(minutes: 1));
      expect(core.started, hasLength(starts));
      expect(state.reconnecting, isFalse);
    });

    testWidgets('failed candidates are not started again and the attempt count stays bounded', (tester) async {
      final profiles = [
        for (var i = 0; i < 100; i++)
          _profile(
            'N${i.toString().padLeft(3, '0')}',
            id: 'n${i.toString().padLeft(3, '0')}',
            subscriptionId: 'sub',
          ),
      ];
      final state = await open(profiles, mode: SmartConnectMode.subscription, reject: (_) => true);
      await state.updateSettings((current) => current.copyWith(smartSubscriptionId: 'sub'));
      await state.connect();
      for (var step = 0; step < 12; step++) {
        await tester.pump(const Duration(seconds: 2));
        await tester.pump();
        if (state.recoveryExhausted) break;
      }
      expect(state.recoveryExhausted, isTrue);
      expect(core.started.length, greaterThan(3));
      expect(core.started.length, lessThanOrEqualTo(smartAttemptLimit));
      expect(core.started.any((config) => config.contains('n009.example.com')), isFalse);
      final seen = <String>[];
      for (final config in core.started) {
        final id = RegExp(r'n\d\d\d').firstMatch(config)?.group(0);
        if (id != null) seen.add(id);
      }
      expect(seen.where((id) => id != 'n000').toSet().length, seen.where((id) => id != 'n000').length);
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
    expect(state.settings.sameConnectionAs(state.settings.copyWith(allowExperimentalCandidates: true)), isTrue);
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
