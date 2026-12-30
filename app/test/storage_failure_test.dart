import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:yotavpn/profiles/profile.dart';
import 'package:yotavpn/profiles/profile_store.dart';
import 'package:yotavpn/profiles/secret_store.dart';
import 'package:yotavpn/ui/app_state.dart';
import 'package:yotavpn/ui/profiles_screen.dart';
import 'package:yotavpn/ui/settings_screen.dart';

import 'support.dart';

/// Models the optimistic cache of SharedPreferences and a backend write failure.
class _RejectingPreferences implements SharedPreferences {
  final _stored = <String, String?>{};
  final _cache = <String, String?>{};
  String? rejectedKey;
  bool throwOnWrite = false;

  @override
  String? getString(String key) => _cache[key];

  @override
  Future<bool> setString(String key, String value) => _write(key, value);

  @override
  Future<bool> remove(String key) => _write(key, null);

  Future<bool> _write(String key, String? value) async {
    _cache[key] = value;
    if (key == rejectedKey) {
      if (throwOnWrite) throw StateError('Backend write failed');
      return false;
    }
    _stored[key] = value;
    return true;
  }

  @override
  Future<void> reload() async {
    _cache
      ..clear()
      ..addAll(_stored);
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  late _RejectingPreferences preferences;
  late ProfileStore store;
  late AppState state;

  setUp(() {
    // SessionHistory reads the shared instance separately from ProfileStore.
    SharedPreferences.setMockInitialValues({});
    preferences = _RejectingPreferences();
    store = ProfileStore(secrets: MemorySecretStore(), loadPreferences: () async => preferences);
    state = newState(store);
    addTearDown(state.dispose);
  });

  test('failed profile writes preserve the list and detours and allow a retry', () async {
    await state.importText('$linkA\n$linkB');
    final ids = state.profiles.map((profile) => profile.id).toList();
    preferences.rejectedKey = 'profiles.v1';

    await expectLater(state.importText(linkC), throwsA(isA<ProfileStorageException>()));
    await expectLater(state.setDetour(ids.first, ids.last), throwsA(isA<ProfileStorageException>()));
    await expectLater(state.deleteProfile(ids.first), throwsA(isA<ProfileStorageException>()));
    expect(state.profiles.map((profile) => profile.id), ids);
    expect(state.profiles.first.detourId, isNull);
    expect((await store.loadProfiles()).map((profile) => profile.id), ids);
    expect(state.selectedId, ids.first);

    preferences.rejectedKey = null;
    await state.importText(linkC);
    expect(state.profiles.map((profile) => profile.name), ['A', 'B', 'C']);
  });

  test('metadata failure rolls back replaced and newly created credentials', () async {
    await state.importText(linkA);
    final original = state.profiles.single;
    final changed = Profile.fromJson({...original.toJson(), 'password': 'new-password'});
    final added = Profile.fromJson({...original.toJson(), 'id': 'new-id'});
    final secrets = store.secrets as MemorySecretStore;
    final before = Map.of(secrets.values);
    preferences.rejectedKey = 'profiles.v1';
    await expectLater(store.saveProfiles([changed, added]), throwsA(isA<ProfileStorageException>()));
    expect(secrets.values, before);
    expect((await store.loadProfiles()).single.password, original.password);
  });

  test('a rejected or thrown settings write preserves the saved values', () async {
    await state.load();
    preferences.rejectedKey = 'settings.v1';
    for (final throws in [false, true]) {
      preferences.throwOnWrite = throws;
      await expectLater(
        state.updateSettings((settings) => settings.copyWith(enableIpv6: true)),
        throwsA(isA<ProfileStorageException>()),
      );
      expect(state.settings.enableIpv6, isFalse);
      expect((await store.loadSettings()).enableIpv6, isFalse);
    }
  });

  test('a failed selection write preserves the selected server', () async {
    await state.importText('$linkA\n$linkB');
    final selected = state.selectedId;
    preferences.rejectedKey = 'selected.v1';

    await expectLater(state.select(state.profiles.last.id), throwsA(isA<ProfileStorageException>()));
    expect(state.selectedId, selected);
    expect(await store.loadSelectedId(), selected);
  });

  test('a failed selection removal retains a successfully saved profile list', () async {
    await state.importText(linkA);
    final id = state.selectedId!;
    preferences.rejectedKey = 'selected.v1';

    await expectLater(
      state.deleteProfile(id),
      throwsA(
        isA<ProfileStorageException>().having(
          (error) => error.message,
          'message',
          contains('Список профилей сохранён'),
        ),
      ),
    );
    expect(state.profiles, isEmpty);
    expect(await store.loadProfiles(), isEmpty);
    expect(state.selectedId, id);
    expect(await store.loadSelectedId(), id);
    expect(state.selected, isNull);
  });

  testWidgets('profile import shows a storage error and keeps the list unchanged', (tester) async {
    await state.load();
    preferences.rejectedKey = 'profiles.v1';
    await tester.pumpWidget(MaterialApp(home: ProfilesScreen(state: state)));
    await tester.tap(find.byTooltip('Ввести вручную'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField), linkA);
    await tester.tap(find.widgetWithText(FilledButton, 'Добавить'));
    await tester.pumpAndSettle();

    expect(find.text('Не удалось сохранить данные приложения.'), findsOneWidget);
    expect(state.profiles, isEmpty);
    expect(tester.takeException(), isNull);
  });

  testWidgets('settings screen reports a rejected preference write', (tester) async {
    await state.load();
    preferences.rejectedKey = 'settings.v1';
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(body: SettingsScreen(state: state)),
      ),
    );
    await tester.tap(find.text('Автопереподключение'));
    await tester.pumpAndSettle();

    expect(find.text('Не удалось сохранить данные приложения.'), findsOneWidget);
    expect(state.settings.autoReconnect, isTrue);
    expect(tester.takeException(), isNull);
  });
}
