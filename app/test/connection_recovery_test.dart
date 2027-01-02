import 'dart:async';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:phosphor_icons/phosphor_icons.dart' show PhosphorIconsRegular;
import 'package:shared_preferences/shared_preferences.dart';
import 'package:yotavpn/config/app_settings.dart';
import 'package:yotavpn/core/android_core_service.dart';
import 'package:yotavpn/core/core_diagnostics.dart';
import 'package:yotavpn/core/core_service.dart';
import 'package:yotavpn/platform/system_proxy.dart';
import 'package:yotavpn/profiles/link_parser.dart';
import 'package:yotavpn/profiles/profile.dart';
import 'package:yotavpn/profiles/profile_store.dart';
import 'package:yotavpn/profiles/secret_store.dart';
import 'package:yotavpn/profiles/subscription.dart';
import 'package:yotavpn/ui/app_state.dart';
import 'package:yotavpn/ui/home_screen.dart';

import 'support.dart';

class _Core extends CoreServiceBase {
  final started = <String>[];
  int retries = 0;
  bool failNext = false;
  bool permissionRevoked = false;

  @override
  int get diagnosticsPort => 12345;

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

class _DashboardDiagnostics extends CoreDiagnostics {
  _DashboardDiagnostics() : super(port: 12345, secret: 'test');

  final readings = StreamController<TrafficSample>();

