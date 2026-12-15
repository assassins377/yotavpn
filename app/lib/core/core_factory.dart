import 'dart:io';

import 'android_core_service.dart';
import 'core_service.dart';
import 'desktop_core_service.dart';
import 'fake_core_service.dart';
import 'unavailable_core_service.dart';

/// Explicit development opt-in for the fake (in-memory) core:
/// `flutter run --dart-define=YOTAVPN_FAKE_CORE=true`.
const fakeCoreEnabled = bool.fromEnvironment('YOTAVPN_FAKE_CORE') || bool.fromEnvironment('YOTA_FAKE_CORE');

/// Picks the implementation for the current platform.
///
/// The fake core is used only when explicitly requested ([forceFake] or the
/// `YOTAVPN_FAKE_CORE` compile-time flag). If the native desktop library
/// fails to load, an [UnavailableCoreService] is returned instead: it reports
/// an error, never `running`. [desktopFactory] and [platform] are for tests.
CoreService createCoreService({bool forceFake = false, CoreService Function()? desktopFactory, String? platform}) {
  if (forceFake || fakeCoreEnabled) return FakeCoreService();
  final os = platform ?? Platform.operatingSystem;
  if (os == 'android') return AndroidCoreService();
  if (os == 'windows' || os == 'linux') {
    try {
      return desktopFactory?.call() ?? DesktopCoreService(enableLinuxTun: os == 'linux');
    } catch (e) {
      final core = UnavailableCoreService(_describeLoadError(e));
      // Listeners subscribe later; log on the next event-loop turn.
      Future<void>.delayed(Duration.zero, () => core.addLog('error', core.message));
      return core;
    }
  }
  return UnavailableCoreService('для платформы $os ядро не собрано');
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
