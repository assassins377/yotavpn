import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:yotavpn/core/fake_core_service.dart';
import 'package:yotavpn/main.dart';
import 'package:yotavpn/platform/system_proxy.dart';
import 'package:yotavpn/profiles/profile.dart';
import 'package:yotavpn/profiles/profile_store.dart';
import 'package:yotavpn/profiles/secret_store.dart';
import 'package:yotavpn/ui/app_state.dart';
import 'package:flutter/services.dart';
import 'package:yotavpn/ui/profile_picker_sheet.dart';
import 'package:yotavpn/platform/releases.dart';
import 'package:yotavpn/ui/update_dialog.dart';

void main() {
  testWidgets('tray opens one picker and ignores removed profiles', (
    tester,
  ) async {
    SharedPreferences.setMockInitialValues({});
    final state = AppState(
      core: FakeCoreService(delay: Duration.zero),
      store: ProfileStore(secrets: MemorySecretStore()),
      systemProxy: NoopSystemProxy(),
    );
    addTearDown(state.dispose);
    await state.load();
    Profile profile(String name) => Profile(
      name: name,
      type: ProfileType.vless,
      server: 'example.org',
      port: 443,
    );
    final first = profile('First');
    final second = profile('Second');
    state.profiles = [first, second];
    state.selectedId = first.id;
    await tester.pumpWidget(YotaApp(state: state));
    void pick() {
      tester.binding.defaultBinaryMessenger.handlePlatformMessage(
        'io.yotavpn/tray',
        const StandardMethodCodec().encodeMethodCall(
          const MethodCall('pickProfile'),
        ),
        null,
      );
    }

    pick();
    await tester.pumpAndSettle();
    pick();
    await tester.pumpAndSettle();
    expect(find.byType(ProfilePickerSheet), findsOneWidget);
    await tester.tap(find.byKey(ValueKey('profile-choice-${second.id}')));
    await tester.pumpAndSettle();
    expect(state.selectedId, second.id);
    expect(find.byType(ProfilePickerSheet), findsNothing);
    state.profiles = [second];
    await state.select(first.id);
    expect(state.selectedId, second.id);
    state.profiles = [];
    pick();
    await tester.pumpAndSettle();
    expect(find.byType(ProfilePickerSheet), findsNothing);
    expect(find.text('Профили'), findsWidgets);
  });

  testWidgets('tray opens the picker above an open dialog or pushed route', (
    tester,
  ) async {
    SharedPreferences.setMockInitialValues({});
    final state = AppState(
      core: FakeCoreService(delay: Duration.zero),
      store: ProfileStore(secrets: MemorySecretStore()),
      systemProxy: NoopSystemProxy(),
    );
    addTearDown(state.dispose);
    await state.load();
    Profile profile(String name) => Profile(
      name: name,
      type: ProfileType.vless,
      server: 'example.org',
      port: 443,
    );
    final first = profile('First');
    final second = profile('Second');
    state.profiles = [first, second];
    state.selectedId = first.id;
    await tester.pumpWidget(YotaApp(state: state));
    void pick() {
      tester.binding.defaultBinaryMessenger.handlePlatformMessage(
        'io.yotavpn/tray',
        const StandardMethodCodec().encodeMethodCall(
          const MethodCall('pickProfile'),
        ),
        null,
      );
    }

    // A dialog is open.
    await tester.tap(find.text('v$appVersion'));
    await tester.pumpAndSettle();
    expect(find.byType(UpdateDialog), findsOneWidget);
    pick();
    await tester.pumpAndSettle();
    expect(find.byType(ProfilePickerSheet), findsOneWidget);
    pick();
    await tester.pumpAndSettle();
    expect(find.byType(ProfilePickerSheet), findsOneWidget);
    await tester.tap(find.byKey(ValueKey('profile-choice-${second.id}')));
    await tester.pumpAndSettle();
    expect(state.selectedId, second.id);
    expect(find.byType(ProfilePickerSheet), findsNothing);
    expect(find.byType(UpdateDialog), findsOneWidget);
    Navigator.of(tester.element(find.byType(UpdateDialog))).pop();
    await tester.pumpAndSettle();
    expect(find.byType(UpdateDialog), findsNothing);

    // A pushed page is open.
    await tester.tap(find.byKey(const ValueKey('nav-traffic')));
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('История подключений'));
    await tester.pumpAndSettle();
    expect(find.byTooltip('Назад'), findsOneWidget);
    pick();
    await tester.pumpAndSettle();
    expect(find.byType(ProfilePickerSheet), findsOneWidget);
    await tester.tap(find.byKey(ValueKey('profile-choice-${first.id}')));
    await tester.pumpAndSettle();
    expect(state.selectedId, first.id);
    expect(find.byType(ProfilePickerSheet), findsNothing);
    expect(find.byTooltip('Назад'), findsOneWidget);
  });
}
