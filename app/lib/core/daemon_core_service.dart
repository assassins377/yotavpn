import 'dart:async';
import 'dart:convert';

import 'core_service.dart';
import 'daemon_transport.dart';

/// Shown when yotavpnd is not there, or a live control channel stays down for [DaemonCoreService.defaultGrace].
const daemonMissingMessage = 'Служба YotaVPN не запущена';

/// The control channel dropped. Callers turn this into [daemonMissingMessage] and never into `running`.
class _ChannelDown implements Exception {
  const _ChannelDown();
}

/// NDJSON client for yotavpnd. Screens keep using [CoreService]; this is the desktop implementation.
///
/// A drop after a successful hello does not publish [CoreStatus.error] for [grace].
/// The connection controller treats `running` → `error` as a lost VPN and would stop the daemon's session.
class DaemonCoreService extends CoreServiceBase {
  DaemonCoreService({
    required this._transport,
    Duration? helloTimeout,
    Duration? controlTimeout,
    Duration? grace,
    List<Duration>? backoff,
  }) : _helloTimeout = helloTimeout ?? defaultHelloTimeout,
       _controlTimeout = controlTimeout ?? defaultControlTimeout,
       _grace = grace ?? defaultGrace,
       _backoff = List<Duration>.unmodifiable(
         (backoff == null || backoff.isEmpty) ? defaultBackoff : backoff,
       );

  static const defaultHelloTimeout = Duration(seconds: 5);
  static const defaultControlTimeout = Duration(seconds: 90);
  static const defaultGrace = Duration(seconds: 15);
  static const defaultBackoff = <Duration>[
    Duration(milliseconds: 500),
    Duration(seconds: 1),
    Duration(seconds: 2),
    Duration(seconds: 4),
    Duration(seconds: 8),
    Duration(seconds: 15),
  ];

  final DaemonTransport _transport;
  final Duration _helloTimeout;
  final Duration _controlTimeout;
  final Duration _grace;
  final List<Duration> _backoff;

  DaemonLink? _link;
  StreamSubscription<List<int>>? _sub;
  var _framer = _Framer();
  var _generation = 0;
  var _nextId = 1;
  var _live = false;
  var _seenHello = false;
  var _disposed = false;
  var _announced = false;
  var _looping = false;
  var _backoffIndex = 0;
  int? _diagnosticsPort;
  Future<void>? _connectTask;
  final _inflight = <int, Completer<Map<String, Object?>>>{};
  Completer<void> _helloWaiter = _waiter();
  Timer? _graceTimer;
  Timer? _backoffTimer;
  Completer<void>? _backoffWaiter;

  @override
  int? get diagnosticsPort =>
      currentStatus == CoreStatus.running ? _diagnosticsPort : null;

  @override
  bool get elevatesWindowsTun => false;

  bool _missingPipe = false;
  bool _legacy = false;
  bool _resources = false;

  /// Optional telemetry must never connect, change VPN status or tear down
  /// the control channel on timeout. A new link starts a new CPU baseline.
  Future<({int generation, int? cpuUs, int? rssBytes})?> resources({
    Duration timeout = const Duration(seconds: 1),
  }) async {
    if (!_live || !_resources || _disposed || _inflight.isNotEmpty) return null;
    final generation = _generation;
    try {
      final result = await _rpc(generation, 'resources', const {}, timeout);
      if (generation != _generation || !_live || _disposed) return null;
      final cpu = result['cpuUs'];
      final rss = result['rssBytes'];
      return (
        generation: generation,
        cpuUs: cpu is int && cpu >= 0 ? cpu : null,
        rssBytes: rss is int && rss > 0 ? rss : null,
      );
    } catch (_) {
      return null;
    }
  }

  bool get missingPipe => _missingPipe && !_seenHello;
  bool get idleLegacy => _live && _legacy &&
      (currentStatus == CoreStatus.stopped || currentStatus == CoreStatus.error);
  bool _reportedIdle = false;
  bool get canUseBundled => missingPipe || (idleLegacy && _reportedIdle);
  String? _daemonVersion;
  String? get daemonVersion => _live ? _daemonVersion : null;

  /// Hello carries the daemon session. A refused pipe leaves the local status
  /// alone and returns null, so opening the window does not log a false error.
  @override
  Future<CoreStatus?> observe() async {
    if (_disposed) return currentStatus;
    if (!_live) {
      try {
        await _connectOnce();
      } on _ChannelDown {
        return null;
      }
    }
    return currentStatus;
  }

