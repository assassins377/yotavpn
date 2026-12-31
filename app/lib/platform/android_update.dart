import 'dart:io';

import 'package:flutter/services.dart';

import 'releases.dart';

const _android = MethodChannel('io.yotavpn/android');

Future<Directory> androidUpdateCache() async {
  final cache = await _android.invokeMethod<String>('updateCache');
  if (cache == null || cache.isEmpty) throw const FormatException();
  return Directory(cache);
}

/// Returns false when Android opened the per-app source permission page.
/// The user must press Install again after returning.
Future<bool> verifyAndroidUpdate(
  Release release,
  File apk, {
  bool install = false,
}) async {
  if (!release.android || !release.newer || release.hash == null) {
    throw const FormatException();
  }
  final result = await _android.invokeMethod<String>(
    install ? 'installUpdate' : 'verifyUpdate',
    {'path': apk.path, 'version': release.version, 'hash': release.hash},
  );
  if (install && result == 'permission') return false;
  if (result != (install ? 'opened' : 'verified')) {
    throw const FormatException();
  }
  return true;
}
