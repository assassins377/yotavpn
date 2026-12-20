import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:yotavpn/config/app_settings.dart';
import 'package:yotavpn/core/fake_core_service.dart';
import 'package:yotavpn/profiles/profile_store.dart';
import 'package:yotavpn/profiles/secret_store.dart';
import 'package:yotavpn/ui/app_state.dart';
import 'package:yotavpn/ui/diagnostics_panel.dart';
import 'package:yotavpn/ui/home_screen.dart';
import 'package:yotavpn/ui/settings_screen.dart';

import 'support.dart';

AppState _state({FakeCoreService? core}) => newState(
  ProfileStore(secrets: MemorySecretStore()),
  core: core ?? FakeCoreService(delay: Duration.zero),
);

List<String> _inboundTypes(FakeCoreService c) =>
    ((jsonDecode(c.lastConfig!) as Map)['inbounds'] as List).map((i) => (i as Map)['type'] as String).toList();

Future<AppState> _ready({ConnectionMode mode = ConnectionMode.systemProxy, FakeCoreService? core}) async {
  final s = _state(core: core);
  await s.init();
  await s.importText(linkA);
  await s.updateSettings((c) => c.copyWith(mode: mode));
  return s;
}

void main() {
  setUp(() => SharedPreferences.setMockInitialValues({}));

  group('active connection settings (AppState)', () {
    test('while disconnected the configured mode is shown and nothing is active', () async {
      final s = await _ready(mode: ConnectionMode.tun);
      expect(s.activeSettings, isNull);
      expect(s.effectiveSettings.mode, ConnectionMode.tun);
      expect(s.reconnectNeeded, isFalse);
    });

    test('connect records the settings the core was started with', () async {
      final s = await _ready();
      await s.connect();
      expect(s.isActive, isTrue);
      expect(s.activeSettings!.mode, ConnectionMode.systemProxy);
      expect(s.effectiveSettings.mode, ConnectionMode.systemProxy);
    });

    test('switching to TUN while connected does not change the effective mode until reconnect', () async {
      final core = FakeCoreService(delay: Duration.zero);
      final s = await _ready(core: core);
      await s.connect();
      await s.updateSettings((c) => c.copyWith(mode: ConnectionMode.tun));
      expect(s.settings.mode, ConnectionMode.tun); // the setting itself changed
      expect(s.effectiveSettings.mode, ConnectionMode.systemProxy); // the connection did not
      expect(s.reconnectNeeded, isTrue);
      // The running core really was configured as a system-proxy (mixed) connection.
      expect(_inboundTypes(core), isNot(contains('tun')));
      await s.disconnect();
      expect(s.activeSettings, isNull);
      expect(s.effectiveSettings.mode, ConnectionMode.tun); // disconnected: configured mode
      expect(s.reconnectNeeded, isFalse);
      await s.connect();
      expect(s.activeSettings!.mode, ConnectionMode.tun);
      expect(s.effectiveSettings.mode, ConnectionMode.tun);
      expect(s.reconnectNeeded, isFalse);
      expect(_inboundTypes(core), contains('tun'));
    });

    test('theme changes do not count as "reconnect needed"', () async {
      final s = await _ready();
      await s.connect();
      await s.updateSettings((c) => c.copyWith(theme: ThemePreference.dark));
      expect(s.reconnectNeeded, isFalse);
    });

    test('a failed start leaves no active settings', () async {
      final s = await _ready(core: FakeCoreService(delay: Duration.zero, failStart: true));
      await s.connect();
      expect(s.activeSettings, isNull);
      expect(s.effectiveSettings.mode, s.settings.mode);
      expect(s.lastError, isNotNull);
    });

    test('the core stopping by itself clears the active settings', () async {
      final core = FakeCoreService(delay: Duration.zero);
      final s = await _ready(core: core);
      await s.connect();
      await core.stop(); // e.g. the service was stopped from the notification
      await Future<void>.delayed(Duration.zero);
      expect(s.activeSettings, isNull);
      expect(s.isActive, isFalse);
    });

    test('a cancelled connect (fast disconnect) leaves no active settings', () async {
      final s = await _ready();
      final c = s.toggle();
      final d = s.toggle();
      await Future.wait([c, d]);
      expect(s.activeSettings, isNull);
    });

    test('sameConnectionAs ignores settings that apply immediately', () {
      const a = AppSettings();
      expect(a.sameConnectionAs(a.copyWith(theme: ThemePreference.dark)), isTrue);
      expect(a.sameConnectionAs(a.copyWith(autoReconnect: false)), isTrue);
      expect(a.sameConnectionAs(a.copyWith(mode: ConnectionMode.systemProxy)), isFalse);
      expect(a.sameConnectionAs(a.copyWith(ruDirect: true)), isFalse);
      expect(a.sameConnectionAs(a.copyWith(blockQuic: true)), isFalse);
      expect(a.sameConnectionAs(a.copyWith(hy2UpMbps: 5)), isFalse);
    });
  });

  group('diagnostics mode label', () {
    Widget app(AppState s, {bool withSettings = false}) => MaterialApp(
      home: ListenableBuilder(
        listenable: s,
        builder: (_, _) => Scaffold(
          body: Column(
            children: [
              Expanded(
                child: HomeScreen(state: s, onOpenProfiles: () {}),
              ),
              Expanded(child: DiagnosticsScreen(state: s)),
              if (withSettings) Expanded(child: SettingsScreen(state: s)),
            ],
          ),
        ),
      ),
    );

    String modeText(WidgetTester t) => t.widget<Text>(find.byKey(const Key('mode-label'))).data!;

    testWidgets('diagnostics show the active core version only while connected', (tester) async {
      final s = await tester.runAsync(() => _ready()) as AppState;
      await tester.pumpWidget(MaterialApp(home: Scaffold(body: DiagnosticsScreen(state: s))));
      expect(find.text('Ядро: fake'), findsNothing);
      await tester.runAsync(s.connect);
      await tester.pump();
      await tester.pump();
      expect(find.text('Ядро: fake'), findsOneWidget);
      await tester.runAsync(s.disconnect);
      await tester.pump();
      expect(find.text('Ядро: fake'), findsNothing);
    });

    testWidgets('toggling TUN in settings while connected keeps diagnostics on the active mode', (tester) async {
      final s = await tester.runAsync(() => _ready()) as AppState;
      await tester.runAsync(s.connect);
      await tester.pumpWidget(app(s));
      expect(modeText(tester), contains('системный прокси'));
      expect(find.byKey(const Key('reconnect-note')), findsNothing);

      await tester.runAsync(() => s.updateSettings((c) => c.copyWith(mode: ConnectionMode.tun)));
      await tester.pump();
      expect(modeText(tester), contains('системный прокси'));
      expect(modeText(tester), isNot(contains('TUN')));
      expect(find.byKey(const Key('reconnect-note')), findsOneWidget);
      expect(find.textContaining('TUN) применятся после ручного переподключения'), findsOneWidget);
    });

    testWidgets('after reconnecting diagnostics show the new mode and the note disappears', (tester) async {
      final s = await tester.runAsync(() => _ready()) as AppState;
      await tester.runAsync(s.connect);
      await tester.runAsync(() => s.updateSettings((c) => c.copyWith(mode: ConnectionMode.tun)));
      await tester.pumpWidget(app(s));
      expect(modeText(tester), contains('системный прокси'));

      await tester.runAsync(s.disconnect);
      await tester.pump();
      expect(modeText(tester), contains('TUN')); // disconnected: configured mode
      expect(find.byKey(const Key('reconnect-note')), findsNothing);

      await tester.runAsync(s.connect);
      await tester.pump();
      expect(modeText(tester), contains('TUN'));
      expect(find.byKey(const Key('reconnect-note')), findsNothing);
    });

    testWidgets('selecting TUN in the real settings screen while connected does not flip the diagnostics label', (
      tester,
    ) async {
      tester.view.physicalSize = const Size(900, 2400);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final s = await tester.runAsync(() => _ready()) as AppState;
      await tester.runAsync(s.connect);
      await tester.pumpWidget(app(s, withSettings: true));
      await tester.tap(find.text('TUN (весь трафик)'));
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 30)));
      await tester.pump();
      expect(s.settings.mode, ConnectionMode.tun);
      expect(modeText(tester), contains('системный прокси'));
      expect(find.byKey(const Key('reconnect-note')), findsOneWidget);
    });

    testWidgets('disconnected: changing the setting is reflected immediately', (tester) async {
      final s = await tester.runAsync(() => _ready()) as AppState;
      await tester.pumpWidget(app(s));
      expect(modeText(tester), contains('системный прокси'));
      await tester.runAsync(() => s.updateSettings((c) => c.copyWith(mode: ConnectionMode.tun)));
      await tester.pump();
      expect(modeText(tester), contains('TUN'));
      expect(find.byKey(const Key('reconnect-note')), findsNothing);
    });
  });
}
