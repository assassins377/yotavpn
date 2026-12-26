@TestOn('linux')
library;

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:yotavpn/config/app_settings.dart';
import 'package:yotavpn/core/core_service.dart';
import 'package:yotavpn/core/fake_core_service.dart';
import 'package:yotavpn/platform/system_proxy.dart';
import 'package:yotavpn/profiles/profile_store.dart';
import 'package:yotavpn/profiles/secret_store.dart';

import 'support.dart';

void main() {
  if (Platform.environment['YOTAVPN_TEST_GSETTINGS'] != '1') return;

  test('real gsettings restores after core loss and refuses a partial snapshot', () async {
    SharedPreferences.setMockInitialValues({});
    final dir = await Directory.systemTemp.createTemp('yotavpn-gnome-');
    addTearDown(() => dir.delete(recursive: true));
    Future<CommandResult> run(String program, List<String> args) async {
      final result = await Process.run(
        program,
        args,
        environment: {'XDG_CONFIG_HOME': dir.path, 'GSETTINGS_BACKEND': 'keyfile'},
      );
      return CommandResult(result.exitCode, result.stdout as String, result.stderr as String);
    }

    const schema = 'org.gnome.system.proxy';
    Future<String> settings(List<String> args) async {
      final result = await run('gsettings', args);
      expect(result.exitCode, 0, reason: result.stderr);
      return result.stdout.trim();
    }

    Future<String> readAll() => settings(['list-recursively', schema]);
    await settings(['set', schema, 'mode', 'auto']);
    await settings(['set', '$schema.http', 'host', 'corp.example']);
    await settings(['set', '$schema.http', 'port', '8888']);
    final original = await readAll();
    final core = FakeCoreService(delay: Duration.zero);
    final proxy = GnomeSystemProxy(run: run);
    final state = newState(
      ProfileStore(secrets: MemorySecretStore()),
      proxy: proxy,
      core: core,
    );
    addTearDown(() async {
      await state.shutdown();
      state.dispose();
      await core.dispose();
    });
    await state.init();
    await state.importText(linkA);
    await state.updateSettings((s) => s.copyWith(mode: ConnectionMode.systemProxy, autoReconnect: false));
    await state.connect();
    expect(await settings(['get', schema, 'mode']), "'manual'");
    core.setStatus(CoreStatus.error);
    await waitFor(() => !proxy.hasSnapshot, tries: 2500);
    expect(await readAll(), original);

    await proxy.enable('127.0.0.1', 2080);
    final active = await readAll();
    final snapshot = await ProxySnapshotStorage.load('gnome');
    final incomplete = Map.of(snapshot!.values)..remove('$schema|mode');
    await ProxySnapshotStorage.save('gnome', incomplete);
    final second = GnomeSystemProxy(run: run);
    await expectLater(second.recoverStale(), throwsStateError);
    expect(await readAll(), active);
    expect((await ProxySnapshotStorage.load('gnome'))?.values, incomplete);
    await proxy.disable();
    expect(await readAll(), original);
  });
}
