@TestOn('linux || windows')
library;

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:yotavpn/config/app_settings.dart';
import 'package:yotavpn/config/config_generator.dart';
import 'package:yotavpn/core/core_service.dart';
import 'package:yotavpn/core/desktop_core_service.dart';
import 'package:yotavpn/platform/system_proxy.dart';
import 'package:yotavpn/profiles/link_parser.dart';
import 'package:yotavpn/profiles/profile_store.dart';
import 'package:yotavpn/profiles/secret_store.dart';
import 'package:yotavpn/ui/app_state.dart';

/// Exercises the real library, including when CI provides a packaged binary.
void main() {
  final configuredLib = Platform.environment['YOTACORE_LIB'];
  final lib = configuredLib ?? (Platform.isWindows ? 'native/windows/yotacore.dll' : 'native/linux/libyotacore.so');
  final skip = configuredLib == null && !File(lib).existsSync() ? 'Build the native core at $lib' : false;

  test('start/stop real sing-box core via dart:ffi', () async {
    final core = DesktopCoreService(libraryPath: lib);
    // Check the packaged library against the fork pinned by this checkout.
    final module = File('../core/go.mod').readAsStringSync();
    final fork = RegExp(
      r'^replace github\.com/sagernet/sing-box => github\.com/assassins377/sing-box v(\S+)',
      multiLine: true,
    ).firstMatch(module);
    expect(await core.version(), fork?.group(1) ?? singBoxVersion);
    final p = parseLink('hy2://pw@hy.example.com:443?sni=hy.example.com#t');
    const settings = AppSettings(mode: ConnectionMode.systemProxy, proxyPort: 28081);
    final logs = <CoreLogLine>[];
    final sub = core.logs.listen(logs.add);
    await core.start(const ConfigGenerator().generateJson(p, settings));
    expect(core.currentStatus, CoreStatus.running);
    final sock = await Socket.connect('127.0.0.1', 28081);
    sock.destroy();
    await core.stop();
    expect(core.currentStatus, CoreStatus.stopped);
    await Future<void>.delayed(const Duration(milliseconds: 600));
    expect(logs.any((l) => l.message.contains('started')), isTrue);
    await sub.cancel();
    await core.dispose();
  }, skip: skip);

  test('invalid config returns an error', () async {
    final core = DesktopCoreService(libraryPath: lib);
    await expectLater(core.start('{"inbounds":[{"type":"nope"}]}'), throwsStateError);
    expect(core.currentStatus, CoreStatus.error);
    await core.dispose();
  }, skip: skip);

  test('Clash API binds a free loopback port when 9090 is occupied', () async {
    try {
      final occupied = await ServerSocket.bind(InternetAddress.loopbackIPv4, 9090);
      addTearDown(occupied.close);
    } on SocketException catch (error) {
      // Windows may return WSAEACCES for an exclusive or excluded port.
      final unavailable = Platform.isWindows ? {10013, 10048} : {98};
      if (!unavailable.contains(error.osError?.errorCode)) rethrow;
    }
    SharedPreferences.setMockInitialValues({});
    final core = DesktopCoreService(libraryPath: lib);
    final state = AppState(
      core: core,
      store: ProfileStore(secrets: MemorySecretStore()),
      systemProxy: NoopSystemProxy(),
      diagnosticsEnabled: true,
      measureConnection: (_) async => 10,
    );
    addTearDown(() async {
      await state.shutdown();
      state.dispose();
      await core.dispose();
    });
    await state.importText('hy2://pw@hy.example.com:443#test');
    await state.updateSettings(
      (_) => const AppSettings(mode: ConnectionMode.systemProxy, proxyPort: 0, logLevel: 'error'),
    );
    await state.connect();

    expect(state.lastError, isNull);
    expect(core.currentStatus, CoreStatus.running);
    expect(state.diagnostics, isNotNull);
    final diagnostics = state.diagnostics!;
    expect(diagnostics.port, inInclusiveRange(1, 65535));
    expect(core.diagnosticsPort, diagnostics.port);
    expect(diagnostics.port, isNot(9090));
    expect(await diagnostics.connections(), isEmpty);

    final client = HttpClient()..findProxy = (_) => 'DIRECT';
    addTearDown(() => client.close(force: true));
    final request = await client.getUrl(Uri.http('127.0.0.1:${diagnostics.port}', '/connections'));
    final response = await request.close();
    expect(response.statusCode, HttpStatus.unauthorized);
    await response.drain<void>();

    await state.disconnect();
    expect(core.diagnosticsPort, isNull);
    expect(state.diagnostics, isNull);
  }, skip: skip);
}
