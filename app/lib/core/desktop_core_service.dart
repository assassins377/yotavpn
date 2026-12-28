import 'dart:async';
import 'dart:convert';
import 'dart:ffi';
import 'dart:io';
import 'dart:isolate';

import 'package:ffi/ffi.dart';

import 'core_service.dart';
import 'linux_tun_session.dart';

typedef _StrFn = Pointer<Utf8> Function();
typedef _StrArgFn = Pointer<Utf8> Function(Pointer<Utf8>);
typedef _FreeC = Void Function(Pointer<Utf8>);
typedef _FreeD = void Function(Pointer<Utf8>);

/// Result of a blocking native call: [error] is null on success.
typedef DesktopCoreCallResult = ({String? error});

/// Runs one blocking native call (start/stop) and returns its error text.
/// The default implementation runs it in a separate isolate.
typedef DesktopCoreCall = Future<DesktopCoreCallResult> Function(String libraryPath, String? configJson);

// The blocking calls run in their own isolate. Only strings cross the isolate
// boundary: the library path and the config go in, the error text comes out.
// DynamicLibrary / Pointer objects cannot be sent, so the isolate opens the
// same library itself (dlopen returns the already loaded image) and frees the
// strings it received there. yotacore serializes Start/Stop/Status with one
// mutex, so calls from different threads are safe.

DesktopCoreCallResult _nativeStart(String libraryPath, String configJson) {
  final lib = DynamicLibrary.open(libraryPath);
  final start = lib.lookupFunction<_StrArgFn, _StrArgFn>('YotaStart');
  final free = lib.lookupFunction<_FreeC, _FreeD>('YotaFree');
  final cfg = configJson.toNativeUtf8();
  try {
    return (error: _takeWith(free, start(cfg)));
  } finally {
    malloc.free(cfg);
  }
}

DesktopCoreCallResult _nativeStop(String libraryPath) {
  final lib = DynamicLibrary.open(libraryPath);
  final stop = lib.lookupFunction<_StrFn, _StrFn>('YotaStop');
  final free = lib.lookupFunction<_FreeC, _FreeD>('YotaFree');
  return (error: _takeWith(free, stop()));
}

String? _takeWith(_FreeD free, Pointer<Utf8> p) {
  if (p == nullptr) return null;
  try {
    return p.toDartString();
  } finally {
    free(p);
  }
}

Future<DesktopCoreCallResult> _isolateStart(String libraryPath, String? configJson) =>
    Isolate.run(() => _nativeStart(libraryPath, configJson ?? ''));

Future<DesktopCoreCallResult> _isolateStop(String libraryPath, String? _) =>
    Isolate.run(() => _nativeStop(libraryPath));

/// Uses the FFI core on Windows and for the Linux system proxy.
/// Packaged Linux TUN uses a separate process with network capabilities.
///
/// Start and stop can block for several seconds (sing-box start, TUN setup,
/// closing connections), so they run in a separate isolate and never stall the
/// UI isolate. All start/stop calls are serialized in request order.
class DesktopCoreService extends CoreServiceBase {
  DesktopCoreService({
    String? libraryPath,
    DesktopCoreCall? startCall,
    DesktopCoreCall? stopCall,
    this._enableLinuxTun = false,
    this._linuxTunProgram,
  }) : libraryPath = libraryPath ?? defaultLibraryPath(),
       _startCall = startCall ?? _isolateStart,
       _stopCall = stopCall ?? _isolateStop,
       _lib = DynamicLibrary.open(libraryPath ?? defaultLibraryPath()) {
    _status = _lib.lookupFunction<_StrFn, _StrFn>('YotaStatus');
    _poll = _lib.lookupFunction<_StrFn, _StrFn>('YotaPollLogs');
    _version = _lib.lookupFunction<_StrFn, _StrFn>('YotaVersion');
    _free = _lib.lookupFunction<_FreeC, _FreeD>('YotaFree');
  }

  final String libraryPath;
  final DesktopCoreCall _startCall;
  final DesktopCoreCall _stopCall;
  final bool _enableLinuxTun;
  final String? _linuxTunProgram;
  LinuxTunSession? _tun;
  bool _usingLinuxTun = false;
  int? get linuxTunPid => _tun?.pid;
  final DynamicLibrary _lib;
  late final _StrFn _status;
  late final _StrFn _poll;
  late final _StrFn _version;
  late final _FreeD _free;
  late final int Function()? _readDiagnosticsPort = _lib.providesSymbol('YotaDiagnosticsPort')
      ? _lib.lookupFunction<Int Function(), int Function()>('YotaDiagnosticsPort')
      : null;
  Timer? _timer;
  bool _disposed = false;

  // This in-process engine can only be started here. The daemon and Linux
  // helper have their own event streams and never need this periodic poll.
  void _startPolling() {
    if (_disposed) return;
    _timer ??= Timer.periodic(const Duration(milliseconds: 500), (_) => _tick());
  }

  void _stopPolling() {
    _timer?.cancel();
    _timer = null;
  }

  @override
  int? get diagnosticsPort {
    if (_usingLinuxTun) return _tun?.diagnosticsPort;
    final port = _readDiagnosticsPort?.call() ?? 0;
    return port > 0 ? port : null;
  }

