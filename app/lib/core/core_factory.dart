import 'dart:io';

import 'android_core_service.dart';
import 'core_service.dart';
import 'daemon_core_service.dart';
import 'daemon_transport.dart';
import 'desktop_core_service.dart';
import 'fake_core_service.dart';
import 'unavailable_core_service.dart';
import 'windows_pipe_transport.dart';

/// Explicit development opt-in for the fake (in-memory) core:
/// `flutter run --dart-define=YOTAVPN_FAKE_CORE=true`.
const fakeCoreEnabled =
    bool.fromEnvironment('YOTAVPN_FAKE_CORE') ||
    bool.fromEnvironment('YOTA_FAKE_CORE');

/// `daemon` (default) talks to yotavpnd. `ffi` keeps the in-process library.
/// `--dart-define=YOTAVPN_CORE_TRANSPORT=ffi`
const coreTransport = String.fromEnvironment(
  'YOTAVPN_CORE_TRANSPORT',
  defaultValue: 'daemon',
);

/// Picks the implementation for the current platform.
///
/// The fake core is used only when explicitly requested ([forceFake] or the
/// `YOTAVPN_FAKE_CORE` compile-time flag). Windows and Linux use [DaemonCoreService]
/// unless [transport] is `ffi` or [desktopFactory] is injected (the existing tests).
/// A missing native library on the ffi path still becomes [UnavailableCoreService].
CoreService createCoreService({
  bool forceFake = false,
  CoreService Function()? desktopFactory,
  String? platform,
  String? transport,
}) {
  if (forceFake || fakeCoreEnabled) return FakeCoreService();
  final os = platform ?? Platform.operatingSystem;
  if (os == 'android') return AndroidCoreService();
  if (os == 'windows' || os == 'linux') {
    if (desktopFactory != null || (transport ?? coreTransport) == 'ffi') {
      return _openDesktop(
        desktopFactory ?? () => DesktopCoreService(enableLinuxTun: os == 'linux'),
      );
    }
    final link = os == 'windows'
        ? WindowsPipeTransport()
        : UnixSocketTransport();
    return DaemonCoreService(transport: link);
  }
  return UnavailableCoreService('для платформы $os ядро не собрано');
}

// Select the backend once, before AppState subscribes to status or starts a
// session. Never move a live tunnel or stop a different process.
Future<CoreService> selectWindowsCore(
  DaemonCoreService daemon, {
  required CoreService Function() openBundled,
}) async {
  await daemon.observe();
  if (!daemon.canUseBundled) return daemon;
  CoreService? bundled;
  try {
    bundled = openBundled();
    final version = await bundled.version();
    final fork = RegExp(r'^1\.14\.9-yotavpn\.(\d+)$').firstMatch(version);
    // The Windows service may have started while the DLL was loading.
    // Recheck a missing pipe before committing to a second, in-process core.
    if (daemon.missingPipe) await daemon.observe();
    if (daemon.canUseBundled && fork != null && (int.tryParse(fork[1]!) ?? 0) >= 2) {
      await daemon.dispose();
      return bundled;
    }
  } catch (_) {
    // Missing or mismatched DLL: preserve the daemon for compatible profiles.
  }
  await bundled?.dispose();
  return daemon;
}

CoreService _openDesktop(CoreService Function() open) {
  try {
    return open();
  } catch (e) {
    final core = UnavailableCoreService(_describeLoadError(e));
    // Listeners subscribe later; log on the next event-loop turn.
    Future<void>.delayed(
      Duration.zero,
      () => core.addLog('error', core.message),
    );
    return core;
  }
}

/// Short, non-sensitive description of a library load failure.
String _describeLoadError(Object e) {
  if (e is ArgumentError) {
    final msg = '${e.message ?? e}'.split('\n').first.trim();
    return msg.isEmpty ? 'библиотека ядра не найдена или повреждена' : msg;
  }
  if (e is UnsupportedError) return e.message ?? 'неподдерживаемая платформа';
  return e.runtimeType.toString();
}
