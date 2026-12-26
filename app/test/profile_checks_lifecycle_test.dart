import 'dart:async';
import 'dart:convert';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:yotavpn/config/app_settings.dart';
import 'package:yotavpn/core/android_core_service.dart';
import 'package:yotavpn/core/core_service.dart';
import 'package:yotavpn/core/fake_core_service.dart';
import 'package:yotavpn/platform/system_proxy.dart';
import 'package:yotavpn/profiles/link_parser.dart';
import 'package:yotavpn/profiles/profile_stats.dart';
import 'package:yotavpn/profiles/profile_store.dart';
import 'package:yotavpn/profiles/secret_store.dart';
import 'package:yotavpn/ui/app_state.dart';

import 'support.dart';

class _Desktop extends FakeCoreService {
  _Desktop() : super(delay: Duration.zero);
  int starts = 0;
  @override
  int get diagnosticsPort => 12345;
  @override
  Future<void> start(String configJson) {
    starts++;
    return super.start(configJson);
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUp(() => SharedPreferences.setMockInitialValues({}));
  final tags = <String>[];
  int lookups = 0;
  Future<AppState> ready(CoreService core) async {
    tags.clear();
    lookups = 0;
    final state = AppState(
      core: core,
      store: ProfileStore(secrets: MemorySecretStore()),
      isAndroid: core is AndroidCoreService,
      systemProxy: NoopSystemProxy(),
      diagnosticsEnabled: true,
      hasInternet: () async {
        lookups++;
        return true;
      },
      measureTag: (session, tag) async {
        tags.add(tag);
        return session.port == 12345 ? 24 : -1;
      },
    );
    addTearDown(() async {
      await state.shutdown();
      state.dispose();
      await core.dispose();
    });
    await state.init();
    await state.importText(linkA);
    await state.updateSettings((s) => s.copyWith(mode: ConnectionMode.systemProxy, autoReconnect: false));
    return state;
  }

  test('a check queued behind connect reuses the active session without a direct lookup', () async {
    final core = _Desktop();
    final state = await ready(core);
    await Future.wait([state.connect(), state.checkProfiles(state.profiles)]);
    expect(lookups, 0);
    expect(core.starts, 1);
    expect(tags, ['proxy']);
    expect(state.activeProfile?.id, state.profiles.single.id);
    expect(state.status, CoreStatus.running);
    expect(state.profiles.single.delayMs, 24);
  });

  test('connection-only verdict expires without fabricating a delay or check time', () {
    final p = parseLink(linkA);
    final now = DateTime.utc(2026, 1, 1);
    final saved = ProfileStat.fromJson(recordConnection(p, null, now).toJson());
    expect(saved.checkedAt, isNull);
    expect(saved.delayMs, isNull);
    expect(effectiveCheckState(p, saved, now), ProfileCheckState.available);
    expect(
      effectiveCheckState(p, saved, now.add(checkFreshness + const Duration(seconds: 1))),
      ProfileCheckState.stale,
    );
    expect(effectiveCheckState(p, saved, now.subtract(const Duration(seconds: 1))), ProfileCheckState.stale);
  });

  group('Android', () {
    const method = MethodChannel('io.yotavpn/core');
    const events = MethodChannel('io.yotavpn/core/events');
    final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    late List<MethodCall> commands;
    late Future<int> Function() port;
    setUp(() {
      commands = [];
      port = () async => 12345;
      messenger.setMockMethodCallHandler(events, (_) async => null);
      messenger.setMockMethodCallHandler(method, (call) async {
        commands.add(call);
        if (call.method == 'prepare') return true;
        if (call.method == 'startProbe') return port();
        return null;
      });
    });
    tearDown(() {
      messenger.setMockMethodCallHandler(method, null);
      messenger.setMockMethodCallHandler(events, null);
    });
    test('an accepted service request is not a successful connection', () async {
      final core = AndroidCoreService();
      final state = await ready(core);
      await state.connect();
      expect(core.currentStatus, CoreStatus.starting);
      expect(state.profiles.single.connectedAt, isNull);
      final config = jsonDecode(commands.last.arguments['config']);
      expect(config['inbounds'].first['type'], 'tun');
      core.setStatus(CoreStatus.error);
      await Future<void>.delayed(Duration.zero);
      expect(state.profiles.single.connectedAt, isNull);
      expect(state.checkState(state.profiles.single), ProfileCheckState.unchecked);
    });
    test('running records a connection only after the TUN is ready', () async {
      final core = AndroidCoreService();
      final state = await ready(core);
      await state.connect();
      expect(state.profiles.single.connectedAt, isNull);
      core.setStatus(CoreStatus.running);
      await Future<void>.delayed(Duration.zero);
      expect(state.profiles.single.connectedAt, isNotNull);
      expect(state.checkState(state.profiles.single), ProfileCheckState.available);
    });
    test('a stopped request cannot report success later', () async {
      final core = AndroidCoreService();
      final state = await ready(core);
      await state.connect();
      await state.disconnect();
      core.setStatus(CoreStatus.running);
      await Future<void>.delayed(Duration.zero);
      expect(state.profiles.single.connectedAt, isNull);
    });
    test('check waits for its own port and never starts or stops VpnService', () async {
      final core = AndroidCoreService();
      final state = await ready(core);
      final gate = Completer<int>();
      port = () => gate.future;
      final checking = state.checkProfiles(state.profiles);
      await waitFor(() => commands.isNotEmpty);
      expect(tags, isEmpty);
      expect(commands.single.method, 'startProbe');
      expect(jsonDecode(commands.single.arguments['config']), isNot(contains('inbounds')));
      gate.complete(12345);
      await checking;
      expect(tags, ['b0']);
      expect(commands.map((c) => c.method), ['startProbe', 'stopProbe']);
      expect(commands.last.arguments['id'], commands.first.arguments['id']);
      expect(state.profiles.single.delayMs, 24);
      expect(state.isActive, isFalse);
      expect(state.profiles.single.connectedAt, isNull);
    });
    for (final invalidPort in [0, 65536, null]) {
      test('unavailable local API ($invalidPort) leaves server statistics alone', () async {
        final core = AndroidCoreService();
        final state = await ready(core);
        port = () async => invalidPort ?? (throw PlatformException(code: 'PROBE'));
        await state.checkProfiles(state.profiles);
        expect(tags, isEmpty);
        expect(state.profiles.single.consecutiveErrors, 0);
        expect(state.checkState(state.profiles.single), ProfileCheckState.unchecked);
        expect(state.checkLimitation, contains('локальную проверку'));
        expect(commands.map((c) => c.method), ['startProbe', 'stopProbe']);
      });
    }
  });
}
