import 'dart:async';

enum CoreStatus { stopped, starting, running, stopping, error }

class CoreLogLine {
  CoreLogLine(this.level, this.message, [DateTime? time]) : time = time ?? DateTime.now();
  final String level;
  final String message;
  final DateTime time;
  @override
  String toString() => '[$level] $message';
}

/// Platform-independent interface to the sing-box core.
abstract class CoreService {
  /// Starts the core with a full sing-box JSON config.
  Future<void> start(String configJson);
  Future<void> stop();
  Stream<CoreStatus> get status;
  Stream<CoreLogLine> get logs;
  CoreStatus get currentStatus;
  Future<String> version();
  Future<void> dispose();
}

CoreStatus parseCoreStatus(String s) {
  switch (s) {
    case 'running':
      return CoreStatus.running;
    case 'starting':
      return CoreStatus.starting;
    case 'error':
      return CoreStatus.error;
    default:
      return CoreStatus.stopped;
  }
}

/// Shared stream plumbing for implementations.
abstract class CoreServiceBase implements CoreService {
  final _status = StreamController<CoreStatus>.broadcast();
  final _logs = StreamController<CoreLogLine>.broadcast();
  CoreStatus _current = CoreStatus.stopped;

  @override
  Stream<CoreStatus> get status => _status.stream;
  @override
  Stream<CoreLogLine> get logs => _logs.stream;
  @override
  CoreStatus get currentStatus => _current;

  void setStatus(CoreStatus s) {
    if (s == _current) return;
    _current = s;
    _status.add(s);
  }

  void addLog(String level, String message) => _logs.add(CoreLogLine(level, message));

  @override
  Future<void> dispose() async {
    await _status.close();
    await _logs.close();
  }
}
