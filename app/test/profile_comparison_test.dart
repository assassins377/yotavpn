import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:yotavpn/core/fake_core_service.dart';
import 'package:yotavpn/core/profile_check.dart';
import 'package:yotavpn/main.dart';
import 'package:yotavpn/platform/system_proxy.dart';
import 'package:yotavpn/profiles/profile.dart';
import 'package:yotavpn/profiles/profile_store.dart';
import 'package:yotavpn/profiles/secret_store.dart';
import 'package:yotavpn/ui/app_state.dart';

class _TrackingState extends AppState {
  _TrackingState()
    : super(
        core: FakeCoreService(delay: Duration.zero),
        store: ProfileStore(secrets: MemorySecretStore()),
        systemProxy: NoopSystemProxy(),
      );

  final checkedIds = <String>[];

  @override
  Future<ProfileCheckResult> checkProfileById(String id) {
    checkedIds.add(id);
    return super.checkProfileById(id);
  }
}

void main() {
  testWidgets('compares only checked profiles without changing the active selection', (tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(320, 640);
    tester.platformDispatcher.textScaleFactorTestValue = 1.4;
    addTearDown(tester.view.resetDevicePixelRatio);
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
    SharedPreferences.setMockInitialValues({});

    final selected = Profile(
      name: 'Профиль VLESS',
      type: ProfileType.vless,
      server: 'fe80::1',
      port: 443,
      uuid: '11111111-2222-4333-8444-555555555555',
    );
    final udp = Profile(
      name: '203.0.113.19',
      type: ProfileType.hysteria2,
      server: '203.0.113.19',
      port: 443,
      password: 'example',
    );
    final unchecked = Profile(name: 'Другой профиль', type: ProfileType.vless, server: 'fe80::2', port: 443);
    final state = _TrackingState();
    addTearDown(state.dispose);
    await state.load();
    state.profiles = [selected, udp, unchecked];
    state.selectedId = selected.id;

    await tester.pumpWidget(YotaApp(state: state));
    await tester.tap(find.byKey(const Key('nav-settings')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Диагностика'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Сравнить профили'));
    await tester.pumpAndSettle();

    final check = find.widgetWithText(FilledButton, 'Проверить выбранные');
    expect(tester.widget<FilledButton>(check).onPressed, isNull);
    expect(find.text('203.0.***.***'), findsOneWidget);
    expect(find.text('203.0.113.19'), findsNothing);
    expect(state.checkedIds, isEmpty);

    await tester.tap(find.byKey(ValueKey(udp.id)));
    await tester.pump();
    await tester.tap(check);
    await tester.pumpAndSettle();

    expect(state.checkedIds, [selected.id, udp.id]);
    expect(state.selectedId, selected.id);
    expect(find.textContaining(ProfileCheckStatus.reservedAddress.label), findsOneWidget);
    final udpResult = find.textContaining(ProfileCheckStatus.udpResolved.label);
    final list = find.descendant(of: find.byType(AlertDialog), matching: find.byType(ListView));
    final resultsList = find.descendant(of: list, matching: find.byType(Scrollable));
    await tester.scrollUntilVisible(udpResult, 100, scrollable: resultsList);
    expect(udpResult, findsOneWidget);
    expect(find.textContaining('203.0.113.19'), findsNothing);
    expect(tester.takeException(), isNull);

    await tester.tap(find.text('Закрыть'));
    await tester.pumpAndSettle();
    expect(find.text('Проверить профиль'), findsOneWidget);
  });
}
