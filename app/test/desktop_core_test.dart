@TestOn('linux')
library;

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:yotavpn/config/app_settings.dart';
import 'package:yotavpn/config/config_generator.dart';
import 'package:yotavpn/core/core_service.dart';
import 'package:yotavpn/core/desktop_core_service.dart';
import 'package:yotavpn/profiles/link_parser.dart';

/// Integration test against the real libyotacore.so (make -C core linux).
/// Skipped when the library has not been built.
void main() {
  final lib = Platform.environment['YOTACORE_LIB'] ?? 'native/linux/libyotacore.so';
  final available = File(lib).existsSync();

  test('start/stop real sing-box core via dart:ffi', () async {
    final core = DesktopCoreService(libraryPath: lib);
    expect(await core.version(), singBoxVersion);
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
  }, skip: available ? false : 'libyotacore.so not built');

  test('invalid config returns an error', () async {
    final core = DesktopCoreService(libraryPath: lib);
    await expectLater(core.start('{"inbounds":[{"type":"nope"}]}'), throwsStateError);
    expect(core.currentStatus, CoreStatus.error);
    await core.dispose();
  }, skip: available ? false : 'libyotacore.so not built');
}
