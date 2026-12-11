import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:yotavpn/core/core_service.dart';
import 'package:yotavpn/core/fake_core_service.dart';
import 'package:yotavpn/platform/system_proxy.dart';
import 'package:yotavpn/profiles/profile_store.dart';
import 'package:yotavpn/profiles/secret_store.dart';
import 'package:yotavpn/ui/app_state.dart';

void main() {
  setUp(() => SharedPreferences.setMockInitialValues({}));

  test('import, persist, connect and disconnect with fake core', () async {
    final core = FakeCoreService(delay: Duration.zero);
    final state = AppState(
      store: ProfileStore(secrets: MemorySecretStore()),
      core: core,
      systemProxy: NoopSystemProxy(),
    );
    await state.load();
    final r = await state.importText(
      'hy2://pw@hy.example.com:443#H\nvless://11111111-2222-3333-4444-555555555555@v.example.com:443#V',
    );
    expect(r.profiles, hasLength(2));
    expect(state.selected!.name, 'H');

    await state.toggle();
    expect(state.lastError, isNull);
    expect(core.currentStatus, CoreStatus.running);
    final cfg = jsonDecode(core.lastConfig!) as Map;
    expect(((cfg['outbounds'] as List).first as Map)['type'], 'hysteria2');
    await state.toggle();
    expect(core.currentStatus, CoreStatus.stopped);

    final reloaded = AppState(
      store: ProfileStore(secrets: MemorySecretStore()),
      core: FakeCoreService(),
      systemProxy: NoopSystemProxy(),
    );
    await reloaded.load();
    expect(reloaded.profiles.map((p) => p.name), ['H', 'V']);

    await reloaded.setDetour(reloaded.profiles[1].id, reloaded.profiles[0].id);
    await reloaded.deleteProfile(reloaded.profiles[0].id);
    expect(reloaded.profiles.single.detourId, isNull);
  });

  test('toggle without profiles reports an error', () async {
    final state = AppState(
      store: ProfileStore(secrets: MemorySecretStore()),
      core: FakeCoreService(delay: Duration.zero),
      systemProxy: NoopSystemProxy(),
    );
    await state.load();
    await state.toggle();
    expect(state.lastError, contains('профиль'));
  });
}
