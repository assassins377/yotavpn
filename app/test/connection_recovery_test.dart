import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:yotavpn/config/app_settings.dart';
import 'package:yotavpn/core/core_diagnostics.dart';
import 'package:yotavpn/core/core_service.dart';
import 'package:yotavpn/platform/system_proxy.dart';
import 'package:yotavpn/profiles/link_parser.dart';
import 'package:yotavpn/profiles/profile.dart';
import 'package:yotavpn/profiles/profile_store.dart';
import 'package:yotavpn/profiles/secret_store.dart';
import 'package:yotavpn/profiles/subscription.dart';
import 'package:yotavpn/ui/app_state.dart';

import 'support.dart';

class _Core extends CoreServiceBase {
  final started = <String>[];
  int retries = 0;
  bool failNext = false;
  bool permissionRevoked = false;

  @override
  Future<void> start(String configJson) async {
    started.add(configJson);
    setStatus(CoreStatus.starting);
    if (failNext) {
      failNext = false;
      setStatus(CoreStatus.error);
      throw StateError('temporary failure');
    }
    setStatus(CoreStatus.running);
  }

  @override
  Future<void> reconnect(String configJson) async {
    retries++;
    if (permissionRevoked) throw const VpnPermissionRequired();
    await start(configJson);
  }

  @override
  Future<void> stop() async => setStatus(CoreStatus.stopped);

  @override
  Future<String> version() async => 'test';
}

class _Store extends ProfileStore {
  _Store({required bool android})
    : settings = AppSettings(mode: android ? ConnectionMode.tun : ConnectionMode.systemProxy),
      super(secrets: MemorySecretStore());

  final profiles = [parseLink(linkA), parseLink(linkB)];
  AppSettings settings;
  String? selectedId;

  @override
  Future<List<Profile>> loadProfiles() async => profiles;

  @override
  Future<List<ProfileSubscription>> loadSubscriptions() async => [];

  @override
  Future<String?> loadSelectedId() async => selectedId;

  @override
  Future<void> saveSelectedId(String? id) async => selectedId = id;

  @override
  Future<AppSettings> loadSettings() async => settings;

  @override
  Future<void> saveSettings(AppSettings updated) async => settings = updated;
}

Future<AppState> _ready(_Core core, {bool android = false, Future<int> Function(CoreDiagnostics)? measure}) async {
  final state = AppState(
    core: core,
    store: _Store(android: android),
    systemProxy: NoopSystemProxy(),
    isAndroid: android,
    diagnosticsEnabled: measure != null,
    measureConnection: measure,
  );
  addTearDown(() async {
    state.dispose();
    await core.dispose();
  });
  await state.load();
  return state;
}

void main() {
  testWidgets('recovery retries with backoff and restores the connection snapshot', (tester) async {
    final core = _Core();
    final state = await _ready(core);
    await state.connect();
    final first = core.started.single;
    final active = state.activeProfile!;
    await state.select(state.profiles.firstWhere((p) => p.id != active.id).id);
    core.failNext = true;
    core.setStatus(CoreStatus.error);
    await tester.pump();
    expect(state.reconnecting, isTrue);
    expect(state.effectiveProfile?.id, active.id);
    await tester.pump(const Duration(seconds: 2));
    expect(core.retries, 1);
    expect(state.reconnecting, isTrue);
    await tester.pump(const Duration(seconds: 3));
    expect(core.retries, 1);
    await tester.pump(const Duration(seconds: 1));
    expect(core.retries, 2);
    expect(state.reconnecting, isFalse);
    expect(state.status, CoreStatus.running);
    expect(core.started, [first, first, first]);
    expect(state.reconnectNeeded, isTrue);
  });

  testWidgets('the button cancels a scheduled recovery', (tester) async {
    final core = _Core();
    final state = await _ready(core);
    await state.connect();
    core.setStatus(CoreStatus.stopped);
    await tester.pump();
    expect(state.reconnecting, isTrue);
    await state.toggle();
    await tester.pump(const Duration(minutes: 1));
    expect(core.retries, 0);
    expect(state.reconnecting, isFalse);
    expect(state.status, CoreStatus.stopped);
  });

  testWidgets('a failed first connection is left for the user to retry', (tester) async {
    final core = _Core()..failNext = true;
    final state = await _ready(core);
    await state.connect();
    await tester.pump(const Duration(minutes: 1));
    expect(state.status, CoreStatus.error);
    expect(state.reconnecting, isFalse);
    expect(core.retries, 0);
  });

  testWidgets('an unreachable established tunnel is restored after two failed probes', (tester) async {
    final core = _Core();
    var reachable = true;
    final state = await _ready(
      core,
      measure: (_) async {
        if (!reachable) throw const SocketException('offline');
        return 25;
      },
    );
    await state.connect();
    await state.checkConnection();
    reachable = false;
    await state.checkConnection();
    expect(state.reconnecting, isFalse);
    await tester.pump(const Duration(seconds: 5));
    expect(state.reconnecting, isTrue);
    await tester.pump(const Duration(seconds: 2));
    expect(core.retries, 1);
    expect(state.reconnecting, isFalse);
    await state.shutdown();
    await tester.pump(const Duration(minutes: 1));
    expect(core.retries, 1);
    expect(state.status, CoreStatus.stopped);
  });

  testWidgets('an Android user stop is respected and missing permission ends recovery', (tester) async {
    final core = _Core();
    final state = await _ready(core, android: true);
    await state.connect();
    core.setStatus(CoreStatus.stopped);
    await tester.pump(const Duration(seconds: 10));
    expect(core.retries, 0);
    await state.connect();
    core.permissionRevoked = true;
    core.setStatus(CoreStatus.error);
    await tester.pump();
    await tester.pump(const Duration(seconds: 2));
    await tester.pump(const Duration(minutes: 1));
    expect(core.retries, 1);
    expect(state.reconnecting, isFalse);
    expect(state.lastError, contains('Разрешение на VPN'));
  });

  testWidgets('disabling automatic reconnect cancels its pending attempt', (tester) async {
    final core = _Core();
    final state = await _ready(core);
    await state.connect();
    core.setStatus(CoreStatus.error);
    await tester.pump();
    expect(state.reconnecting, isTrue);
    await state.updateSettings((current) => current.copyWith(autoReconnect: false));
    await tester.pump(const Duration(minutes: 1));
    expect(core.retries, 0);
    expect(state.reconnecting, isFalse);
    expect((await state.store.loadSettings()).autoReconnect, isFalse);
  });
}
