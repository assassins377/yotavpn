import 'dart:convert';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:yotavpn/config/app_settings.dart';
import 'package:yotavpn/config/config_generator.dart';
import 'package:yotavpn/core/fake_core_service.dart';
import 'package:yotavpn/main.dart';
import 'package:yotavpn/platform/system_proxy.dart';
import 'package:yotavpn/profiles/link_parser.dart';
import 'package:yotavpn/profiles/profile_store.dart';
import 'package:yotavpn/profiles/secret_store.dart';
import 'package:yotavpn/ui/app_state.dart';

import 'support.dart';

AppState _state({required bool android, FakeCoreService? core}) => AppState(
  store: ProfileStore(secrets: MemorySecretStore()),
  core: core ?? FakeCoreService(delay: Duration.zero),
  systemProxy: NoopSystemProxy(),
  isAndroid: android,
);

List<String> _inboundTypes(String json) =>
    ((jsonDecode(json) as Map)['inbounds'] as List).map((i) => (i as Map)['type'] as String).toList();

/// A previous session (or an older version) saved the system-proxy mode.
void _savedSystemProxy() => SharedPreferences.setMockInitialValues({
  'settings.v1': jsonEncode(const AppSettings(mode: ConnectionMode.systemProxy).toJson()),
});

void main() {
  setUp(() => SharedPreferences.setMockInitialValues({}));

  final profile = parseLink('hy2://pw@a.example.com:443#A');

  group('ConfigGenerator', () {
    test('android always generates a tun inbound, even for systemProxy settings', () {
      final c = const ConfigGenerator(android: true).generate(
        profile,
        const AppSettings(mode: ConnectionMode.systemProxy),
      );
      final inbounds = (c['inbounds'] as List).cast<Map>();
      expect(inbounds.map((i) => i['type']), ['tun']);
      expect(inbounds.single['stack'], 'gvisor');
    });

    test('desktop keeps the local proxy inbound for systemProxy and tun for TUN', () {
      final proxy = const ConfigGenerator().generate(profile, const AppSettings(mode: ConnectionMode.systemProxy));
      expect(((proxy['inbounds'] as List).single as Map)['type'], 'mixed');
      final tun = const ConfigGenerator().generate(profile, const AppSettings());
      expect(((tun['inbounds'] as List).single as Map)['type'], 'tun');
    });
  });

  group('AppSettings.normalizedFor', () {
    test('android turns systemProxy into tun, everything else is kept', () {
      const s = AppSettings(mode: ConnectionMode.systemProxy, ruDirect: true, blockQuic: true);
      final n = s.normalizedFor(android: true);
      expect(n.mode, ConnectionMode.tun);
      expect(n.ruDirect, isTrue);
      expect(n.blockQuic, isTrue);
    });

    test('desktop leaves the mode alone', () {
      const s = AppSettings(mode: ConnectionMode.systemProxy);
      expect(identical(s.normalizedFor(android: false), s), isTrue);
      expect(const AppSettings().normalizedFor(android: true).mode, ConnectionMode.tun);
    });
  });

  group('AppState', () {
    test('android normalizes a persisted systemProxy mode to tun on load', () async {
      _savedSystemProxy();
      final s = _state(android: true);
      await s.init();
      expect(s.settings.mode, ConnectionMode.tun);
      expect(s.effectiveSettings.mode, ConnectionMode.tun);
    });

    test('desktop keeps a persisted systemProxy mode', () async {
      _savedSystemProxy();
      final s = _state(android: false);
      await s.init();
      expect(s.settings.mode, ConnectionMode.systemProxy);
    });

    test('android refuses to switch to systemProxy via updateSettings', () async {
      final s = _state(android: true);
      await s.init();
      await s.updateSettings((c) => c.copyWith(mode: ConnectionMode.systemProxy, ruDirect: true));
      expect(s.settings.mode, ConnectionMode.tun);
      expect(s.settings.ruDirect, isTrue); // the rest of the change is applied
      final saved = await ProfileStore(secrets: MemorySecretStore()).loadSettings();
      expect(saved.mode, ConnectionMode.tun);
    });

    test('desktop can switch to systemProxy and back', () async {
      final s = _state(android: false);
      await s.init();
      await s.updateSettings((c) => c.copyWith(mode: ConnectionMode.systemProxy));
      expect(s.settings.mode, ConnectionMode.systemProxy);
      await s.updateSettings((c) => c.copyWith(mode: ConnectionMode.tun));
      expect(s.settings.mode, ConnectionMode.tun);
    });

    test('android connect with a persisted systemProxy mode starts a TUN config and no reconnect banner', () async {
      _savedSystemProxy();
      final core = FakeCoreService(delay: Duration.zero);
      final s = _state(android: true, core: core);
      await s.init();
      await s.importText(linkA);
      await s.connect();
      expect(s.isActive, isTrue);
      expect(_inboundTypes(core.lastConfig!), ['tun']);
      expect(s.activeSettings!.mode, ConnectionMode.tun);
      expect(s.reconnectNeeded, isFalse);
      // Trying to request systemProxy while connected changes nothing at all.
      await s.updateSettings((c) => c.copyWith(mode: ConnectionMode.systemProxy));
      expect(s.reconnectNeeded, isFalse);
    });

    test('desktop connect with systemProxy still starts the local proxy config', () async {
      _savedSystemProxy();
      final core = FakeCoreService(delay: Duration.zero);
      final s = _state(android: false, core: core);
      await s.init();
      await s.importText(linkA);
      await s.connect();
      expect(_inboundTypes(core.lastConfig!), ['mixed']);
    });
  });

  group('screens', () {
    Future<void> openSettings(WidgetTester tester, AppState state) async {
      await tester.pumpWidget(YotaApp(state: state));
      expect(find.byKey(const Key('reconnect-note')), findsNothing);
      await tester.tap(find.byKey(const Key('nav-settings')));
      await tester.pumpAndSettle();
    }

    Future<void> openDiagnostics(WidgetTester tester) async {
      await tester.tap(find.text('Диагностика'));
      await tester.pumpAndSettle();
    }

    String modeText(WidgetTester t) => t.widget<Text>(find.byKey(const Key('mode-label'))).data!;

    void bigScreen(WidgetTester tester) {
      tester.view.physicalSize = const Size(900, 3000);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
    }

    testWidgets('android: settings offer only TUN, with a note, and diagnostics show TUN', (tester) async {
      bigScreen(tester);
      _savedSystemProxy();
      final s = _state(android: true);
      await tester.runAsync(s.init);
      await openSettings(tester, s);
      expect(find.text('Системный прокси'), findsNothing);
      expect(find.text('TUN (весь трафик)'), findsOneWidget);
      expect(
        find.textContaining('ограничить его отдельными приложениями'),
        findsOneWidget,
      );
      await openDiagnostics(tester);
      expect(modeText(tester), contains('TUN'));
      expect(modeText(tester), isNot(contains('системный прокси')));
    });

    testWidgets('Kill Switch opens Android settings only after confirmation', (tester) async {
      bigScreen(tester);
      final s = _state(android: true);
      await tester.runAsync(s.init);
      await openSettings(tester, s);
      const channel = MethodChannel('io.yotavpn/android');
      final calls = <String>[];
      final messenger = tester.binding.defaultBinaryMessenger;
      messenger.setMockMethodCallHandler(channel, (call) async {
        calls.add(call.method);
        return true;
      });
      addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
      await tester.tap(find.text('Kill Switch'));
      await tester.pumpAndSettle();
      expect(calls, isEmpty);
      await tester.tap(find.text('Открыть настройки VPN'));
      await tester.pumpAndSettle();
      expect(calls, ['vpnSettings']);
    });

    testWidgets('desktop guard instructions include the manual unlock', (tester) async {
      bigScreen(tester);
      final s = _state(android: false);
      await tester.runAsync(s.init);
      await openSettings(tester, s);
      await tester.tap(find.text('Kill Switch'));
      await tester.pumpAndSettle();
      expect(find.byWidgetPredicate((w) => w is SelectableText &&
          w.data!.contains('LOCK') && w.data!.contains('Enter')), findsOneWidget);
      await tester.tap(find.text('Закрыть'));
      await tester.pumpAndSettle();
    });

    testWidgets('android: tapping TUN keeps tun and never produces a systemProxy mode', (tester) async {
      bigScreen(tester);
      final s = _state(android: true);
      await tester.runAsync(s.init);
      await openSettings(tester, s);
      await tester.tap(find.text('TUN (весь трафик)'));
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 30)));
      await tester.pump();
      expect(s.settings.mode, ConnectionMode.tun);
    });

    testWidgets('desktop: both modes are offered and switching works', (tester) async {
      bigScreen(tester);
      final s = _state(android: false);
      await tester.runAsync(s.init);
      await openSettings(tester, s);
      expect(find.text('TUN (весь трафик)'), findsOneWidget);
      expect(find.text('Системный прокси'), findsOneWidget);
      expect(
        find.textContaining('ограничить его отдельными приложениями'),
        findsNothing,
      );
      await tester.tap(find.text('Системный прокси'));
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 30)));
      await tester.pump();
      expect(s.settings.mode, ConnectionMode.systemProxy);
      await openDiagnostics(tester);
      expect(modeText(tester), contains('системный прокси'));
    });
  });
}
