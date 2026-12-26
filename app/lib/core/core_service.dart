import 'dart:async';

enum CoreStatus { stopped, starting, running, stopping, error }

final _ansiEscape = RegExp(r'\x1B\[[0-9;]*[A-Za-z]');

/// Removes terminal colour codes such as `\x1B[37mTRACE\x1B[0m`.
String stripAnsi(String s) =>
    s.contains('\x1B') ? s.replaceAll(_ansiEscape, '') : s;

class CoreLogLine {
  CoreLogLine(this.level, String message, [DateTime? time])
    : message = stripAnsi(message),
      time = time ?? DateTime.now();
  final String level;
  final String message;
  final DateTime time;
  @override
  String toString() => '[$level] $message';

  /// One line for "Copy logs": `HH:MM:SS LEVEL message`.
  String format() {
    String two(int v) => v.toString().padLeft(2, '0');
    return '${two(time.hour)}:${two(time.minute)}:${two(time.second)} ${level.toUpperCase()} $message';
  }
}

class IncompatibleCore implements Exception {
  const IncompatibleCore();

  @override
  String toString() => 'Ядро не поддерживает эту версию XHTTP. Отключите VPN и заново откройте приложение из полностью распакованного архива.';
}

class VpnPermissionRequired implements Exception {
  const VpnPermissionRequired();

  @override
  String toString() => 'Разрешение на VPN отозвано. Подключите VPN вручную.';
}

/// A local diagnostic session could not be opened. No server was measured.
class ProbeUnavailable implements Exception {
  const ProbeUnavailable();
}

/// Platform-independent interface to the sing-box core.
abstract class CoreService {
  /// Starts the core with a full sing-box JSON config.
  Future<void> start(String configJson);

  /// A check owns the idle core but never establishes a VPN interface.
  Future<int?> startProbe(String configJson) async {
    await start(configJson);
    return diagnosticsPort;
  }

  Future<void> stopProbe() async {
    if (currentStatus != CoreStatus.stopped) await stop();
  }

  /// Restarts an existing session without prompting for system permission.
  Future<void> reconnect(String configJson) => start(configJson);
  Future<void> stop();
  Stream<CoreStatus> get status;
  Stream<CoreLogLine> get logs;
  CoreStatus get currentStatus;

  /// The OS-assigned Clash API port of a running session, when available.
  int? get diagnosticsPort => null;

  /// Latest error line from the core, used when a start fails after [start] has returned.
  String? get recentError => null;

  /// This process opens the Windows TUN adapter, so the UI must be elevated.
  /// [DaemonCoreService] returns false: the service already holds that right.
  bool get elevatesWindowsTun => true;

  Future<String> version();
  Future<void> dispose();

  /// Status of a tunnel that can outlive this window.
  ///
  /// Null means this core dies with the window, so there is nothing to adopt.
  /// A missing daemon is also null: startup must not look like a failed connect.
  Future<CoreStatus?> observe() async => null;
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
abstract class CoreServiceBase extends CoreService {
  final _status = StreamController<CoreStatus>.broadcast();
  final _logs = StreamController<CoreLogLine>.broadcast();
  CoreStatus _current = CoreStatus.stopped;
  String? _recentError;

  @override
  String? get recentError => _recentError;

  @override
  Stream<CoreStatus> get status => _status.stream;
  @override
  Stream<CoreLogLine> get logs => _logs.stream;
  @override
  CoreStatus get currentStatus => _current;

  void setStatus(CoreStatus s) {
    if (s == _current) return;
    if (s == CoreStatus.running) _recentError = null;
    _current = s;
    _status.add(s);
  }

  void addLog(String level, String message) {
    if (level == 'error' || level == 'fatal' || level == 'panic') _recentError = stripAnsi(message);
    _logs.add(CoreLogLine(level, message));
  }

  @override
  Future<void> dispose() async {
    await _status.close();
    await _logs.close();
  }
}