  @override
  Future<void> start(String configJson) => _start(configJson, 'connect');

  @override
  Future<void> reconnect(String configJson) => _start(configJson, 'reconnect');

  Future<void> _start(String configJson, String mode) async {
    final config = _decodeConfig(configJson);
    try {
      final result = await _callWhenLive('start', {
        'config': config,
        'mode': mode,
      }, _controlTimeout);
      _apply(result);
    } on _RpcException catch (error) {
      if (error.message.contains('unknown transport type: xhttp')) {
        throw const IncompatibleCore();
      }
      if (error.code == 'start_failed') _apply(const {'state': 'error'});
      await _flush();
      throw StateError(error.message);
    }
    await _flush();
  }

  @override
  Future<void> stop() async {
    try {
      final result = await _callWhenLive('stop', const {}, _controlTimeout);
      _apply(result);
    } on _RpcException catch (error) {
      if (error.code == 'stop_failed') _apply(const {'state': 'stopped'});
      await _flush();
      throw StateError(error.message);
    }
    await _flush();
  }

  @override
  Future<String> version() async {
    final Map<String, Object?> result;
    try {
      result = await _callWhenLive('version', const {}, _helloTimeout);
    } on _RpcException catch (error) {
      throw StateError(error.message);
    }
    final core = result['core'];
    if (core is! String || core.isEmpty) return '?';
    final fork = result['coreFork'];
    if (fork is String && fork.isNotEmpty) return fork;
    return result['coreExperimental'] == true ? '$core (experimental)' : core;
  }

  @override
  Future<void> dispose() async {
    _disposed = true;
    _graceTimer?.cancel();
    _cancelBackoff();
    _generation++;
    _live = false;
    _failInflight();
    _failWaiter();
    final link = _link;
    _link = null;
    await _sub?.cancel();
    _sub = null;
    await link?.close();
    await super.dispose();
  }

  Future<Map<String, Object?>> _callWhenLive(
    String method,
    Map<String, Object?> params,
    Duration budget,
  ) async {
    final deadline = DateTime.now().add(budget);
    while (!_disposed) {
      final left = deadline.difference(DateTime.now());
      if (left <= Duration.zero) {
        await _failMissing();
      }
      await _ensureHello(left);
      if (method == 'start' && _legacy && _hasXhttp(params['config'])) {
        throw const IncompatibleCore();
      }
      try {
        return await _rpc(
          _generation,
          method,
          params,
          deadline.difference(DateTime.now()),
        );
      } on _ChannelDown {
        if (!_seenHello) await _failMissing();
      }
    }
    await _failMissing();
  }

  Future<void> _ensureHello(Duration budget) async {
    if (_disposed) await _failMissing();
    if (_live) return;
    if (!_seenHello) {
      try {
        await _connectOnce();
      } on _ChannelDown {
        await _failMissing();
      }
      if (!_live) await _failMissing();
      return;
    }
    unawaited(_reconnectLoop());
    try {
      await _helloWaiter.future.timeout(budget);
    } on TimeoutException {
      await _failMissing();
    }
  }

  /// Status and the log line are delivered before the caller sees the error.
  Future<Never> _failMissing() async {
    _showMissing();
    await _flush();
    throw StateError(daemonMissingMessage);
  }

  Future<void> _flush() => Future<void>.delayed(Duration.zero);

  Future<void> _connectOnce() {
    final running = _connectTask;
    if (running != null) return running;
    final task = _openAndHello();
    _connectTask = task;
    return task.whenComplete(() {
      if (identical(_connectTask, task)) _connectTask = null;
    });
  }

  Future<void> _openAndHello() async {
    if (_disposed) throw const _ChannelDown();
    final gen = ++_generation;
    final DaemonLink link;
    try {
      _missingPipe = false;
      link = await _transport.connect().timeout(_helloTimeout);
    } on DaemonTransportException catch (error) {
      _missingPipe = error.pipeMissing;
      throw const _ChannelDown();
    } on TimeoutException {
      throw const _ChannelDown();
    } catch (_) {
      throw const _ChannelDown();
    }
    if (gen != _generation || _disposed) {
      await link.close();
      throw const _ChannelDown();
    }
    _link = link;
    _framer = _Framer();
    _nextId = 1;
    _sub = link.inbound.listen(
      (data) => _onData(gen, data),
      onError: (Object _, StackTrace _) => _onClosed(gen),
      onDone: () => _onClosed(gen),
      cancelOnError: true,
    );
    try {
      final result = await _rpc(gen, 'hello', const {
        'proto': 1,
      }, _helloTimeout);
      if (gen != _generation || _disposed) throw const _ChannelDown();
      _noteHello(result);
    } on _ChannelDown {
      rethrow;
    } catch (_) {
      _onClosed(gen);
      throw const _ChannelDown();
    }
  }

