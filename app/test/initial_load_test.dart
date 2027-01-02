import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:yotavpn/core/fake_core_service.dart';
import 'package:yotavpn/platform/system_proxy.dart';
import 'package:yotavpn/profiles/profile_store.dart';
import 'package:yotavpn/profiles/secret_store.dart';
import 'package:yotavpn/ui/app_state.dart';

import 'support.dart';

void main() {
  test(
    'a slow keyring does not move the first frame or report early success',
    () async {
      SharedPreferences.setMockInitialValues({});
      final saved = MemorySecretStore();
      await seedProfiles(saved, linkA);
      final slow = GatedSecretStore()..values.addAll(saved.values);
      var ms = 180;
      final state = AppState(
        core: FakeCoreService(delay: Duration.zero),
        systemProxy: NoopSystemProxy(),
        store: ProfileStore(secrets: slow),
        elapsedSinceMain: () => Duration(milliseconds: ms),
      );
      addTearDown(state.dispose);
      final loading = state.init();
      await Future<void>.delayed(Duration.zero);
      final monitor = state.runtimeMonitor;
      monitor.firstFrame(Duration(milliseconds: ms));
      expect(state.isLoadingProfiles, isTrue);
      expect(monitor.initialLoadText, '—');
      ms = 1200;
      slow.release();
      await loading;
      expect(state.profiles, hasLength(1));
      expect(monitor.startup?.inMilliseconds, 180);
      expect(monitor.initialLoadText, '1200 мс');
      expect(monitor.report(), isNot(contains('example.com')));
      expect(monitor.report(), isNot(contains('pw-a')));
    },
  );

  for (final failure in ['none', 'profiles', 'settings']) {
    test(
      'initial load from main is recorded once, failure: $failure',
      () async {
        SharedPreferences.setMockInitialValues({});
        final store = FlakyProfileStore(secrets: MemorySecretStore())
          ..failProfiles = failure == 'profiles'
          ..failSettings = failure == 'settings';
        var ms = 100;
        final state = AppState(
          core: FakeCoreService(delay: Duration.zero),
          systemProxy: NoopSystemProxy(),
          store: store,
          elapsedSinceMain: () => Duration(milliseconds: ms),
        );
        addTearDown(state.dispose);
        final monitor = state.runtimeMonitor;
        expect(monitor.initialLoadText, '—');
        if (failure != 'none') {
          monitor.firstFrame(const Duration(milliseconds: 80));
        }
        await state.init();
        if (failure == 'none') {
          monitor.firstFrame(const Duration(milliseconds: 150));
        }
        final expected = failure == 'none' ? '100 мс' : '100 мс (с ошибкой)';
        expect(monitor.initialLoadText, expected);
        ms = 900;
        store.failProfiles = store.failSettings = false;
        await state.retryLoadProfiles();
        expect(state.hasProfilesLoadError, isFalse);
        expect(state.settingsLoadError, isNull);
        final report = monitor.report();
        expect(report, contains('Профили и настройки от main: $expected'));
        expect(report, isNot(contains('storage unavailable')));
        expect(report, isNot(contains('settings unreadable')));
      },
    );
  }
}
