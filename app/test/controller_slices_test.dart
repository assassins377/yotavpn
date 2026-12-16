import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:yotavpn/profiles/profile_store.dart';
import 'package:yotavpn/profiles/secret_store.dart';

import 'support.dart';

void main() {
  setUp(() => SharedPreferences.setMockInitialValues({}));

  test('each screen listens to its own slice', () async {
    final state = newState(ProfileStore(secrets: MemorySecretStore()));
    addTearDown(state.dispose);
    await state.load();

    var profiles = 0;
    var settings = 0;
    var logs = 0;
    state.profilesScreenListenable.addListener(() => profiles++);
    state.themeListenable.addListener(() => settings++);
    state.logsListenable.addListener(() => logs++);

    state.clearLogs();
    expect(logs, 1);
    expect(profiles, 0);
    expect(settings, 0);

    await state.updateSettings((current) => current.copyWith(blockQuic: true));
    expect(settings, 1);
    expect(profiles, 0);
    expect(state.settings.blockQuic, isTrue);
  });
}
