import 'dart:async';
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

import 'support.dart';

/// Fake core whose start() blocks until [release] — lets a test change
/// settings while a connect is in flight.
class GatedCore extends FakeCoreService {
  GatedCore() : super(delay: Duration.zero);
  final _gate = Completer<void>();
  final entered = Completer<void>();
  int stops = 0;

  void release() => _gate.complete();

  @override
  Future<void> start(String configJson) async {
    setStatus(CoreStatus.starting);
    jsonDecode(configJson);
    lastConfig = configJson;
    if (!entered.isCompleted) entered.complete();
    await _gate.future;
    addLog('info', 'fake: started');
    setStatus(CoreStatus.running);
  }

  @override
  Future<void> stop() async {
    stops++;
    await super.stop();
  }
}

/// System proxy that records enable(host, port) / disable() calls.
class RecordingProxy implements SystemProxy {
  final enabledWith = <(String, int)>[];
  int disables = 0;
  Object? enableError;
  Object? disableError;

  @override
  Future<void> enable(String host, int port) async {
    if (enableError != null) throw enableError!;
    enabledWith.add((host, port));
  }

  @override
  Future<void> disable() async {
    disables++;
    if (disableError != null) throw disableError!;
  }

  @override
  Future<bool> recoverStale() async => false;
}

Map<String, dynamic> _config(GatedCore c) => jsonDecode(c.lastConfig!) as Map<String, dynamic>;

List<String> _inboundTypes(GatedCore c) =>
    (_config(c)['inbounds'] as List).map((i) => (i as Map)['type'] as String).toList();

int? _mixedPort(GatedCore c) {
  for (final i in (_config(c)['inbounds'] as List).cast<Map>()) {
    if (i['type'] == 'mixed') return i['listen_port'] as int;
  }
  return null;
}

Future<(AppState, GatedCore, RecordingProxy)> _ready(ConnectionMode mode) async {
  final core = GatedCore();
  final proxy = RecordingProxy();
  final s = newState(
    ProfileStore(secrets: MemorySecretStore()),
    core: core,
    proxy: proxy,
  );
  await s.init();
  await s.importText(linkA);
  await s.updateSettings((c) => c.copyWith(mode: mode));
  return (s, core, proxy);
}

/// Starts connect() and waits until the core's start() is blocked mid-connect.
Future<void> _waitStartBlocked(GatedCore core) async {
  await core.entered.future;
}

