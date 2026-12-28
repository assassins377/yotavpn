import 'dart:ffi';
import 'dart:io';

import 'package:ffi/ffi.dart';

import 'rule_set_store.dart';

typedef _CheckNative = Pointer<Utf8> Function(Pointer<Uint8>, Int32);
typedef _CheckDart = Pointer<Utf8> Function(Pointer<Uint8>, int);
typedef _FreeNative = Void Function(Pointer<Utf8>);
typedef _FreeDart = void Function(Pointer<Utf8>);

/// Loading the Go runtime is only necessary when checking a downloaded list.
/// Keep the resulting inspector for the rest of the session.
Future<void> Function(List<int>) nativeRuleSetInspector(String libraryPath) {
  late final inspect = _openInspector(libraryPath);
  return (bytes) async {
    await inspect?.call(bytes);
  };
}

/// Uses the desktop core's sing-box parser when the loaded library exports it.
/// A missing library or an older build keeps the Dart header check only.
Future<void> Function(List<int> bytes)? _openInspector(String libraryPath) {
  if (!File(libraryPath).existsSync()) return null;
  final DynamicLibrary lib;
  try {
    lib = DynamicLibrary.open(libraryPath);
  } catch (_) {
    return null;
  }
  if (!lib.providesSymbol('YotaCheckRuleSet') || !lib.providesSymbol('YotaFree')) return null;
  final check = lib.lookupFunction<_CheckNative, _CheckDart>('YotaCheckRuleSet');
  final free = lib.lookupFunction<_FreeNative, _FreeDart>('YotaFree');
  return (bytes) async {
    if (bytes.isEmpty) {
      throw RuleSetUnavailable('Пустой файл списка не принят.');
    }
    final raw = malloc<Uint8>(bytes.length);
    raw.asTypedList(bytes.length).setAll(0, bytes);
    try {
      final error = check(raw, bytes.length);
      if (error == nullptr) return;
      try {
        throw RuleSetUnavailable(error.toDartString());
      } finally {
        free(error);
      }
    } finally {
      malloc.free(raw);
    }
  };
}