  @override
  Stream<TrafficSample> traffic() => readings.stream;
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

Future<AppState> _ready(CoreService core, {bool android = false, Future<int> Function(CoreDiagnostics)? measure}) async {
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
  setUp(() => SharedPreferences.setMockInitialValues({}));

  testWidgets('history starts at running and records recovered sessions separately', (tester) async {
    final core = _Core();
    final state = await _ready(core);
    core.failNext = true;
    await state.connect();
    await tester.pump();
    expect(state.history.entries, isEmpty);
    await state.connect();
    await tester.pump();
    core.setStatus(CoreStatus.error);
    await tester.pump();
    expect(state.history.entries, hasLength(1));
    await tester.pump(const Duration(seconds: 2));
    await state.disconnect();
    await tester.pump();
    expect(state.history.entries, hasLength(2));
    expect(state.history.entries.first.down, isNull);
  });

  testWidgets('network change advances one pending retry and respects manual disconnect', (tester) async {
    final core = _Core();
    final state = await _ready(core);
    await state.connect();
    final first = core.started.single;
    core.setStatus(CoreStatus.error);
    await tester.pump();
    expect(state.reconnecting, isTrue);
    await Future.wait([state.networkChanged(), state.networkChanged()]);
    await tester.pump(const Duration(seconds: 3));
    expect(core.retries, 1);
    expect(core.started.last, first);
    core.setStatus(CoreStatus.error);
    await tester.pump();
    await state.disconnect();
    await state.networkChanged();
    await tester.pump(const Duration(minutes: 1));
    expect(core.retries, 1);
  });

  testWidgets('a late probe from the old network cannot restart a healthy tunnel', (tester) async {
    final core = _Core();
    final pending = Completer<int>();
    var probes = 0;
    final state = await _ready(core, measure: (_) async {
      if (++probes == 2) return pending.future;
      return 25;
    });
    await state.connect();
    await state.checkConnection();
    final old = state.checkConnection();
    await state.networkChanged();
    pending.completeError(const SocketException('old network'));
    await old;
    expect(state.connectionDelayMs, 25);
    await tester.pump(const Duration(seconds: 5));
    expect(probes, 3);
    expect(core.retries, 0);
    await state.shutdown();
  });

  testWidgets('a working new network clears the warning without replacing a live tunnel', (tester) async {
    final core = _Core();
    var reachable = true;
    final state = await _ready(core, measure: (_) async {
      if (!reachable) throw const SocketException('old network down');
      return 14;
    });
    await state.connect();
    final secret = state.diagnostics!.secret;
    await state.checkConnection();
    reachable = false;
    await state.checkConnection();
    await state.checkConnection();
    expect(state.reconnecting, isFalse);
    expect(state.failoverReason, isNotNull);
    reachable = true;
    await state.networkChanged();
    await tester.pump(const Duration(seconds: 10));
    expect(core.retries, 0);
    expect(state.reconnecting, isFalse);
    expect(state.diagnostics!.secret, secret);
    expect(state.connectionDelayMs, 14);
    expect(state.failoverReason, isNull);
    await state.shutdown();
  });

  testWidgets('a network change resets the probe count without restarting the tunnel', (tester) async {
    final core = _Core();
    var calls = 0;
    final state = await _ready(core, measure: (_) async {
      if (++calls == 1) return 14;
      throw const SocketException('unreachable');
    });
    await state.connect();
    await state.checkConnection();
    await state.checkConnection();
    await state.networkChanged();
    expect(state.failoverReason, isNull);
    await tester.pump(const Duration(seconds: 5));
    expect(calls, 4);
    expect(state.failoverReason, isNotNull);
    expect(state.reconnecting, isFalse);
    await tester.pump(const Duration(seconds: 45));
    expect(calls, 5);
    expect(core.retries, 0);
    expect(core.started, hasLength(1));
    await state.shutdown();
  });

  testWidgets('a slow old measurement is followed immediately by one fresh probe', (tester) async {
    final core = _Core();
    final old = Completer<int>();
    var calls = 0;
    final state = await _ready(core, measure: (_) async {
      if (++calls == 1) return old.future;
      return 17;
    });
    await state.connect();
    final pending = state.checkConnection();
    await state.networkChanged();
    await state.networkChanged();
    expect(calls, 1);
    old.complete(999);
    await pending;
    await tester.pump();
    expect(calls, 2);
    expect(state.connectionDelayMs, 17);
    expect(state.profiles.first.delayMs, 17);
    await tester.pump(const Duration(seconds: 6));
    expect(calls, 2);
    await state.shutdown();
  });

  testWidgets('disconnect discards a deferred network check', (tester) async {
    final core = _Core();
    final old = Completer<int>();
    var calls = 0;
    final state = await _ready(core, measure: (_) async {
      calls++;
      return old.future;
    });
    await state.connect();
    final pending = state.checkConnection();
    await state.networkChanged();
    await state.disconnect();
    old.complete(999);
    await pending;
    await tester.pump(const Duration(minutes: 1));
    expect(calls, 1);
    expect(core.retries, 0);
    expect(state.connectionDelayMs, isNull);
  });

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

  testWidgets('a local diagnostic failure never restarts a healthy manual session', (tester) async {
    final core = _Core();
    var available = true;
    final state = await _ready(core, measure: (_) async {
      if (!available) throw const ProbeUnavailable();
      return 25;
    });
    await state.connect();
    await state.checkConnection();
    final secret = state.diagnostics!.secret;
    available = false;
    await state.checkConnection();
    await state.checkConnection();
    await tester.pump(const Duration(seconds: 10));
    expect(core.retries, 0);
    expect(state.reconnecting, isFalse);
    expect(state.diagnostics!.secret, secret);
    expect(state.profiles.first.delayMs, 25);
    await state.shutdown();
  });

  for (final kind in [TunnelProbeKind.controlUnreachable, TunnelProbeKind.dnsFailed, TunnelProbeKind.timedOut]) {
    testWidgets('manual mode keeps the session after repeated $kind, then clears the warning', (tester) async {
      final core = _Core();
      var reachable = true;
      final state = await _ready(core, measure: (_) async {
        if (!reachable) throw TunnelProbeException(kind);
        return 25;
      });
      await state.connect();
      final session = state.diagnostics!;
      await state.checkConnection();
      reachable = false;
      await state.checkConnection();
      expect(state.reconnecting, isFalse);
      expect(state.failoverReason, isNull);
      await tester.pump(const Duration(seconds: 5));
      expect(state.connectionDelayMs, isNull);
      expect(state.failoverReason?.toLowerCase(), contains(kind == TunnelProbeKind.dnsFailed ? 'dns' : 'контрольн'),
          reason: kind.name);
      expect(state.reconnecting, isFalse);
      await tester.pump(const Duration(seconds: 45));
      await tester.pump(const Duration(seconds: 5));
      expect(core.retries, 0);
      expect(state.diagnostics, same(session));
      reachable = true;
      await tester.pump(const Duration(seconds: 45));
      expect(state.connectionDelayMs, 25);
      expect(state.failoverReason, isNull);
      expect(state.diagnostics, same(session));
      expect(state.profiles.first.consecutiveErrors, 0);
      await state.shutdown();
    });
  }

  testWidgets('manual Android shows a warning before the first successful probe and clears it in place', (tester) async {
    final core = _Core();
    var reachable = false;
    final state = await _ready(core, android: true, measure: (_) async {
      if (!reachable) throw const TunnelProbeException(TunnelProbeKind.controlUnreachable);
      return 37;
    });
    await state.connect();
    await tester.pumpWidget(MaterialApp(home: Scaffold(body: HomeScreen(state: state, onOpenProfiles: () {}))));
    await tester.pump(const Duration(seconds: 5));
    expect(find.byKey(const Key('failover-reason')), findsNothing);
    await tester.pump(const Duration(seconds: 5));
    await tester.pump();
    expect(find.byKey(const Key('failover-reason')), findsOneWidget);
    expect(find.textContaining('Контрольные сайты'), findsOneWidget);
    expect(find.text('Переподключение…'), findsNothing);
    reachable = true;
    await state.networkChanged();
    await tester.pump();
    expect(find.byKey(const Key('failover-reason')), findsNothing);
    expect(state.connectionDelayMs, 37);
    expect(core.started, hasLength(1));
    expect(core.retries, 0);
    await state.shutdown();
  });

  testWidgets('Android TUN keeps its session on probe loss, restores on error and respects user stop', (tester) async {
    const method = MethodChannel('io.yotavpn/core');
    const events = MethodChannel('io.yotavpn/core/events');
    final messenger = tester.binding.defaultBinaryMessenger;
    final commands = <MethodCall>[];
    void publish(String value) {
      messenger.handlePlatformMessage(
        events.name,
        const StandardMethodCodec().encodeSuccessEnvelope({
          'type': 'status', 'value': value, 'diagnosticsPort': value == 'running' ? 12345 : 0,
        }),
        null,
      );
    }
    messenger.setMockMethodCallHandler(events, (_) async => null);
    messenger.setMockMethodCallHandler(method, (call) async {
      commands.add(call);
      if (call.method == 'prepare') return true;
      if (call.method == 'stop') publish('stopped');
      return null;
    });
    addTearDown(() {
      messenger.setMockMethodCallHandler(method, null);
      messenger.setMockMethodCallHandler(events, null);
    });
    var probes = 0;
    final state = await _ready(AndroidCoreService(), android: true, measure: (_) async {
      if (++probes == 1) return 395;
      throw const TunnelProbeException(TunnelProbeKind.timedOut);
    });
    await state.connect();
    publish('running');
    await tester.pump();
    final selected = state.activeProfile!.id;
    final session = state.diagnostics!;
    await state.checkConnection();
    expect(state.connectionDelayMs, 395);
    // More than two minutes without a successful health check.
    for (var i = 0; i < 3; i++) {
      await tester.pump(const Duration(seconds: 45));
      await tester.pump(const Duration(seconds: 5));
      expect(state.status, CoreStatus.running);
      expect(state.diagnostics, same(session));
      expect(state.reconnecting, isFalse);
      expect(state.failoverReason, isNotNull);
      expect(commands.map((c) => c.method), ['prepare', 'start']);
    }
    expect(probes, 7);
    publish('error');
    await tester.pump();
    expect(state.reconnecting, isTrue);
    await tester.pump(const Duration(seconds: 2));
    await tester.pump();
    expect(commands.where((c) => c.method == 'start'), hasLength(2));
    expect(commands.last.arguments['automatic'], isTrue);
    publish('running');
    await tester.pump();
    expect(state.activeProfile?.id, selected);
    expect(state.reconnecting, isFalse);
    expect(state.failoverReason, isNull);
    publish('stopped');
    await tester.pump();
    await tester.pump(const Duration(minutes: 1));
    expect(state.status, CoreStatus.stopped);
    expect(commands.where((c) => c.method == 'start'), hasLength(2));
  });

  testWidgets('connected home shows ping and a masked active server with recovery disabled', (tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(320, 640);
    tester.platformDispatcher.textScaleFactorTestValue = 1.4;
    addTearDown(tester.view.reset);
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);

    final core = _Core();
    int? delay = 37;
    final state = await _ready(
      core,
      android: true,
      measure: (_) async {
        if (delay case final value?) return value;
        throw const SocketException('measurement failed');
      },
    );
    state.profiles[0] = parseLink('hy2://test@203.0.113.25:443');
    await state.updateSettings((current) => current.copyWith(autoReconnect: false));
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: ListenableBuilder(
            listenable: state,
            builder: (_, _) => HomeScreen(state: state, onOpenProfiles: () {}),
          ),
        ),
      ),
    );
    expect(find.text('37 мс'), findsNothing);
    expect(find.text('IP 203.0.***.***'), findsNothing);

