import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:yotavpn/config/app_settings.dart';
import 'package:yotavpn/core/fake_core_service.dart';
import 'package:yotavpn/main.dart';
import 'package:yotavpn/platform/releases.dart';
import 'package:yotavpn/platform/system_proxy.dart';
import 'package:yotavpn/profiles/link_parser.dart';
import 'package:yotavpn/profiles/profile_store.dart';
import 'package:yotavpn/profiles/secret_store.dart';
import 'package:yotavpn/ui/app_state.dart';
import 'package:yotavpn/ui/app_theme.dart';

import 'support.dart';

AppState _state({bool? isAndroid}) => AppState(
  store: ProfileStore(secrets: MemorySecretStore()),
  core: FakeCoreService(delay: Duration.zero),
  systemProxy: NoopSystemProxy(),
  isAndroid: isAndroid,
);

Brightness _appBrightness(WidgetTester tester) => Theme.of(tester.element(find.byType(Scaffold).first)).brightness;

void main() {
  setUp(() => SharedPreferences.setMockInitialValues({}));

  test('default theme preference is system', () {
    expect(const AppSettings().theme, ThemePreference.system);
    expect(themeModeOf(ThemePreference.system), ThemeMode.system);
    expect(themeModeOf(ThemePreference.light), ThemeMode.light);
    expect(themeModeOf(ThemePreference.dark), ThemeMode.dark);
  });

  test('theme preference is persisted and restored', () async {
    final store = ProfileStore();
    for (final t in ThemePreference.values) {
      await store.saveSettings(const AppSettings().copyWith(theme: t));
      expect((await store.loadSettings()).theme, t);
    }
  });

  test('other settings survive a theme change and old settings without theme load as system', () async {
    const s = AppSettings(mode: ConnectionMode.systemProxy, ruDirect: true);
    final b = AppSettings.fromJson(s.copyWith(theme: ThemePreference.dark).toJson());
    expect(b.theme, ThemePreference.dark);
    expect(b.mode, ConnectionMode.systemProxy);
    expect(b.ruDirect, isTrue);
    final old = AppSettings.fromJson({'mode': 'tun', 'ruDirect': false});
    expect(old.theme, ThemePreference.system);
    final broken = AppSettings.fromJson({'theme': 'neon'});
    expect(broken.theme, ThemePreference.system);
  });

  test('light and dark themes carry the neutral palette and status colours', () {
    final light = buildTheme(Brightness.light);
    final dark = buildTheme(Brightness.dark);
    expect(light.colorScheme.brightness, Brightness.light);
    expect(dark.colorScheme.brightness, Brightness.dark);
    expect(light.extension<StatusColors>(), isNotNull);
    expect(dark.extension<StatusColors>(), isNotNull);
    expect(light.colorScheme.primary, themeSeed);
    expect(light.colorScheme.surfaceContainer, isNot(light.colorScheme.surface));
    expect(dark.colorScheme.surfaceContainer, isNot(dark.colorScheme.surface));
  });

  double contrast(Color a, Color b) {
    final la = a.computeLuminance(), lb = b.computeLuminance();
    final hi = la > lb ? la : lb, lo = la > lb ? lb : la;
    return (hi + 0.05) / (lo + 0.05);
  }

  test('status colours have sufficient contrast', () {
    for (final s in [StatusColors.light, StatusColors.dark]) {
      expect(contrast(s.connected, s.onConnected), greaterThanOrEqualTo(3.0));
      expect(contrast(s.connecting, s.onConnecting), greaterThanOrEqualTo(3.0));
      expect(contrast(s.error, s.onError), greaterThanOrEqualTo(3.0));
      expect(contrast(s.idle, s.onIdle), greaterThanOrEqualTo(3.0));
      expect(contrast(s.logText, s.logBackground), greaterThanOrEqualTo(4.5));
      expect(contrast(s.logWarn, s.logBackground), greaterThanOrEqualTo(4.5));
      expect(contrast(s.logError, s.logBackground), greaterThanOrEqualTo(4.5));
    }
    final light = buildTheme(Brightness.light).colorScheme;
    expect(contrast(StatusColors.light.connected, light.surface), greaterThanOrEqualTo(4.5));
    expect(contrast(StatusColors.light.connecting, light.surface), greaterThanOrEqualTo(4.5));

    for (final scheme in [light, buildTheme(Brightness.dark).colorScheme]) {
      expect(contrast(scheme.primary, scheme.onPrimary), greaterThanOrEqualTo(4.5));
      expect(contrast(scheme.onSurfaceVariant, scheme.surface), greaterThanOrEqualTo(4.5));
    }
  });

  for (final (pref, expected) in [(ThemePreference.light, Brightness.light), (ThemePreference.dark, Brightness.dark)]) {
    testWidgets('app builds in ${pref.name} theme and opens the compact navigation', (tester) async {
      final state = _state();
      await state.load();
      await state.updateSettings((s) => s.copyWith(theme: pref));
      await tester.pumpWidget(YotaApp(state: state));
      expect(_appBrightness(tester), expected);
      expect(find.text('Отключено'), findsOneWidget);
      await tester.tap(find.byKey(const Key('profile-button')));
      await tester.pumpAndSettle();
      expect(find.text('Вставить'), findsOneWidget);
      await tester.tap(find.byTooltip('Назад'));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('nav-settings')));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Диагностика'));
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('mode-label')), findsOneWidget);
      await tester.tap(find.byTooltip('Назад'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Логи'));
      await tester.pumpAndSettle();
      expect(find.text('Логов пока нет'), findsOneWidget);
      await tester.tap(find.byTooltip('Назад'));
      await tester.pumpAndSettle();
      await tester.scrollUntilVisible(find.text('Тема оформления'), 300, scrollable: find.byType(Scrollable).last);
      expect(find.text('Тема оформления'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets('system preference follows the platform brightness', (tester) async {
    tester.platformDispatcher.platformBrightnessTestValue = Brightness.light;
    addTearDown(tester.platformDispatcher.clearPlatformBrightnessTestValue);
    final state = _state();
    await state.load();
    await tester.pumpWidget(YotaApp(state: state));
    expect(_appBrightness(tester), Brightness.light);
    tester.platformDispatcher.platformBrightnessTestValue = Brightness.dark;
    await tester.pumpAndSettle();
    expect(_appBrightness(tester), Brightness.dark);
  });

  testWidgets('updates remain reachable on a narrow phone with large text', (tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(320, 640);
    tester.platformDispatcher.textScaleFactorTestValue = 1.4;
    addTearDown(tester.view.resetDevicePixelRatio);
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
    final state = _state(isAndroid: true);
    await state.load();
    await tester.pumpWidget(YotaApp(state: state));
    await tester.tap(find.byTooltip('Обновления · v$appVersion'));
    await tester.pumpAndSettle();
    expect(find.text('Проверить').hitTestable(), findsOneWidget);
    expect(tester.takeException(), isNull);
    await tester.tap(find.text('Закрыть'));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('connect-button')).hitTestable(), findsOneWidget);
  });

  testWidgets('Android keeps the connect action visible on a narrow screen with larger text', (tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(320, 640);
    tester.platformDispatcher.textScaleFactorTestValue = 1.25;
    addTearDown(tester.view.resetDevicePixelRatio);
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
    final state = _state(isAndroid: true);
    await state.load();
    await tester.pumpWidget(YotaApp(state: state));
    await tester.pumpAndSettle();
    expect(find.byType(NavigationBar), findsOneWidget);
    final action = find.byKey(const Key('connect-button'));
    expect(action.hitTestable(), findsOneWidget);
    final size = tester.getSize(action);
    expect(size.width, closeTo(size.height, 1));
    expect(size.width, inInclusiveRange(112, 150));
    expect(tester.getBottomRight(action).dy, lessThan(tester.getTopLeft(find.byType(NavigationBar)).dy));
    expect(tester.takeException(), isNull);
  });

  testWidgets('desktop centers the connection panel and retains the current page when resized', (tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(1200, 760);
    addTearDown(tester.view.resetDevicePixelRatio);
    addTearDown(tester.view.resetPhysicalSize);
    final state = _state(isAndroid: false);
    await state.load();
    await tester.pumpWidget(YotaApp(state: state));
    await tester.pumpAndSettle();
    expect(find.byType(NavigationBar), findsOneWidget);
    final panel = find.byKey(const Key('connection-panel'));
    final profile = find.byKey(const Key('profile-button'));
    final action = find.byKey(const Key('connect-button'));
    expect(tester.getSize(profile).width, 400);
    expect(tester.getSize(action).width, closeTo(tester.getSize(action).height, 1));
    expect(tester.getBottomRight(action).dy, lessThan(tester.getTopLeft(find.text('Отключено')).dy));
    expect(tester.getBottomRight(find.text('Отключено')).dy, lessThan(tester.getTopLeft(profile).dy));
    expect(tester.getCenter(panel).dx, closeTo(600, 2));

    await tester.tap(profile);
    await tester.pumpAndSettle();
    expect(find.text('Вставить'), findsOneWidget);

    tester.view.physicalSize = const Size(720, 620);
    await tester.pumpAndSettle();
    expect(find.byTooltip('Назад'), findsOneWidget);
    expect(find.text('Вставить'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('server picker selects a saved profile on a narrow screen', (tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(320, 640);
    tester.platformDispatcher.textScaleFactorTestValue = 1.4;
    addTearDown(tester.view.reset);
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);

    final state = _state(isAndroid: true);
    addTearDown(state.dispose);
    await state.load();
    final first = parseLink(linkA).copyWith(name: 'Первый сервер');
    final second = parseLink(linkB).copyWith(name: 'Второй сервер');
    state.profiles = [first, second];
    state.selectedId = first.id;
    await tester.pumpWidget(YotaApp(state: state));
    await tester.tap(find.byKey(const Key('profile-button')));
    await tester.pumpAndSettle();
    expect(find.text('Управление профилями'), findsOneWidget);
    await tester.tap(find.byKey(ValueKey('profile-choice-${second.id}')));
    await tester.pumpAndSettle();
    expect(state.selectedId, second.id);
    expect(find.text('Второй сервер'), findsOneWidget);
    expect(find.text('Отключено'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('switching theme in settings applies instantly and is saved', (tester) async {
    final state = _state();
    await state.load();
    await state.updateSettings((s) => s.copyWith(theme: ThemePreference.light));
    await tester.pumpWidget(YotaApp(state: state));
    await tester.tap(find.byKey(const Key('nav-settings')));
    await tester.pumpAndSettle();
    expect(_appBrightness(tester), Brightness.light);
    await tester.scrollUntilVisible(find.text('Тёмная'), 300, scrollable: find.byType(Scrollable).last);
    await tester.pumpAndSettle();
    await tester.tap(find.text('Тёмная'));
    await tester.pumpAndSettle();
    expect(state.settings.theme, ThemePreference.dark);
    expect(_appBrightness(tester), Brightness.dark);
    await tester.scrollUntilVisible(find.text('Светлая'), 300, scrollable: find.byType(Scrollable).last);
    await tester.pumpAndSettle();
    await tester.tap(find.text('Светлая'));
    await tester.pumpAndSettle();
    expect(_appBrightness(tester), Brightness.light);
    expect((await ProfileStore().loadSettings()).theme, ThemePreference.light);
  });
}
