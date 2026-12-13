import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:yotavpn/core/fake_core_service.dart';
import 'package:yotavpn/profiles/profile_store.dart';
import 'package:yotavpn/profiles/secret_store.dart';
import 'package:yotavpn/ui/app_state.dart';
import 'package:yotavpn/ui/home_screen.dart';
import 'package:yotavpn/ui/profiles_screen.dart';

import 'support.dart';

/// Server address the (fake) core was started with.
String _coreServer(FakeCoreService c) =>
    ((jsonDecode(c.lastConfig!) as Map)['outbounds'] as List).first['server'] as String;

Future<AppState> _ready(FakeCoreService core) async {
  final s = newState(ProfileStore(secrets: MemorySecretStore()), core: core);
  await s.init();
  await s.importText('$linkA\n$linkB\n$linkC');
  await s.select(s.profiles[0].id); // A
  return s;
}

String idOf(AppState s, String name) => s.profiles.firstWhere((p) => p.name == name).id;

void main() {
  setUp(() => SharedPreferences.setMockInitialValues({}));

  group('active profile (AppState)', () {
    test('connect records the profile the core was started with', () async {
      final core = FakeCoreService(delay: Duration.zero);
      final s = await _ready(core);
      expect(s.activeProfile, isNull);
      expect(s.effectiveProfile!.name, 'A');
      await s.connect();
      expect(s.activeProfile!.name, 'A');
      expect(s.effectiveProfile!.name, 'A');
      expect(s.reconnectNeeded, isFalse);
    });

    test('selecting B while connected keeps A active until reconnect', () async {
      final core = FakeCoreService(delay: Duration.zero);
      final s = await _ready(core);
      await s.connect();
      await s.select(idOf(s, 'B'));
      expect(s.selected!.name, 'B');
      expect(s.activeProfile!.name, 'A');
      expect(s.effectiveProfile!.name, 'A');
      expect(s.profileChangeRequiresReconnect, isTrue);
      expect(s.reconnectNeeded, isTrue);
      expect(s.reconnectNote, 'Выбран профиль «B» — применится после ручного переподключения');
      expect(_coreServer(core), 'a.example.com');

      await s.select(idOf(s, 'A')); // back to the running profile
      expect(s.reconnectNeeded, isFalse);
      expect(s.reconnectNote, isNull);

      await s.select(idOf(s, 'B'));
      await s.disconnect();
      expect(s.activeProfile, isNull);
      expect(s.effectiveProfile!.name, 'B');
      expect(s.reconnectNeeded, isFalse);
      await s.connect();
      expect(s.effectiveProfile!.name, 'B');
      expect(_coreServer(core), 'b.example.com');
      expect(s.reconnectNeeded, isFalse);
    });

    test('deleting the active profile while connected keeps showing it', () async {
      final core = FakeCoreService(delay: Duration.zero);
      final s = await _ready(core);
      await s.connect();
      await s.deleteProfile(idOf(s, 'A'));
      expect(s.profiles.map((p) => p.name), isNot(contains('A')));
      expect(s.effectiveProfile!.name, 'A');
      expect(s.profileChangeRequiresReconnect, isTrue);
      expect(s.reconnectNote, startsWith('Выбран профиль «'));
      await s.disconnect();
      expect(s.effectiveProfile!.name, isNot('A'));
    });

    test('deleting every profile while connected keeps showing the active one', () async {
      final s = await _ready(FakeCoreService(delay: Duration.zero));
      await s.connect();
      for (final p in [...s.profiles]) {
        await s.deleteProfile(p.id);
      }
      expect(s.selected, isNull);
      expect(s.effectiveProfile!.name, 'A');
      expect(s.reconnectNote, 'Активный профиль удалён — применится после ручного переподключения');
    });

    test('changing the detour of the active profile requires reconnect', () async {
      final s = await _ready(FakeCoreService(delay: Duration.zero));
      await s.connect();
      await s.setDetour(idOf(s, 'A'), idOf(s, 'C'));
      expect(s.effectiveProfile!.name, 'A');
      expect(s.effectiveProfile!.detourId, isNull); // snapshot: runs without cascade
      expect(s.effectiveDetourOf(s.effectiveProfile!), isNull);
      expect(s.profileChangeRequiresReconnect, isTrue);
      expect(s.reconnectNote, 'Профиль изменён — применится после ручного переподключения');
      await s.setDetour(idOf(s, 'A'), null);
      expect(s.reconnectNeeded, isFalse);
    });

    test('changing an unrelated profile does not require reconnect', () async {
      final s = await _ready(FakeCoreService(delay: Duration.zero));
      await s.connect();
      await s.setDetour(idOf(s, 'B'), idOf(s, 'C'));
      await s.importText('trojan://pw-d@d.example.com:443#D');
      expect(s.reconnectNeeded, isFalse);
    });

    test('deleting the detour profile of the running chain requires reconnect', () async {
      final s = await _ready(FakeCoreService(delay: Duration.zero));
      await s.setDetour(idOf(s, 'A'), idOf(s, 'C'));
      await s.connect();
      expect(s.effectiveDetourOf(s.effectiveProfile!)!.name, 'C');
      await s.deleteProfile(idOf(s, 'C'));
      expect(s.effectiveDetourOf(s.effectiveProfile!)!.name, 'C'); // as the connection uses it
      expect(s.profileChangeRequiresReconnect, isTrue);
    });

    test('a failed start leaves no active profile', () async {
      final s = await _ready(FakeCoreService(delay: Duration.zero, failStart: true));
      await s.connect();
      expect(s.activeProfile, isNull);
      await s.select(idOf(s, 'B'));
      expect(s.effectiveProfile!.name, 'B');
      expect(s.reconnectNeeded, isFalse);
    });

    test('the core stopping by itself clears the active profile', () async {
      final core = FakeCoreService(delay: Duration.zero);
      final s = await _ready(core);
      await s.connect();
      await s.select(idOf(s, 'B'));
      await core.stop();
      await Future<void>.delayed(Duration.zero);
      expect(s.activeProfile, isNull);
      expect(s.effectiveProfile!.name, 'B');
    });

    test('profile and settings changes are reported together', () async {
      final s = await _ready(FakeCoreService(delay: Duration.zero));
      await s.connect();
      await s.select(idOf(s, 'B'));
      await s.updateSettings((c) => c.copyWith(ruDirect: !c.ruDirect));
      expect(s.settingsChangeRequiresReconnect, isTrue);
      expect(s.profileChangeRequiresReconnect, isTrue);
      expect(s.reconnectNote, startsWith('Выбран профиль «B», новые настройки ('));
    });
  });

  group('home screen active profile', () {
    Widget app(AppState s) => MaterialApp(
      home: ListenableBuilder(
        listenable: s,
        builder: (_, _) => Scaffold(
          body: Column(
            children: [
              Expanded(
                child: HomeScreen(state: s, onOpenProfiles: () {}),
              ),
              Expanded(child: ProfilesScreen(state: s)),
            ],
          ),
        ),
      ),
    );

    testWidgets('connect A, select B: home keeps A and shows the reconnect note; after disconnect it shows B', (
      tester,
    ) async {
      tester.view.physicalSize = const Size(900, 2400);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final s = await tester.runAsync(() => _ready(FakeCoreService(delay: Duration.zero))) as AppState;
      await tester.runAsync(s.connect);
      await tester.pumpWidget(app(s));
      expect(find.widgetWithText(ListTile, 'A'), findsWidgets);
      expect(find.byKey(const Key('reconnect-note')), findsNothing);

      // Select B in the profiles list.
      await tester.tap(find.widgetWithText(ListTile, 'B').last);
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 30)));
      await tester.pump();
      expect(s.selected!.name, 'B');
      final home = find.byType(HomeScreen);
      expect(find.descendant(of: home, matching: find.text('A')), findsOneWidget);
      expect(find.descendant(of: home, matching: find.text('B')), findsNothing);
      expect(find.text('Выбран профиль «B» — применится после ручного переподключения'), findsOneWidget);
      expect(find.text('Подключено'), findsOneWidget); // marked on A in the list

      await tester.runAsync(s.disconnect);
      await tester.pump();
      expect(find.descendant(of: home, matching: find.text('B')), findsOneWidget);
      expect(find.byKey(const Key('reconnect-note')), findsNothing);
      expect(find.text('Подключено'), findsNothing);
    });

    testWidgets('deleting the active profile while connected keeps it on the home screen', (tester) async {
      final s = await tester.runAsync(() => _ready(FakeCoreService(delay: Duration.zero))) as AppState;
      await tester.runAsync(s.connect);
      await tester.runAsync(() => s.deleteProfile(idOf(s, 'A')));
      await tester.pumpWidget(app(s));
      final home = find.byType(HomeScreen);
      expect(find.descendant(of: home, matching: find.text('A')), findsOneWidget);
      expect(find.byKey(const Key('reconnect-note')), findsOneWidget);
    });
  });
}
