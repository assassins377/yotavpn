import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:yotavpn/config/app_settings.dart';
import 'package:yotavpn/core/core_diagnostics.dart';
import 'package:yotavpn/core/core_service.dart';
import 'package:yotavpn/core/probe_config.dart';
import 'package:yotavpn/core/profile_probe.dart';
import 'package:yotavpn/core/smart_select.dart';
import 'package:yotavpn/platform/system_proxy.dart';
import 'package:yotavpn/profiles/link_parser.dart';
import 'package:yotavpn/profiles/profile.dart';
import 'package:yotavpn/profiles/profile_stats.dart';
import 'package:yotavpn/profiles/profile_store.dart';
import 'package:yotavpn/profiles/secret_store.dart';
import 'package:yotavpn/ui/app_state.dart';

final _now = DateTime.utc(2026, 6, 1, 12);

Profile _profile(
  String name, {
  String? id,
  String? subscriptionId,
  int? delayMs,
  int errors = 0,
  DateTime? checkedAt,
  DateTime? connectedAt,
  String? password,
  bool favorite = false,
}) {
  final parsed = parseLink('hy2://${password ?? 'pw-$name'}@${name.toLowerCase()}.example.com:443#$name');
  final json = parsed.toJson();
  if (id != null) json['id'] = id;
  if (subscriptionId != null) json['subscriptionId'] = subscriptionId;
  return Profile.fromJson(json).copyWith(
    favorite: favorite,
    delayMs: delayMs,
    checkedAt: checkedAt,
    connectedAt: connectedAt,
    consecutiveErrors: errors,
  );
}

ProfileStat _stat(
  Profile profile,
  ProfileCheckState state, {
  int? delayMs,
  int errors = 0,
  DateTime? checkedAt,
  DateTime? connectedAt,
  DateTime? startedAt,
}) {
  return ProfileStat(
    stamp: connectionStamp(profile),
    state: state,
    startedAt: startedAt ?? checkedAt ?? _now,
    delayMs: delayMs,
    checkedAt: checkedAt,
    connectedAt: connectedAt,
    consecutiveErrors: errors,
  );
}

class _Core extends CoreServiceBase {
  final started = <String>[];
  var stops = 0;
  var failStart = false;
  Completer<void>? startGate;

  @override
  int? diagnosticsPort = 9;

  @override
  Future<void> start(String configJson) async {
    started.add(configJson);
    setStatus(CoreStatus.starting);
    final gate = startGate;
    if (gate != null) await gate.future;
    if (failStart) {
      setStatus(CoreStatus.error);
      throw StateError('core');
    }
    setStatus(CoreStatus.running);
  }

  @override
  Future<void> stop() async {
    stops++;
    setStatus(CoreStatus.stopped);
  }

  @override
  Future<String> version() async => 'test';
}

class _Proxy implements SystemProxy {
  var enables = 0;
  var disables = 0;

  @override
  Future<void> enable(String host, int port) async => enables++;

  @override
  Future<void> disable() async => disables++;

  @override
  Future<bool> recoverStale() async => false;
}

class _Store extends ProfileStore {
  _Store() : super(secrets: MemorySecretStore());

  var profileSaves = 0;
  var statsSaves = 0;

  @override
  Future<void> saveProfiles(List<Profile> profiles) async {
    profileSaves++;
    await super.saveProfiles(profiles);
  }