  void _noteHello(Map<String, Object?> snapshot) {
    final capabilities = snapshot['capabilities'];
    _resources = capabilities is List && capabilities.contains('resources');
    final version = snapshot['daemon'];
    _daemonVersion = version is String ? version : null;
    final fork = snapshot['coreFork'];
    _legacy = snapshot['platform'] == 'windows' &&
        (fork == null || fork == '' || fork == '1.14.9-yotavpn.1');
    _seenHello = true;
    _live = true;
    _backoffIndex = 0;
    _graceTimer?.cancel();
    _announced = false;
    _apply(snapshot);
    if (!_helloWaiter.isCompleted) _helloWaiter.complete();
  }

  Future<void> _reconnectLoop() async {
    if (_looping || _disposed || _live || !_seenHello) return;
    _looping = true;
    try {
      while (!_disposed && !_live) {
        await _delay(_nextBackoff());
        if (_disposed || _live) break;
        try {
          await _connectOnce();
        } on _ChannelDown {
          continue;
        }
      }
    } finally {
      _looping = false;
    }
  }

  Duration _nextBackoff() {
    final index = _backoffIndex >= _backoff.length
        ? _backoff.length - 1
        : _backoffIndex;
    if (_backoffIndex < _backoff.length - 1) _backoffIndex++;
    return _backoff[index];
  }

  Future<void> _delay(Duration duration) {
    _cancelBackoff();
    final waiter = Completer<void>();
    _backoffWaiter = waiter;
    _backoffTimer = Timer(duration, () {
      if (!waiter.isCompleted) waiter.complete();
    });
    return waiter.future;
  }

  void _cancelBackoff() {
    _backoffTimer?.cancel();
    _backoffTimer = null;
    final waiter = _backoffWaiter;
    _backoffWaiter = null;
    if (waiter != null && !waiter.isCompleted) waiter.complete();
  }

  Future<Map<String, Object?>> _rpc(
    int gen,
    String method,
    Map<String, Object?> params,
    Duration timeout,
  ) async {
    final link = _link;
    if (gen != _generation || link == null || timeout <= Duration.zero) {
      throw const _ChannelDown();
    }
    final id = _nextId++;
    final completer = Completer<Map<String, Object?>>();
    _inflight[id] = completer;
    try {
      link.add(
        utf8.encode(
          '${jsonEncode({'id': id, 'method': method, 'params': params})}\n',
        ),
      );
    } catch (_) {
      _inflight.remove(id);
      if (method != 'resources') _onClosed(gen);
      throw const _ChannelDown();
    }
    final timer = Timer(timeout, () {
      if (completer.isCompleted) return;
      _inflight.remove(id);
      completer.completeError(const _ChannelDown());
      if (method != 'resources') _onClosed(gen);
    });
    try {
      return await completer.future;
    } finally {
      timer.cancel();
    }
  }

  void _onData(int gen, List<int> data) {
    if (gen != _generation || _disposed) return;
    final List<String> lines;
    try {
      lines = _framer.add(data);
    } catch (_) {
      _onClosed(gen);
      return;
    }
    for (final line in lines) {
      if (gen != _generation) return;
      _dispatch(line, gen);
    }
  }

