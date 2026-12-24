import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:yotavpn/config/app_settings.dart';
import 'package:yotavpn/config/config_generator.dart';
import 'package:yotavpn/core/fake_core_service.dart';
import 'package:yotavpn/platform/system_proxy.dart';
import 'package:yotavpn/profiles/link_parser.dart';
import 'package:yotavpn/profiles/profile_store.dart';
import 'package:yotavpn/profiles/secret_store.dart';
import 'package:yotavpn/ui/android_apps_dialog.dart';
import 'package:yotavpn/ui/app_state.dart';
import 'package:yotavpn/ui/settings_screen.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const browser = 'com.android.chrome';
  const game = 'com.example.game';

  setUp(() => SharedPreferences.setMockInitialValues({}));

  test(
    'Android tunnel includes only the selected packages or excludes them',
    () {
      final profile = parseLink('hy2://test@first.example.com:443#First');
      const selected = AppSettings(
        androidSplit: AndroidSplit.onlySelected,
        androidPackages: [
          browser,
          yotaVpnAndroidPackage,
          'not a package',
          browser,
        ],
      );
      final stored = AppSettings.fromJson(selected.toJson());
      expect(stored.androidPackages, [browser]);
      expect(stored.sameConnectionAs(selected), isTrue);
      expect(stored.sameConnectionAs(const AppSettings()), isFalse);

      final included =
          const ConfigGenerator(android: true)
                  .generate(profile, stored)['inbounds']
              as List;
      expect((included.single as Map)['include_package'], [browser]);
      expect((included.single as Map).containsKey('exclude_package'), isFalse);

      final excluded =
          const ConfigGenerator(android: true).generate(
                profile,
                stored.copyWith(
                  androidSplit: AndroidSplit.exceptSelected,
                  androidPackages: [game, browser],
                ),
              )['inbounds']
              as List;
      expect((excluded.single as Map)['exclude_package'], [game, browser]);
      expect((excluded.single as Map).containsKey('include_package'), isFalse);

      for (final settings in [
        const AppSettings(),
        stored.copyWith(androidSplit: AndroidSplit.all),
        const AppSettings(androidSplit: AndroidSplit.onlySelected),
      ]) {
        final inbound =
            const ConfigGenerator(android: true)
                    .generate(profile, settings)['inbounds']
                    .single
                as Map;
        expect(inbound.containsKey('include_package'), isFalse);
        expect(inbound.containsKey('exclude_package'), isFalse);
      }

      final desktop =
          const ConfigGenerator().generate(profile, stored)['inbounds'].single
              as Map;
      expect(desktop.containsKey('include_package'), isFalse);
    },
  );

  testWidgets('settings screen saves the chosen Android apps', (tester) async {
    final state = AppState(
      core: FakeCoreService(delay: Duration.zero),
      store: ProfileStore(secrets: MemorySecretStore()),
      systemProxy: NoopSystemProxy(),
      isAndroid: true,
    );
    addTearDown(state.dispose);
    await state.load();

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: SettingsScreen(
            state: state,
            loadAndroidApps: () async => const [
              AndroidApp(packageName: browser, label: 'Chrome'),
              AndroidApp(packageName: game, label: 'Game'),
            ],
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    await tester.tap(find.text('Только выбранные'));
    await tester.pumpAndSettle();
    await tester.scrollUntilVisible(find.text('Список пуст'), 160);
    expect(find.text('Список пуст'), findsOneWidget);

    await tester.tap(find.text('Выбрать приложения'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Chrome'));
    await tester.tap(find.text('Готово'));
    await tester.pumpAndSettle();

    expect(state.settings.androidSplit, AndroidSplit.onlySelected);
    expect(state.settings.androidPackages, [browser]);
    expect(find.text(browser), findsOneWidget);
  });
}
