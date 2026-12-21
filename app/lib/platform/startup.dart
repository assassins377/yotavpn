import 'dart:io';

import 'package:flutter/services.dart';

class LoginStartup {
  static const _windows = MethodChannel('io.yotavpn/windows');
  static const _owner = 'X-YotaVPN-Managed=true';

  static Future<bool> update([bool? enabled]) async {
    if (Platform.isWindows) {
      final result = await _windows.invokeMethod<bool>(switch (enabled) {
        null => 'startupRead',
        true => 'startupOn',
        false => 'startupOff',
      });
      if (result == null) throw StateError('startup');
      return result;
    }
    if (!Platform.isLinux) throw UnsupportedError('startup');
    final env = Platform.environment;
    final path = env['APPIMAGE'] ?? Platform.resolvedExecutable;
    final xdg = env['XDG_CONFIG_HOME'];
    final dir = xdg != null && xdg.startsWith('/')
        ? xdg
        : '${env['HOME']!}/.config';
    return linux(File('$dir/autostart/io.yotavpn.desktop'), path, enabled);
  }

  static Future<bool> linux(File entry, String path, bool? enabled) async {
    if (!path.startsWith('/') || path.contains(RegExp(r'[\x00-\x1f]'))) {
      throw ArgumentError('invalid executable path');
    }
    final quoted = path
        .replaceAllMapped(RegExp(r'[\\`"$]'), (m) => '\\${m[0]}')
        .replaceAll('\\', '\\\\')
        .replaceAll('%', '%%');
    final content =
        '[Desktop Entry]\nType=Application\nName=YotaVPN\nExec="$quoted"\n$_owner\n';
    final type = await FileSystemEntity.type(entry.path, followLinks: false);
    if (type != FileSystemEntityType.notFound) {
      if (type != FileSystemEntityType.file) throw StateError('startup entry');
      final old = await entry.readAsString();
      if (!old.split('\n').contains(_owner)) throw StateError('foreign entry');
      if (enabled == null) return old == content;
      if (!enabled) {
        await entry.delete();
        return false;
      }
    }
    if (enabled != true) return false;
    await entry.parent.create(recursive: true);
    final temp = await entry.parent.createTemp('.yota-');
    try {
      final file = File('${temp.path}/entry');
      await file.writeAsString(content, flush: true);
      await file.rename(entry.path);
    } finally {
      await temp.delete(recursive: true);
    }
    return true;
  }
}