    await state.connect();
    final dashboard = _DashboardDiagnostics();
    state.diagnostics = dashboard;
    dashboard.readings.add((upload: 1000000, download: 4000000));
    await tester.pump();
    await tester.pump(const Duration(seconds: 5));
    await tester.pump();
    final status = find.text('Подключено');
    final ping = find.text('37 мс');
    expect(status, findsOneWidget);
    expect(ping, findsOneWidget);
    expect(find.byIcon(PhosphorIconsRegular.globeSimple), findsOneWidget);
    expect(find.text('3,8 МБ'), findsOneWidget);
    expect(find.text('976,6 КБ'), findsOneWidget);
    expect(find.text('32,0 Мбит/с'), findsOneWidget);
    expect(find.text('8,0 Мбит/с'), findsOneWidget);
    expect(tester.getTopLeft(ping).dy, greaterThan(tester.getBottomLeft(status).dy));
    expect(find.text('IP 203.0.***.***'), findsOneWidget);
    expect(find.textContaining('203.0.113.25'), findsNothing);

    await state.select(state.profiles[1].id);
    delay = 59;
    await tester.pump(const Duration(seconds: 45));
    await tester.pump();
    expect(find.text('59 мс'), findsOneWidget);
    expect(find.text('IP 203.0.***.***'), findsOneWidget);

    delay = null;
    await tester.pump(const Duration(seconds: 45));
    await tester.pump();
    final emptyPing = find.descendant(of: find.byKey(const Key('ping-metric')), matching: find.text('—'));
    expect(emptyPing, findsOneWidget);
    expect(core.retries, 0);
    expect(tester.takeException(), isNull);

    // Loss of diagnostics clears stale rates but keeps the session totals.
    unawaited(dashboard.readings.close());
    await tester.pump();
    await tester.pump();
    expect(find.text('32,0 Мбит/с'), findsNothing);
    expect(find.text('3,8 МБ'), findsOneWidget);
    expect(status, findsOneWidget);
    await state.disconnect();
    await tester.pump();
    expect(emptyPing, findsOneWidget);
    expect(find.text('32,0 Мбит/с'), findsNothing);
    expect(find.text('IP 203.0.***.***'), findsNothing);
    expect(state.connectionDelayMs, isNull);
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