  void _dispatch(String line, int gen) {
    if (line.isEmpty) {
      _onClosed(gen);
      return;
    }
    final Object? decoded;
    try {
      decoded = jsonDecode(line);
    } catch (_) {
      _onClosed(gen);
      return;
    }
    if (decoded is! Map) {
      _onClosed(gen);
      return;
    }
    if (decoded.containsKey('id')) {
      final id = decoded['id'];
      final key = id is int ? id : (id is num ? id.toInt() : null);
      final pending = key == null ? null : _inflight.remove(key);
      if (pending == null || pending.isCompleted) return;
      final error = decoded['error'];
      if (error is Map) {
        final message = error['message'];
        final code = error['code'];
        final text = message is String && message.trim().isNotEmpty
            ? message.trim()
            : 'Ошибка службы YotaVPN.';
        pending.completeError(
          _RpcException(code is String ? code : 'internal', text),
        );
        return;
      }
      final result = decoded['result'];
      if (result is Map) {
        pending.complete(Map<String, Object?>.from(result));
        return;
      }
      pending.completeError(
        _RpcException('internal', 'Ошибка службы YotaVPN.'),
      );
      return;
    }
    final event = decoded['event'];
    final payload = decoded['data'];
    if (payload is! Map) return;
    if (event == 'status') {
      _apply(payload);
    } else if (event == 'log') {
      final level = payload['level'];
      final message = payload['message'];
      addLog(
        level is String && level.isNotEmpty ? level : 'info',
        message is String ? message : '',
      );
    }
  }

  void _apply(Map<dynamic, dynamic> data) {
    if (_disposed) return;
    final state = data['state'];
    final mapped = switch (state) {
      'stopped' => CoreStatus.stopped,
      'starting' => CoreStatus.starting,
      'running' => CoreStatus.running,
      'stopping' => CoreStatus.stopping,
      'error' => CoreStatus.error,
      _ => null,
    };
    _reportedIdle = mapped == CoreStatus.stopped || mapped == CoreStatus.error;
    if (mapped == CoreStatus.running) {
      final port = data['diagnosticsPort'];
      _diagnosticsPort = port is int && port >= 1 && port <= 65535
          ? port
          : null;
    } else if (mapped != null) {
      _diagnosticsPort = null;
    }
    if (mapped != null) setStatus(mapped);
  }

  void _onClosed(int gen) {
    if (_disposed || gen != _generation) return;
    _generation++;
    final wasLive = _live;
    _live = false;
    final link = _link;
    _link = null;
    final sub = _sub;
    _sub = null;
    sub?.cancel();
    if (link != null) unawaited(link.close());
    _framer = _Framer();
    _failInflight();
    if (!wasLive) return;
    if (_helloWaiter.isCompleted) _helloWaiter = _waiter();
    _graceTimer?.cancel();
    _graceTimer = Timer(_grace, () {
      if (!_disposed && !_live) unawaited(_showMissingLater());
    });
    unawaited(_reconnectLoop());
  }

  void _showMissing() {
    if (_disposed) return;
    setStatus(CoreStatus.error);
    if (_announced) return;
    _announced = true;
    addLog('error', daemonMissingMessage);
  }

  Future<void> _showMissingLater() async {
    _showMissing();
    await _flush();
  }

  void _failInflight() {
    final pending = _inflight.values.toList();
    _inflight.clear();
    for (final completer in pending) {
      if (!completer.isCompleted) completer.completeError(const _ChannelDown());
    }
  }

  void _failWaiter() {
    if (_helloWaiter.isCompleted) return;
    _helloWaiter.completeError(StateError(daemonMissingMessage));
  }

  Map<String, Object?> _decodeConfig(String configJson) {
    final Object? decoded;
    try {
      decoded = jsonDecode(configJson);
    } catch (_) {
      throw StateError('Некорректный конфиг.');
    }
    if (decoded is! Map) throw StateError('Некорректный конфиг.');
    return Map<String, Object?>.from(decoded);
  }
}

bool _hasXhttp(Object? config) {
  final outbounds = config is Map ? config['outbounds'] : null;
  if (outbounds is! List) return false;
  return outbounds.whereType<Map>().any((outbound) {
    final transport = outbound['transport'];
    return transport is Map && transport['type'] == 'xhttp';
  });
}

class _RpcException implements Exception {
  _RpcException(this.code, this.message);
  final String code;
  final String message;
}

Completer<void> _waiter() {
  final completer = Completer<void>();
  completer.future.ignore();
  return completer;
}

/// Splits a byte stream into NDJSON lines. A CR or a frame over 4 MiB closes the connection.
class _Framer {
  static const maxFrame = 4 * 1024 * 1024;
  final _buf = <int>[];

  List<String> add(List<int> data) {
    final lines = <String>[];
    for (final byte in data) {
      if (byte == 0x0D) throw const FormatException();
      if (byte == 0x0A) {
        lines.add(utf8.decode(_buf));
        _buf.clear();
        continue;
      }
      if (_buf.length >= maxFrame - 1) throw const FormatException();
      _buf.add(byte);
    }
    return lines;
  }
}
