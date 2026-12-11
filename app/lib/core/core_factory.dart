import 'dart:io';

import 'android_core_service.dart';
import 'core_service.dart';
import 'desktop_core_service.dart';
import 'fake_core_service.dart';

/// Picks the implementation for the current platform. Falls back to the
/// fake core when the native library is missing (e.g. UI development).
CoreService createCoreService({bool forceFake = false}) {
  if (forceFake || const bool.fromEnvironment('YOTA_FAKE_CORE')) return FakeCoreService();
  if (Platform.isAndroid) return AndroidCoreService();
  if (Platform.isWindows || Platform.isLinux) {
    try {
      return DesktopCoreService();
    } on ArgumentError {
      return FakeCoreService();
    }
  }
  return FakeCoreService();
}