  @override
  Future<void> saveStats(Map<String, ProfileStat> stats) async {
    statsSaves++;
    await super.saveStats(stats);
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUp(() => SharedPreferences.setMockInitialValues({}));

  group('rating stays on the current coefficients', () {
    test('an older success outranks a newer failure', () {
      final older = _profile(
        'Old',
        id: 'a',
        delayMs: 800,
        checkedAt: _now.subtract(const Duration(hours: 8)),
        connectedAt: _now.subtract(const Duration(hours: 10)),
        favorite: true,
      );
      final newer = _profile('New', id: 'b', delayMs: 5, checkedAt: _now, favorite: true);
      final plan = chooseSmartPlan(
        mode: SmartConnectMode.favorites,
        profiles: [newer, older],
        stats: {newer.id: _stat(newer, ProfileCheckState.unavailable, checkedAt: _now, errors: 1, delayMs: 5)},
        now: _now,
      );
      expect(plan.profile?.id, older.id);
    });

    test('eight consecutive errors fall behind a clean stale server', () {
      final burned = _profile('Burned', id: 'b', delayMs: 0, errors: 8, checkedAt: _now, favorite: true);
      final calm = _profile(
        'Calm',
        id: 'a',
        delayMs: 100,
        checkedAt: _now.subtract(const Duration(hours: 8)),
        favorite: true,
      );
      expect(smartScore(burned, ProfileCheckState.available, _now), 380000);
      expect(
        chooseSmartPlan(
          mode: SmartConnectMode.favorites,
          profiles: [burned, calm],
          stats: const {},
          now: _now,
        ).profile?.id,
        calm.id,
      );
      final tolerable = burned.copyWith(consecutiveErrors: 3);
      expect(
        chooseSmartPlan(
          mode: SmartConnectMode.favorites,
          profiles: [tolerable, calm],
          stats: const {},
          now: _now,
        ).profile?.id,
        tolerable.id,
      );
    });

    test('a server that recovered after a long outage is eligible again', () {
      final profile = _profile('Back', id: 'b', favorite: true, delayMs: 900, checkedAt: _now.subtract(const Duration(days: 2)));
      final broken = _stat(
        profile,
        ProfileCheckState.unavailable,
        delayMs: 900,
        errors: 6,
        checkedAt: _now.subtract(const Duration(days: 1)),
      );
      final recovered = nextStat(
        profile: profile,
        current: broken,
        outcome: ProfileCheckState.available,
        startedAt: _now,
        finishedAt: _now,
        delayMs: 40,
        stampAtStart: broken.stamp,
      );
      expect(recovered?.consecutiveErrors, 0);
      expect(recovered?.state, ProfileCheckState.available);
      final shown = applyStat(profile, recovered);
      final plan = chooseSmartPlan(
        mode: SmartConnectMode.favorites,
        profiles: [shown, _profile('Other', id: 'a', favorite: true)],
        stats: {shown.id: recovered!},
        now: _now,
      );
      expect(plan.profile?.id, shown.id);
    });

    test('every bad configuration yields an empty plan', () {
      final first = _profile('One', id: 'a', favorite: true);
      final second = _profile('Two', id: 'b', favorite: true);
      final plan = chooseSmartPlan(
        mode: SmartConnectMode.favorites,
        profiles: [first, second],
        stats: {
          first.id: _stat(first, ProfileCheckState.badConfig, checkedAt: _now),
          second.id: _stat(second, ProfileCheckState.badConfig, checkedAt: _now),
        },
        now: _now,
      );
      expect(plan.chain, isEmpty);
      expect(plan.explanation, 'Нет профиля с рабочей конфигурацией.');
    });

    test('stale results still produce an order', () {
      final first = _profile('A', id: 'a', delayMs: 50, checkedAt: _now.subtract(const Duration(hours: 9)), favorite: true);
      final second = _profile('B', id: 'b', delayMs: 50, checkedAt: _now.subtract(const Duration(hours: 9)), favorite: true);
      final plan = chooseSmartPlan(
        mode: SmartConnectMode.favorites,
        profiles: [second, first],
        stats: const {},
        now: _now,
      );
      expect(plan.chain.map((profile) => profile.id), ['a', 'b']);
      expect(plan.explanation, contains('устарел'));
    });

    test('a clock jump does not make a result look fresh', () {
      final profile = _profile('Node', id: 'n', delayMs: 20, checkedAt: _now, favorite: true);
      final stat = _stat(profile, ProfileCheckState.available, delayMs: 20, checkedAt: _now);
      expect(effectiveCheckState(profile, stat, _now.add(const Duration(hours: 7))), ProfileCheckState.stale);
      final future = _stat(profile, ProfileCheckState.available, delayMs: 20, checkedAt: _now.add(const Duration(hours: 1)));
      expect(effectiveCheckState(profile, future, _now), ProfileCheckState.stale);
      final ahead = profile.copyWith(connectedAt: _now.add(const Duration(hours: 5)));
      final recent = _profile('Recent', id: 'r', delayMs: 20, checkedAt: _now, connectedAt: _now, favorite: true);
      final plan = chooseSmartPlan(
        mode: SmartConnectMode.favorites,
        profiles: [ahead, recent],
        stats: const {},
        now: _now,
      );
      expect(plan.profile?.id, recent.id);
    });

    test('a subscription parameter change drops the stored delay', () {
      final profile = _profile('Node', id: 'n', password: 'before', delayMs: 1, checkedAt: _now, favorite: true);
      final stat = _stat(profile, ProfileCheckState.available, delayMs: 1, checkedAt: _now);
      final edited = Profile.fromJson(profile.toJson()..['password'] = 'after').copyWith(favorite: true, delayMs: 1, checkedAt: _now);
      expect(effectiveCheckState(edited, stat, _now), ProfileCheckState.unchecked);
      final stale = _profile(
        'Stale',
        id: 's',
        delayMs: 5000,
        checkedAt: _now.subtract(const Duration(hours: 8)),
        favorite: true,
      );
      final plan = chooseSmartPlan(
        mode: SmartConnectMode.favorites,
        profiles: [edited, stale],
        stats: {profile.id: stat},
        now: _now,
      );
      expect(plan.profile?.id, stale.id);
    });

    test('identical metrics keep the id order', () {
      final first = _profile('A', id: 'b', delayMs: 40, errors: 1, checkedAt: _now, favorite: true);
      final second = _profile('B', id: 'a', delayMs: 40, errors: 1, checkedAt: _now, favorite: true);
      final plan = chooseSmartPlan(
        mode: SmartConnectMode.favorites,
        profiles: [first, second],
        stats: const {},
        now: _now,
      );
      expect(plan.chain.map((profile) => profile.id), ['a', 'b']);
    });
  });

  group('tunnel probe classification', () {
    test('one live control page is enough', () {
      expect(
        classifyTunnelProbes(const [
          ControlProbe(succeeded: false, timedOut: true),
          ControlProbe(succeeded: true),
          ControlProbe(succeeded: false),
        ], dnsResolved: false),
        TunnelProbeKind.reachable,
      );
    });

    test('dns, timeout and a dead page stay distinct', () {
      const dead = [ControlProbe(succeeded: false), ControlProbe(succeeded: false), ControlProbe(succeeded: false)];
      expect(classifyTunnelProbes(dead, dnsResolved: false), TunnelProbeKind.dnsFailed);
      expect(classifyTunnelProbes(dead, dnsResolved: true), TunnelProbeKind.controlUnreachable);
      expect(
        classifyTunnelProbes(const [
          ControlProbe(succeeded: false, timedOut: true),
          ControlProbe(succeeded: false, timedOut: true),
        ], dnsResolved: true),
        TunnelProbeKind.timedOut,
      );
    });
  });

  group('probe session', () {
    test('the check config opens no local proxy', () {
      final profile = _profile('Alpha', id: 'a');
      final plan = buildProbePlan([profile], const AppSettings(), all: [profile]);
      final encoded = jsonEncode(plan.config);
      expect(plan.config!.containsKey('inbounds'), isFalse);
      expect(encoded, isNot(contains('47821')));
      expect(encoded, isNot(contains('0.0.0.0')));
      expect(encoded, isNot(contains('"tun"')));
      expect(encoded, isNot(contains('"mixed"')));
    });

    test('a local core startup failure preserves server health and leaves no session', () async {
      final core = _Core()..failStart = true;
      final proxy = _Proxy();
      final state = AppState(
        core: core,
        store: ProfileStore(secrets: MemorySecretStore()),
        systemProxy: proxy,
        diagnosticsEnabled: true,
        hasInternet: () async => true,
        clock: () => _now,
        measureTag: (_, _) async => 40,
      );
      addTearDown(state.dispose);
      await state.load();
      final profile = _profile('Alpha', id: 'a', password: 'secret-alpha');
      state.profiles = [profile];
      await state.updateSettings((current) => current.copyWith(mode: ConnectionMode.systemProxy));
      await state.checkServer(profile.id);
      expect(state.checkState(state.profiles.single), ProfileCheckState.unchecked);
      expect(state.profiles.single.consecutiveErrors, 0);
      expect(state.checkLimitation, contains('локальную проверку'));
      expect(state.profiles.single.delayMs, isNull);
      expect(state.checkingServers, isFalse);
      expect(state.isActive, isFalse);
      expect(core.currentStatus, isNot(CoreStatus.running));
      expect(proxy.enables, 0);
      expect(jsonEncode(jsonDecode(core.started.single)), isNot(contains('47821')));
    });

    test('cancel during core start does not record a server error', () async {
      final gate = Completer<void>();
      final core = _Core()..startGate = gate;
      final state = AppState(
        core: core,
        store: ProfileStore(secrets: MemorySecretStore()),
        systemProxy: _Proxy(),
        diagnosticsEnabled: true,
        hasInternet: () async => true,
        clock: () => _now,
        measureTag: (_, _) async => 40,
      );
      addTearDown(state.dispose);
      await state.load();
      state.profiles = [_profile('Alpha', id: 'a')];
      final pending = state.checkServer('a');
      for (var i = 0; i < 20 && core.started.isEmpty; i++) {
        await Future<void>.delayed(Duration.zero);
      }
      final stopping = state.cancelChecks();
      gate.complete();
      await stopping;
      await pending;
      expect(state.profiles.single.consecutiveErrors, 0);
      expect(state.profiles.single.delayMs, isNull);
      expect(state.checkingServers, isFalse);
      expect(core.currentStatus, CoreStatus.stopped);
      expect(core.stops, greaterThan(0));
    });

    test('shutdown during a check stops the core and does not touch the system proxy', () async {
      final gate = Completer<int>();
      final core = _Core();
      final proxy = _Proxy();
      final state = AppState(
        core: core,
        store: ProfileStore(secrets: MemorySecretStore()),
        systemProxy: proxy,
        diagnosticsEnabled: true,
        hasInternet: () async => true,
        clock: () => _now,
        measureTag: (_, _) => gate.future,
      );
      addTearDown(state.dispose);
      await state.load();
      state.profiles = [_profile('Alpha', id: 'a')];
      final pending = state.checkServer('a');
      for (var i = 0; i < 30 && core.currentStatus != CoreStatus.running; i++) {
        await Future<void>.delayed(Duration.zero);
      }
      expect(core.currentStatus, CoreStatus.running);
      final closing = state.shutdown();
      gate.complete(15);
      await closing;
      await pending;
      expect(state.profiles.single.consecutiveErrors, 0);
      expect(state.reconnecting, isFalse);
      expect(proxy.enables, 0);
      expect(core.currentStatus, CoreStatus.stopped);
      expect(core.stops, greaterThan(0));
      await Future<void>.delayed(const Duration(milliseconds: 50));
      expect(core.started, hasLength(1));
    });

    test('a mixed batch keeps previous results for local errors and saves real verdicts', () async {
      var secondRound = false;
      final state = AppState(
        core: _Core(),
        store: _Store(),
        systemProxy: _Proxy(),
        diagnosticsEnabled: true,
        hasInternet: () async => true,
        clock: () => _now,
        measureTag: (_, tag) async {
          if (!secondRound) return 17;
          if (tag == 'b0') throw const ProbeUnavailable();
          if (tag == 'b1') throw const TunnelProbeException(TunnelProbeKind.timedOut);
          return 8;
        },
      );
      addTearDown(state.dispose);
      await state.load();
      state.profiles = [for (var i = 0; i < 3; i++) _profile('N$i', id: 'n$i')];
      await state.checkProfiles(state.profiles);
      secondRound = true;
      await state.checkProfiles(state.profiles);
      expect(state.checkLimitation, contains('локальную проверку'));
      expect(state.profiles.map(state.checkState), [
        ProfileCheckState.available, ProfileCheckState.timeout, ProfileCheckState.available,
      ]);
      expect(state.profiles.map((p) => p.delayMs), [17, 17, 8]);
      expect(state.profiles.map((p) => p.consecutiveErrors), [0, 1, 0]);
    });

    test('a Clash API error is not stored as a delay', () async {
      final core = _Core();
      final proxy = _Proxy();
      final state = AppState(
        core: core,
        store: ProfileStore(secrets: MemorySecretStore()),
        systemProxy: proxy,
        diagnosticsEnabled: true,
        hasInternet: () async => true,
        clock: () => _now,
        measureTag: (_, _) async => throw StateError('clash'),
      );
      addTearDown(state.dispose);
      await state.load();
      state.profiles = [_profile('Alpha', id: 'a')];
      await state.checkServer('a');
      expect(state.checkState(state.profiles.single), ProfileCheckState.unchecked);
      expect(state.profiles.single.consecutiveErrors, 0);
      expect(state.checkLimitation, contains('локальную проверку'));
      expect(state.profiles.single.delayMs, isNull);
      expect(core.currentStatus, CoreStatus.stopped);
      expect(proxy.enables, 0);
      expect(proxy.disables, 0);
    });
  });

  group('mock resources', () {
    test('three check rounds save one stats batch per window and do not rewrite the catalog', () async {
      final store = _Store();
      var calls = 0;
      final state = AppState(
        core: _Core(),
        store: store,
        systemProxy: _Proxy(),
        diagnosticsEnabled: true,
        hasInternet: () async => true,
        clock: () => _now,
        measureTag: (_, _) async {
          calls++;
          return 7;
        },
      );
      addTearDown(state.dispose);
      await state.load();
      state.profiles = [for (var i = 0; i < 9; i++) _profile('N$i', id: 'n$i')];
      final catalogWrites = store.profileSaves;
      for (var round = 0; round < 3; round++) {
        await state.checkProfiles(state.profiles);
        expect(state.checkingServers, isFalse);
      }
      expect(calls, 27);
      expect(store.statsSaves, 9);
      expect(store.profileSaves, catalogWrites);
      expect(state.profiles.every((profile) => profile.delayMs == 7), isTrue);
    });

    test('one hundred mock connect and disconnect cycles end stopped', () async {
      final core = _Core();
      final proxy = _Proxy();
      final state = AppState(
        core: core,
        store: ProfileStore(secrets: MemorySecretStore()),
        systemProxy: proxy,
        hasInternet: () async => true,
        clock: () => _now,
      );
      addTearDown(state.dispose);
      await state.load();
      state.profiles = [_profile('Alpha', id: 'a')];
      state.selectedId = 'a';
      for (var i = 0; i < 100; i++) {
        await state.connect();
        await state.disconnect();
      }
      expect(core.started, hasLength(100));
      expect(core.stops, 100);
      expect(state.status, CoreStatus.stopped);
      expect(state.isActive, isFalse);
      expect(state.reconnecting, isFalse);
      expect(proxy.enables, 0);
    });

    test('a cancelled batch is not measured again', () async {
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
      final profiles = [for (var i = 0; i < 30; i++) _profile('N$i', id: 'n$i')];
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

    test('mock process RSS stays finite while a 4096-profile check runs', () async {
      // This is the test process, not a phone or a desktop install.
      final before = ProcessInfo.currentRss;
      var max = 0;
      final probe = ProfileProbe(
        parallelism: 3,
        measure: (batch, cancelled) async {
          if (batch.length > max) max = batch.length;
          return [
            for (final profile in batch)
              ProbeSample(
                id: profile.id,
                outcome: ProfileCheckState.available,
                startedAt: _now,
                stamp: connectionStamp(profile),
                delayMs: 1,
              ),
          ];
        },
      );
      final profiles = [for (var i = 0; i < 4096; i++) _profile('N$i', id: 'n$i')];
      await probe.check(profiles: profiles, apply: (_) async {});
      final after = ProcessInfo.currentRss;
      expect(max, lessThanOrEqualTo(3));
      expect(probe.running, isFalse);
      expect(before, greaterThan(0));
      expect(after, greaterThan(0));
      expect(after, lessThan(before + 512 * 1024 * 1024));
    });
  });
}
