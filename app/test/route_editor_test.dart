import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:yotavpn/config/route_rule.dart';
import 'package:yotavpn/core/fake_core_service.dart';
import 'package:yotavpn/platform/system_proxy.dart';
import 'package:yotavpn/profiles/profile_store.dart';
import 'package:yotavpn/profiles/secret_store.dart';
import 'package:yotavpn/ui/app_state.dart';
import 'package:yotavpn/ui/route_editor.dart';
import 'package:yotavpn/ui/settings_screen.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  List<RouteRule> many(int count) => [
    for (var i = 0; i < count; i++)
      RouteRule(
        id: i.toRadixString(16).padLeft(16, '0'),
        name: 'Правило $i',
        enabled: i.isEven,
        condition: RouteCondition.domain,
        values: ['h$i.example.com'],
        action: i % 3 == 0 ? RouteAction.direct : RouteAction.vpn,
        priority: i + 1,
      ),
  ];

  for (final count in const [10, 100, 1000, 5000]) {
    testWidgets('rule list of $count rows paints the first row', (tester) async {
      final rules = many(count);
      final watch = Stopwatch()..start();
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: SizedBox(width: 400, height: 600, child: RouteRuleList(rules: rules)),
          ),
        ),
      );
      await tester.pump();
      watch.stop();
      expect(watch.elapsed, lessThan(const Duration(seconds: 5)));
      expect(find.text('Правило 0'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets('selecting a direct default shows the warning and does not start the core', (tester) async {
    SharedPreferences.setMockInitialValues({});
    final core = FakeCoreService(delay: Duration.zero);
    final state = AppState(
      core: core,
      store: ProfileStore(secrets: MemorySecretStore()),
      systemProxy: NoopSystemProxy(),
    );
    addTearDown(state.dispose);
    await state.load();
    await tester.pumpWidget(MaterialApp(home: Scaffold(body: SettingsScreen(state: state))));
    await tester.pumpAndSettle();
    final mode = find.text('Только выбранное через VPN');
    await tester.scrollUntilVisible(mode, 200);
    await tester.ensureVisible(mode);
    await tester.pumpAndSettle();
    await tester.tap(mode);
    await tester.pumpAndSettle();
    expect(find.textContaining('идёт напрямую'), findsWidgets);
    expect(state.settings.routeMode, RouteMode.selected);
    expect(core.lastConfig, isNull);
  });
}
