import 'package:flutter/foundation.dart' show Key;
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart' show Scrollable;
import 'package:shared_preferences/shared_preferences.dart';
import 'package:yotavpn/core/fake_core_service.dart';
import 'package:yotavpn/main.dart';
import 'package:yotavpn/platform/system_proxy.dart';
import 'package:yotavpn/profiles/profile_store.dart';
import 'package:yotavpn/profiles/secret_store.dart';
import 'package:yotavpn/ui/app_state.dart';

void main() {
  testWidgets('home screen renders in Russian and navigates', (tester) async {
    SharedPreferences.setMockInitialValues({});
    final state = AppState(
      store: ProfileStore(secrets: MemorySecretStore()),
      core: FakeCoreService(delay: Duration.zero),
      systemProxy: NoopSystemProxy(),
    );
    await state.load();
    await tester.pumpWidget(YotaApp(state: state));
    expect(find.text('Отключено'), findsOneWidget);
    expect(find.text('Выбрать профиль'), findsOneWidget);
    await tester.tap(find.byKey(const Key('nav-settings')));
    await tester.pumpAndSettle();
    final ruDirect = find.text('Российские сайты напрямую');
    await tester.scrollUntilVisible(ruDirect, 180, scrollable: find.byType(Scrollable).first);
    expect(ruDirect, findsOneWidget);
  });
}
