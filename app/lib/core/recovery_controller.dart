import 'dart:async';

import 'connection_snapshot.dart';
import 'core_diagnostics.dart';
import 'core_service.dart';

typedef RecoveryState = ({
  ConnectionSnapshot? active,
  CoreDiagnostics? diagnostics,
  CoreStatus status,
  bool idle,
  bool enabled,
});

/// Owns the retry policy and health probes. Actual restarts use the same
/// serialized lifecycle as a manual connect or disconnect.
class RecoveryController {
  RecoveryController({
    required this._readState,
    required this._restore,
    required this._onChange,
    Future<int> Function(CoreDiagnostics)? measureConnection,
  }) : _measureConnection = measureConnection ?? _measureDelay;

  final RecoveryState Function() _readState;
  final Future<void> Function(ConnectionSnapshot) _restore;
  final void Function() _onChange;
  final Future<int> Function(CoreDiagnostics) _measureConnection;

  ConnectionSnapshot? _snapshot;
  ConnectionSnapshot? get snapshot => _snapshot;
  Timer? _retryTimer;
  bool _waitingForStart = false;
  Timer? _healthTimer;
  int _retryCount = 0;
  int _healthFailures = 0;
  bool _hasSuccessfulProbe = false;
  bool _checkingConnection = false;
  int? _delayMs;
  int? get delayMs => _delayMs;

  static Future<int> _measureDelay(CoreDiagnostics session) => session.measureDelay();

  bool _canProbe(RecoveryState state) => state.idle && state.status == CoreStatus.running && state.active != null;

  void reset() {
    _cancelRetry();
    _cancelProbe();
    _snapshot = null;
    _retryCount = 0;
    _healthFailures = 0;
    _hasSuccessfulProbe = false;
  }

  void clearProbe() {
    _cancelProbe();
    _delayMs = null;
  }

  void watch() {
    final state = _readState();
    if (!_canProbe(state)) return;
    _cancelRetry();
    _snapshot = null;
    if (state.diagnostics == null) {
      _retryCount = 0;
    } else {
      _scheduleProbe(const Duration(seconds: 5));
    }
  }

  /// Restart only after two failed probes of a previously reachable endpoint.
  Future<void> checkConnection() async {
    final initial = _readState();
    final session = initial.diagnostics;
    final active = initial.active;
    if (!_canProbe(initial) || _snapshot != null || session == null || active == null) return;
    if (_checkingConnection) {
      _scheduleProbe(const Duration(seconds: 5));
      return;
    }
    _cancelProbe();
    _checkingConnection = true;
    int? delay;
    try {
      final measured = await _measureConnection(session).timeout(const Duration(seconds: 18));
      if (measured >= 0) delay = measured;
    } catch (_) {
      // Only count failures after a successful probe through this connection.
    } finally {
      _checkingConnection = false;
    }
    final current = _readState();
    if (!_canProbe(current) || current.active != active || current.diagnostics != session || _snapshot != null) {
      return;
    }

    final delayChanged = _delayMs != delay;
    _delayMs = delay;
    if (current.enabled) {
      if (delay != null) {
        _hasSuccessfulProbe = true;
        _healthFailures = 0;
        _retryCount = 0;
      } else if (_hasSuccessfulProbe && ++_healthFailures >= 2) {
        begin(active);
        _onChange();
        return;
      }
    }
    _scheduleProbe(Duration(seconds: _healthFailures > 0 ? 5 : 45));
    if (delayChanged) _onChange();
  }

  void begin(ConnectionSnapshot lost) {
    _cancelProbe();
    _healthFailures = 0;
    _snapshot = lost;
    scheduleRetry();
  }

  void coreStopped() {
    if (_waitingForStart) _cancelRetry();
    scheduleRetry();
  }

  void scheduleRetry() {
    final state = _readState();
    final interrupted = _snapshot;
    if (!state.enabled || !state.idle || interrupted == null || _retryTimer != null) return;
    _waitingForStart = state.active != null && state.status == CoreStatus.starting;
    // Android reports the start call as finished while the service is still
    // opening the tunnel. Rule-set downloads can take longer than half a minute.
    final seconds = _waitingForStart
        ? 90
        : switch (_retryCount++) {
            0 => 2,
            1 => 4,
            2 => 8,
            3 => 16,
            4 => 32,
            _ => 60,
          };
    _retryTimer = Timer(Duration(seconds: seconds), () {
      _retryTimer = null;
      _waitingForStart = false;
      unawaited(_restore(interrupted));
    });
  }

  void _cancelRetry() {
    _retryTimer?.cancel();
    _retryTimer = null;
    _waitingForStart = false;
  }

  void _scheduleProbe(Duration delay) {
    _healthTimer ??= Timer(delay, () {
      _healthTimer = null;
      unawaited(checkConnection());
    });
  }

  void _cancelProbe() {
    _healthTimer?.cancel();
    _healthTimer = null;
  }
}
