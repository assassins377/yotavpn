import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:yotavpn/config/app_settings.dart';
import 'package:yotavpn/core/core_factory.dart';
import 'package:yotavpn/core/core_service.dart';
import 'package:yotavpn/core/daemon_core_service.dart';
import 'package:yotavpn/core/desktop_core_service.dart';
import 'package:yotavpn/core/fake_core_service.dart';
import 'package:yotavpn/core/unavailable_core_service.dart';
import 'package:yotavpn/platform/system_proxy.dart';
import 'package:yotavpn/profiles/profile_store.dart';
import 'package:yotavpn/profiles/secret_store.dart';
import 'package:yotavpn/ui/app_state.dart';

class RecordingSystemProxy implements SystemProxy {
  int enabled = 0;
  int disabled = 0;
  @override
  Future<void> enable(String host, int port) async => enabled++;
  @override
  Future<void> disable() async => disabled++;
  @override
  Future<bool> recoverStale() async => false;
}

CoreService _missingLibrary() => DesktopCoreService(libraryPath: '/nonexistent/yotacore-missing.so');

void main() {
  setUp(() => SharedPreferences.setMockInitialValues({}));

  for (final os in ['linux', 'windows']) {
    test('$os: ArgumentError while loading the core gives UnavailableCoreService, never the fake', () {
      final core = createCoreService(platform: os, desktopFactory: _missingLibrary);
      expect(core, isA<UnavailableCoreService>());
      expect(core, isNot(isA<FakeCoreService>()));
      expect((core as UnavailableCoreService).message, startsWith('Не удалось загрузить ядро'));
    });
  }

  test('real DynamicLibrary.open of a missing library throws ArgumentError', () {
    expect(_missingLibrary, throwsA(isA<ArgumentError>()));
  });

  test('any other load error is handled the same way', () {
    final core = createCoreService(platform: 'linux', desktopFactory: () => throw const FileSystemException('bad'));
    expect(core, isA<UnavailableCoreService>());
  });

  test('unsupported platform does not use the fake core either', () {
    expect(createCoreService(platform: 'macos'), isA<UnavailableCoreService>());
  });

  test('unavailable core: start fails with «Не удалось загрузить ядро», status is never running', () async {
    final core = createCoreService(platform: 'linux', desktopFactory: _missingLibrary);
    final statuses = <CoreStatus>[];
    final sub = core.status.listen(statuses.add);
    await expectLater(core.start('{}'), throwsA(predicate((e) => '$e'.contains('Не удалось загрузить ядро'))));
    await Future<void>.delayed(Duration.zero);
    expect(core.currentStatus, CoreStatus.error);
    expect(statuses, isNot(contains(CoreStatus.running)));
    expect(await core.version(), 'ядро недоступно');
    await sub.cancel();
    await core.dispose();
  });

  test('unavailable core in system proxy mode: no fake connected state, system proxy not enabled', () async {
    final core = createCoreService(platform: 'linux', desktopFactory: _missingLibrary);
    final proxy = RecordingSystemProxy();
    final state = AppState(
      store: ProfileStore(secrets: MemorySecretStore()),
      core: core,
      systemProxy: proxy,
    );
    await state.load();
    await state.importText('hy2://pw@hy.example.com:443#H');
    await state.updateSettings((s) => s.copyWith(mode: ConnectionMode.systemProxy));
    final statuses = <CoreStatus>[];
    final sub = core.status.listen(statuses.add);
    await state.toggle();
    await Future<void>.delayed(const Duration(milliseconds: 20));
    expect(state.isActive, isFalse);
    expect(state.status, isNot(CoreStatus.running));
    expect(statuses, isNot(contains(CoreStatus.running)));
    expect(state.lastError, contains('Не удалось загрузить ядро'));
    expect(proxy.enabled, 0);
    expect(state.logs.any((l) => l.message.startsWith('Не удалось загрузить ядро')), isTrue);
    await sub.cancel();
  });

  test('explicit dev opt-in (forceFake / injected fake) still gives the fake core', () async {
    final core = createCoreService(forceFake: true, platform: 'linux', desktopFactory: _missingLibrary);
    expect(core, isA<FakeCoreService>());
    expect(fakeCoreEnabled, isFalse, reason: 'flag is off unless --dart-define is given');
  });

  test('working native library is still used on desktop', () {
    final lib = Platform.environment['YOTACORE_LIB'] ?? 'native/linux/libyotacore.so';
    if (!File(lib).existsSync()) return;
    final core = createCoreService(
      platform: 'linux',
      desktopFactory: () => DesktopCoreService(libraryPath: lib),
    );
    expect(core, isA<DesktopCoreService>());
  });

  test('daemon transport is the default and does not load the native library', () async {
    final linux = createCoreService(platform: 'linux');
    final windows = createCoreService(platform: 'windows', transport: 'daemon');
    expect(linux, isA<DaemonCoreService>());
    expect(windows, isA<DaemonCoreService>());
    expect(linux.currentStatus, CoreStatus.stopped);
    expect(coreTransport, 'daemon');
    await linux.dispose();
    await windows.dispose();
  });

  test('ffi transport still degrades to UnavailableCoreService when the library is missing', () async {
    final core = createCoreService(platform: 'linux', transport: 'ffi');
    expect(core, isA<UnavailableCoreService>());
    expect(core, isNot(isA<DaemonCoreService>()));
    await Future<void>.delayed(Duration.zero);
    await core.dispose();
  });

  test('library with missing symbol would also fail cleanly', () {
    expect(() => DesktopCoreService(libraryPath: Platform.resolvedExecutable), throwsA(anything));
    final core = createCoreService(
      platform: 'linux',
      desktopFactory: () => DesktopCoreService(libraryPath: Platform.resolvedExecutable),
    );
    expect(core, isA<UnavailableCoreService>());
  });
}
