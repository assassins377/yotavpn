import 'dart:async';
import 'dart:convert';
import 'dart:io';

typedef LinuxTunLog = void Function(String level, String message);

/// Owns the pipes of one Linux TUN process. Configuration travels over stdin,
/// and closing it ends the session even if the window process crashes.
class LinuxTunSession {
  LinuxTunSession._(this._process, LinuxTunLog onLog) {
    final stdout = _process.stdout.transform(const Utf8Decoder(allowMalformed: true)).transform(const LineSplitter());
    final stderr = _process.stderr.transform(const Utf8Decoder(allowMalformed: true)).transform(const LineSplitter());

    // Start draining both pipes before sending the configuration, and collect
    // the last error message before treating a process exit as a startup error.
    late int code;
    exitCode = Future.wait<void>([
      _process.exitCode.then((value) => code = value),
      stdout.forEach((line) => _readEvent(line, onLog)),
      stderr.forEach((line) => onLog('warn', line)),
    ]).then((_) => code);
    unawaited(
      exitCode.then<void>(
        (_) {
          if (!_ready.isCompleted) {
            _ready.completeError(_startupError ?? StateError('Процесс Linux TUN завершился.'));
          }
        },
        onError: (Object error, StackTrace stack) {
          if (!_ready.isCompleted) _ready.completeError(error, stack);
        },
      ),
    );
    unawaited(_process.stdin.done.then<void>((_) {}, onError: (Object _) {}));
  }

  static const protocolVersion = 1;
  static const installedProgram = '/usr/libexec/yotavpn/yotavpn-tun';
  static const portableProgram = '/usr/local/libexec/yotavpn/yotavpn-tun';
  static const _setup = 'См. раздел «Linux TUN» в README.';

  final Process _process;
  int get pid => _process.pid;
  final _ready = Completer<int?>();
  StateError? _startupError;
  late final Future<int> exitCode;
  int? diagnosticsPort;

  static Future<LinuxTunSession> start(String config, {String? program, required LinuxTunLog onLog}) async {
    final path = program ?? (File(installedProgram).existsSync() ? installedProgram : portableProgram);
    final Process process;
    try {
      process = await Process.start(path, const []);
    } on ProcessException catch (error) {
      switch (error.errorCode) {
        case 2: // ENOENT
          throw StateError('Компонент Linux TUN не установлен. $_setup');
        case 1: // EPERM (e.g. a container capability bounding set)
        case 13: // EACCES
          throw StateError('Нет доступа к Linux TUN. Проверьте права пользователя и CAP_NET_ADMIN. $_setup');
        default:
          throw StateError('Не удалось запустить Linux TUN: ${error.message}');
      }
    }

    final session = LinuxTunSession._(process, onLog);
    try {
      // Listen for readiness before writing. The helper can exit while the
      // write is still being flushed.
      final ready = session._ready.future.timeout(const Duration(seconds: 45));
      unawaited(session._writeConfig(config).catchError((Object _) {}));
      session.diagnosticsPort = await ready;
      return session;
    } on TimeoutException {
      await session._close().catchError((Object _) => -1);
      throw StateError('Ядро Linux TUN не запустилось за 45 секунд.');
    } catch (_) {
      await session._close().catchError((Object _) => -1);
      rethrow;
    }
  }

  Future<void> _writeConfig(String config) async {
    _process.stdin.writeln('{"version":$protocolVersion,"config":$config}');
    await _process.stdin.flush();
  }

  void _readEvent(String line, LinuxTunLog onLog) {
    final Object? event;
    try {
      event = jsonDecode(line);
    } on FormatException {
      return;
    }
    switch (event) {
      case {'type': 'log', 'level': final String level, 'message': final String message}:
        onLog(level, message);
      case {'type': 'error', 'message': final String message}:
        _startupError = StateError(message);
        if (!_ready.isCompleted) {
          _ready.completeError(_startupError!);
        } else {
          onLog('error', message);
        }
      case {'type': 'ready', 'version': final int version, 'port': final int port} when !_ready.isCompleted:
        if (version != protocolVersion) {
          _ready.completeError(StateError('Версия компонента Linux TUN несовместима. $_setup'));
          return;
        }
        _ready.complete(port > 0 && port <= 65535 ? port : null);
      case {'type': 'ready'} when !_ready.isCompleted:
        _ready.completeError(StateError('Версия компонента Linux TUN несовместима. $_setup'));
    }
  }

  Future<int> _close() async {
    unawaited(_process.stdin.close().then<void>((_) {}, onError: (Object _) {}));
    try {
      return await exitCode.timeout(const Duration(seconds: 4));
    } on TimeoutException {
      _process.kill(ProcessSignal.sigterm);
      try {
        return await exitCode.timeout(const Duration(seconds: 2));
      } on TimeoutException {
        _process.kill(ProcessSignal.sigkill);
        return exitCode.timeout(const Duration(seconds: 2));
      }
    }
  }

  Future<void> stop() async {
    final code = await _close();
    if (code != 0) {
      throw _startupError ?? StateError('Процесс Linux TUN завершился с кодом $code.');
    }
  }
}