void main() {
  setUp(() => SharedPreferences.setMockInitialValues({}));

  group('proxy cleanup after unexpected core loss', () {
    for (final status in [CoreStatus.error, CoreStatus.stopped]) {
      test('$status restores once with retries disabled and leaves the next connection intact', () async {
        final (state, core, proxy) = await _ready(ConnectionMode.systemProxy);
        addTearDown(state.dispose);
        core.release();
        await state.connect();
        await state.updateSettings((s) => s.copyWith(autoReconnect: false));
        expect(proxy.disables, 0);
        core.setStatus(status);
        await waitFor(() => proxy.disables == 1);
        expect(state.reconnecting, isFalse);
        expect(state.status, status);
        expect(core.stops, 0);
        await state.connect();
        expect(state.isActive, isTrue);
        expect(proxy.enabledWith, hasLength(2));
        expect(proxy.disables, 1);
        await state.disconnect();
        expect(proxy.disables, 2);
      });
    }

    test('turning off a pending retry also restores the proxy', () async {
      final (state, core, proxy) = await _ready(ConnectionMode.systemProxy);
      addTearDown(state.dispose);
      core.release();
      await state.connect();
      core.setStatus(CoreStatus.error);
      await waitFor(() => state.reconnecting);
      expect(proxy.disables, 0);
      await state.updateSettings((s) => s.copyWith(autoReconnect: false));
      await waitFor(() => proxy.disables == 1);
      expect(state.reconnecting, isFalse);
    });

    test('loss while enabling the proxy rolls it back after enable finishes', () async {
      final proxy = ControlledProxy();
      final core = FakeCoreService(delay: Duration.zero);
      final state = newState(ProfileStore(secrets: MemorySecretStore()), proxy: proxy, core: core);
      addTearDown(state.dispose);
      await state.init();
      await state.importText(linkA);
      await state.updateSettings((s) => s.copyWith(mode: ConnectionMode.systemProxy, autoReconnect: false));
      final connecting = state.connect();
      await waitFor(() => proxy.calls.isNotEmpty);
      core.setStatus(CoreStatus.error);
      await waitFor(() => state.status == CoreStatus.error);
      proxy.enableGate.complete();
      await connecting;
      await waitFor(() => proxy.calls.contains('disable'));
      expect(proxy.calls, ['enable:start', 'enable:done', 'disable']);
      expect(proxy.enabled, isFalse);
    });

    test('failed cleanup is logged and retried on shutdown', () async {
      final (state, core, proxy) = await _ready(ConnectionMode.systemProxy);
      addTearDown(state.dispose);
      core.release();
      await state.updateSettings((s) => s.copyWith(autoReconnect: false));
      await state.connect();
      proxy.disableError = StateError('rollback denied');
      core.setStatus(CoreStatus.error);
      await waitFor(() => state.logs.any((line) => line.message.contains('rollback denied')));
      expect(proxy.disables, 1);
      proxy.disableError = null;
      await state.shutdown();
      expect(proxy.disables, 2);
    });
  });

  test('failed proxy rollback is retried on shutdown', () async {
    final (s, core, proxy) = await _ready(ConnectionMode.systemProxy);
    proxy.enableError = StateError('enable denied');
    proxy.disableError = StateError('restore denied');
    final connect = s.connect();
    await _waitStartBlocked(core);
    core.release();
    await connect;

    expect(s.lastError, contains('enable denied'));
    expect(s.logs.any((line) => line.message.contains('restore denied')), isTrue);
    expect(core.currentStatus, CoreStatus.stopped);
    expect(proxy.disables, 1);

    proxy.disableError = null;
    await s.shutdown();
    expect(proxy.disables, 2);
  });

  group('settings changed while connecting use the snapshot taken at connect start', () {
    test('system proxy -> TUN mid-connect: proxy is enabled, active mode stays system proxy', () async {
      final (s, core, proxy) = await _ready(ConnectionMode.systemProxy);
      final connect = s.connect();
      await _waitStartBlocked(core);
      await s.updateSettings((c) => c.copyWith(mode: ConnectionMode.tun));
      expect(s.settings.mode, ConnectionMode.tun);
      core.release();
      await connect;

      expect(_inboundTypes(core), contains('mixed'));
      expect(proxy.enabledWith, [('127.0.0.1', 2080)]);
      expect(s.isActive, isTrue);
      expect(s.activeSettings!.mode, ConnectionMode.systemProxy);
      expect(s.effectiveSettings.mode, ConnectionMode.systemProxy);
      expect(s.reconnectNeeded, isTrue);

      await s.disconnect();
      expect(proxy.disables, greaterThanOrEqualTo(1));
      expect(s.activeSettings, isNull);
    });

    test('TUN -> system proxy mid-connect: proxy is NOT enabled, active mode stays TUN', () async {
      final (s, core, proxy) = await _ready(ConnectionMode.tun);
      final connect = s.connect();
      await _waitStartBlocked(core);
      await s.updateSettings((c) => c.copyWith(mode: ConnectionMode.systemProxy));
      expect(s.settings.mode, ConnectionMode.systemProxy);
      core.release();
      await connect;

      expect(_inboundTypes(core), contains('tun'));
      expect(_inboundTypes(core), isNot(contains('mixed')));
      expect(proxy.enabledWith, isEmpty);
      expect(s.isActive, isTrue);
      expect(s.activeSettings!.mode, ConnectionMode.tun);
      expect(s.effectiveSettings.mode, ConnectionMode.tun);
      expect(s.reconnectNeeded, isTrue);

      await s.disconnect();
      expect(s.activeSettings, isNull);
    });

    test('changing the proxy port mid-connect: proxy is enabled on the port the core listens on', () async {
      final (s, core, proxy) = await _ready(ConnectionMode.systemProxy);
      final connect = s.connect();
      await _waitStartBlocked(core);
      // copyWith cannot change proxyPort; replace the settings object instead.
      await s.updateSettings((_) => const AppSettings(mode: ConnectionMode.systemProxy, proxyPort: 3456));
      expect(s.settings.proxyPort, 3456);
      core.release();
      await connect;

      expect(_mixedPort(core), 2080);
      expect(proxy.enabledWith, [('127.0.0.1', 2080)]);
      expect(s.activeSettings!.proxyPort, 2080);
      expect(s.reconnectNeeded, isTrue);
    });

    test('switching mode back and forth mid-connect ends without a reconnect note', () async {
      final (s, core, proxy) = await _ready(ConnectionMode.systemProxy);
      final connect = s.connect();
      await _waitStartBlocked(core);
      await s.updateSettings((c) => c.copyWith(mode: ConnectionMode.tun));
      await s.updateSettings((c) => c.copyWith(mode: ConnectionMode.systemProxy));
      core.release();
      await connect;
      expect(proxy.enabledWith, [('127.0.0.1', 2080)]);
      expect(s.activeSettings!.mode, ConnectionMode.systemProxy);
      expect(s.reconnectNeeded, isFalse);
    });

    test('enable() failing after a mid-connect switch to TUN rolls back the started connection', () async {
      final (s, core, proxy) = await _ready(ConnectionMode.systemProxy);
      proxy.enableError = StateError('denied');
      final connect = s.connect();
      await _waitStartBlocked(core);
      await s.updateSettings((c) => c.copyWith(mode: ConnectionMode.tun));
      core.release();
      await connect;
      expect(s.lastError, contains('системный прокси'));
      expect(core.stops, 1);
      expect(proxy.disables, 1);
      expect(s.activeSettings, isNull);
    });

    test('disconnect during start after switching to system proxy never enables the proxy', () async {
      final (s, core, proxy) = await _ready(ConnectionMode.tun);
      final connect = s.connect();
      await _waitStartBlocked(core);
      await s.updateSettings((c) => c.copyWith(mode: ConnectionMode.systemProxy));
      final disconnect = s.disconnect();
      core.release();
      await Future.wait([connect, disconnect]);
      expect(proxy.enabledWith, isEmpty);
      expect(core.currentStatus, CoreStatus.stopped);
      expect(s.isActive, isFalse);
      expect(s.activeSettings, isNull);
    });

    test('disconnect during start after switching to TUN still restores the applied proxy', () async {
      final (s, core, proxy) = await _ready(ConnectionMode.systemProxy);
      final connect = s.connect();
      await _waitStartBlocked(core);
      await s.updateSettings((c) => c.copyWith(mode: ConnectionMode.tun));
      core.release();
      await connect;
      expect(proxy.enabledWith, hasLength(1));
      await s.disconnect();
      expect(proxy.disables, greaterThanOrEqualTo(1));
      expect(core.currentStatus, CoreStatus.stopped);
    });
  });
}
