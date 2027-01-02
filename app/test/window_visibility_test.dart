import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:yotavpn/core/fake_core_service.dart';
import 'package:yotavpn/main.dart';
import 'package:yotavpn/profiles/profile_store.dart';
import 'package:yotavpn/profiles/secret_store.dart';

import 'support.dart';

void main() {
  testWidgets(
    'a hidden YotaHost keeps logs bounded and refreshes once on show',
    (tester) async {
      SharedPreferences.setMockInitialValues({});
      final core = FakeCoreService(delay: Duration.zero);
      final state = newState(
        ProfileStore(secrets: MemorySecretStore()),
        core: core,
      );
      await tester.pumpWidget(YotaHost(stateFactory: () => state));
      await tester.pumpAndSettle();
      var updates = 0;
      state.logsListenable.addListener(() => updates++);
      final lifecycle = tester.binding.handleAppLifecycleStateChanged;
      lifecycle(AppLifecycleState.inactive);
      lifecycle(AppLifecycleState.hidden);
      expect(state.traffic.windowVisible, isFalse);
      expect(state.runtimeMonitor.windowVisible, isFalse);
      for (var i = 0; i < 1200; i++) {
        core.addLog('info', 'test $i');
      }
      await tester.pump();
      expect(state.logs, hasLength(1000));
      expect(state.logs.last.message, 'test 1199');
      expect(updates, 0);
      lifecycle(AppLifecycleState.inactive);
      expect(updates, 1);
      expect(state.traffic.windowVisible, isTrue);
      lifecycle(AppLifecycleState.resumed);
      await tester.pump();
      expect(updates, 1);
      await tester.pumpWidget(const SizedBox());
    },
  );
}
