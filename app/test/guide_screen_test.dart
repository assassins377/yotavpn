import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:yotavpn/core/fake_core_service.dart';
import 'package:yotavpn/main.dart';
import 'package:yotavpn/platform/system_proxy.dart';
import 'package:yotavpn/profiles/profile_store.dart';
import 'package:yotavpn/profiles/secret_store.dart';
import 'package:yotavpn/ui/app_state.dart';

void main() {
  testWidgets('guide tab explains the settings', (tester) async {
    SharedPreferences.setMockInitialValues({});
    final state = AppState(
      store: ProfileStore(secrets: MemorySecretStore()),
      core: FakeCoreService(delay: Duration.zero),
      systemProxy: NoopSystemProxy(),
    );
    await state.load();
    await tester.pumpWidget(YotaApp(state: state));
    await tester.tap(find.byKey(const Key('nav-guide')));
    await tester.pumpAndSettle();
    expect(find.text('Окно и служба'), findsOneWidget);
    expect(find.textContaining('служба yotavpnd'), findsOneWidget);
    await tester.scrollUntilVisible(
      find.text('Приложения напрямую'),
      300,
      scrollable: find.byType(Scrollable).first,
    );
    expect(find.textContaining('только режим TUN'), findsOneWidget);
    await tester.scrollUntilVisible(
      find.text('Российские сайты напрямую'),
      300,
      scrollable: find.byType(Scrollable).first,
    );
    expect(find.textContaining('Домены .ru, .su и .рф'), findsOneWidget);
    await tester.scrollUntilVisible(
      find.text('Экран «Трафик»'),
      300,
      scrollable: find.byType(Scrollable).first,
    );
    expect(find.text('Экран «Трафик»'), findsOneWidget);
  });
}
