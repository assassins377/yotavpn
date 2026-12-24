import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:yotavpn/config/app_settings.dart';
import 'package:yotavpn/config/route_rule.dart';
import 'package:yotavpn/core/fake_core_service.dart';
import 'package:yotavpn/platform/system_proxy.dart';
import 'package:yotavpn/profiles/profile_store.dart';
import 'package:yotavpn/profiles/secret_store.dart';
import 'package:yotavpn/ui/app_state.dart';
import 'package:yotavpn/ui/settings_screen.dart';

import 'settings_finder.dart';

void main() {
  Future<AppState> open(WidgetTester tester, RouteMode mode) async {
    SharedPreferences.setMockInitialValues({});
    final state = AppState(
      core: FakeCoreService(delay: Duration.zero),
      store: ProfileStore(secrets: MemorySecretStore()),
      systemProxy: NoopSystemProxy(),
      isAndroid: false,
    );
    addTearDown(state.dispose);
    await state.load();
    await state.updateSettings(
      (s) => s.copyWith(
        routeMode: mode,
        customDefault: RouteAction.block,
        mode: ConnectionMode.systemProxy,
      ),
    );
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(body: SettingsScreen(state: state)),
      ),
    );
    await tester.pumpAndSettle();
    return state;
  }

  testWidgets('route and DNS hints follow the chosen default', (tester) async {
    final state = await open(tester, RouteMode.all);
    await tester.scrollUntilVisible(
      find.text('Российские сайты напрямую'),
      200,
    );
    expect(
      find.textContaining('выберите «VPN с исключениями»'),
      findsOneWidget,
    );
    final selected = find.text('Только выбранное через VPN');
    await tester.scrollUntilVisible(selected.hitTestable(), 160);
    await tester.tap(selected);
    await tester.pumpAndSettle();
    expect(state.settings.routeMode, RouteMode.selected);
    await tester.scrollUntilVisible(find.text('DNS через прокси (DoH)'), 150);
    expect(find.textContaining('используется DNS устройства'), findsOneWidget);
  });

  testWidgets('narrow settings with large text keep help readable', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(320, 640);
    tester.view.devicePixelRatio = 1;
    tester.platformDispatcher.textScaleFactorTestValue = 1.4;
    addTearDown(tester.view.reset);
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
    final state = await open(tester, RouteMode.custom);
    final before = state.settings;
    for (final hint in [
      'игнорируют настройки прокси',
      'при обрыве VPN',
      'если ни одно правило',
      'Запросы без подходящего правила блокируются',
      'Оставьте 0',
      'Версия пригодится',
    ]) {
      await tester.scrollUntilVisible(
        find.textContaining(hint),
        200,
        scrollable: settingsScroll,
      );
      expect(tester.takeException(), isNull);
    }
    expect(state.settings, same(before));
  });
}
