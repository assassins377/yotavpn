import 'dart:async';
import 'dart:ffi';
import 'dart:io';

import 'package:ffi/ffi.dart';

import 'core_service.dart';

typedef _StrFn = Pointer<Utf8> Function();
typedef _StrArgFn = Pointer<Utf8> Function(Pointer<Utf8>);
typedef _FreeC = Void Function(Pointer<Utf8>);
typedef _FreeD = void Function(Pointer<Utf8>);

/// Loads yotacore.dll / libyotacore.so (built from core/cshared) via dart:ffi.
class DesktopCoreService extends CoreServiceBase {
  DesktopCoreService({String? libraryPath}) : _lib = DynamicLibrary.open(libraryPath ?? defaultLibraryPath()) {
    _start = _lib.lookupFunction<_StrArgFn, _StrArgFn>('YotaStart');
    _stop = _lib.lookupFunction<_StrFn, _StrFn>('YotaStop');
    _status = _lib.lookupFunction<_StrFn, _StrFn>('YotaStatus');
    _poll = _lib.lookupFunction<_StrFn, _StrFn>('YotaPollLogs');
    _version = _lib.lookupFunction<_StrFn, _StrFn>('YotaVersion');
    _free = _lib.lookupFunction<_FreeC, _FreeD>('YotaFree');
    _timer = Timer.periodic(const Duration(milliseconds: 500), (_) => _tick());
  }

  final DynamicLibrary _lib;
  late final _StrArgFn _start;
  late final _StrFn _stop;
  late final _StrFn _status;
  late final _StrFn _poll;
  late final _StrFn _version;
  late final _FreeD _free;
  Timer? _timer;

  static String defaultLibraryPath() {
    final dir = File(Platform.resolvedExecutable).parent.path;
    if (Platform.isWindows) return '$dir\\yotacore.dll';
    if (Platform.isLinux) return '$dir/lib/libyotacore.so';
    throw UnsupportedError('Desktop core: ${Platform.operatingSystem}');
  }

  /// Takes ownership of [p]: copies to a Dart string and frees it.
  String? _take(Pointer<Utf8> p) {
    if (p == nullptr) return null;
    try {
      return p.toDartString();
    } finally {
      _free(p);
    }
  }

  void _tick() {
    final logs = _take(_poll()) ?? '';
    for (final line in logs.split('\n')) {
      if (line.isEmpty) continue;
      final tab = line.indexOf('\t');
      if (tab < 0) {
        addLog('info', line);
      } else {
        addLog(line.substring(0, tab), line.substring(tab + 1));
      }
    }
    if (currentStatus != CoreStatus.stopping) {
      setStatus(parseCoreStatus(_take(_status()) ?? 'stopped'));
    }
  }

  @override
  Future<void> start(String configJson) async {
    setStatus(CoreStatus.starting);
    final cfg = configJson.toNativeUtf8();
    try {
      // TODO: move to an isolate; start can block for a few seconds.
      final err = _take(_start(cfg));
      _tick();
      if (err != null) {
        setStatus(CoreStatus.error);
        throw StateError(err);
      }
      setStatus(CoreStatus.running);
    } finally {
      malloc.free(cfg);
    }
  }

  @override
  Future<void> stop() async {
    setStatus(CoreStatus.stopping);
    final err = _take(_stop());
    setStatus(CoreStatus.stopped);
    _tick();
    if (err != null) addLog('error', err);
  }

  @override
  Future<String> version() async => _take(_version()) ?? '?';

  @override
  Future<void> dispose() async {
    _timer?.cancel();
    await super.dispose();
  }
}