  static String defaultLibraryPath() {
    final dir = File(Platform.resolvedExecutable).parent.path;
    if (Platform.isWindows) return '$dir\\yotacore.dll';
    if (Platform.isLinux) return '$dir/lib/libyotacore.so';
    throw UnsupportedError('Desktop core: ${Platform.operatingSystem}');
  }

  /// Takes ownership of [p]: copies to a Dart string and frees it.
  String? _take(Pointer<Utf8> p) => _takeWith(_free, p);

  /// Number of blocking native calls (start/stop) in flight in other isolates.
  /// YotaStatus takes the same Go mutex as Start/Stop, so while one of them
  /// runs the periodic status poll is skipped instead of blocking the UI.
  int _blocking = 0;

  void _tick() {
    if (_usingLinuxTun) return;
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
    if (_blocking == 0 && currentStatus != CoreStatus.stopping) {
      setStatus(parseCoreStatus(_take(_status()) ?? 'stopped'));
      if (currentStatus == CoreStatus.stopped || currentStatus == CoreStatus.error) _stopPolling();
    }
  }

  // start/stop run strictly one after another, in the order they were called:
  // a stop requested while a start is still running in its isolate waits for
  // that start to finish and then stops the core, so the core never ends up
  // running after a stop.
  Future<void> _queue = Future<void>.value();

  Future<T> _serial<T>(Future<T> Function() action) {
    final run = _queue.then((_) => action());
    _queue = run.then((_) {}, onError: (Object _) {});
    return run;
  }

  @override
  Future<void> start(String configJson) => _serial(() async {
    final useLinuxTun = _enableLinuxTun && _hasTunInbound(configJson);
    if (_tun != null || (useLinuxTun && currentStatus == CoreStatus.running)) {
      throw StateError('Сначала завершите действующее подключение.');
    }
    _usingLinuxTun = useLinuxTun;
    if (useLinuxTun) {
      _stopPolling();
      await _startLinuxTun(configJson);
      return;
    }
    setStatus(CoreStatus.starting);
    _startPolling();
    _blocking++;
    final DesktopCoreCallResult r;
    try {
      r = await _startCall(libraryPath, configJson);
    } catch (_) {
      setStatus(CoreStatus.error);
      rethrow;
    } finally {
      _blocking--;
    }
    _tick();
    final err = r.error;
    if (err != null) {
      setStatus(CoreStatus.error);
      throw StateError(err);
    }
    setStatus(CoreStatus.running);
    _startPolling();
  });

  static bool _hasTunInbound(String config) {
    try {
      if (jsonDecode(config) case {'inbounds': final List<dynamic> inbounds}) {
        return inbounds.any((inbound) => inbound is Map && inbound['type'] == 'tun');
      }
    } on FormatException {
      // Let the FFI core report invalid configuration using its normal path.
    }
    return false;
  }

  Future<void> _startLinuxTun(String config) async {
    setStatus(CoreStatus.starting);
    try {
      final tun = await LinuxTunSession.start(config, program: _linuxTunProgram, onLog: addLog);
      _tun = tun;
      setStatus(CoreStatus.running);
      unawaited(
        tun.exitCode.then<void>(
          (code) => _linuxTunExited(tun, 'Процесс Linux TUN завершился с кодом $code.'),
          onError: (Object error) => _linuxTunExited(tun, 'Не удалось прочитать состояние Linux TUN: $error'),
        ),
      );
    } catch (_) {
      setStatus(CoreStatus.error);
      rethrow;
    }
  }

  void _linuxTunExited(LinuxTunSession tun, String message) {
    if (!identical(_tun, tun)) return;
    _tun = null;
    if (currentStatus == CoreStatus.stopping) return;
    addLog('error', message);
    setStatus(CoreStatus.error);
  }

  Future<void> _stopLinuxTun() async {
    setStatus(CoreStatus.stopping);
    try {
      await _tun?.stop();
      setStatus(CoreStatus.stopped);
    } catch (_) {
      setStatus(CoreStatus.error);
      rethrow;
    }
  }

  @override
  Future<void> stop() => _serial(() async {
    if (_usingLinuxTun) {
      await _stopLinuxTun();
      return;
    }
    setStatus(CoreStatus.stopping);
    _blocking++;
    final DesktopCoreCallResult r;
    try {
      r = await _stopCall(libraryPath, null);
    } catch (e) {
      addLog('error', 'Остановка ядра не удалась: $e');
      setStatus(CoreStatus.stopped); // do not stay in "stopping" forever
      rethrow;
    } finally {
      _blocking--;
    }
    setStatus(CoreStatus.stopped);
    _tick();
    final err = r.error;
    if (err != null) addLog('error', err);
  });

  @override
  Future<String> version() async => _take(_version()) ?? '?';

  @override
  Future<void> dispose() async {
    _disposed = true;
    _stopPolling();
    if (_enableLinuxTun) {
      await _serial(() async {
        if (_usingLinuxTun) await _stopLinuxTun();
      }).catchError((Object _) {});
    }
    await super.dispose();
  }
}
