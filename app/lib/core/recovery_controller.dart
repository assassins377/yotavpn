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

/// Automatic failover stays inside this controller. Manual mode ignores it.
class RecoveryPolicy {
  const RecoveryPolicy({required this.manual, required this.internet, this.fallback});

  final bool manual;
  final bool internet;
  final ConnectionSnapshot? Function(ConnectionSnapshot failed)? fallback;
}

/// Owns the retry policy and health probes. Actual restarts use the same
/// serialized lifecycle as a manual connect or disconnect.
class RecoveryController {
  RecoveryController({
    required this._readState,
    required this._restore,
    required this._onChange,
    this._readPolicy,
    this._onMeasured,
    DateTime Function()? clock,
    Future<int> Function(CoreDiagnostics)? measureConnection,
  }) : _clock = clock ?? DateTime.now,
       _measureConnection = measureConnection ?? _measureHealth;

  final DateTime Function() _clock;
  final void Function(ConnectionSnapshot, int, DateTime)? _onMeasured;
  bool _reported = false;
  final RecoveryState Function() _readState;
  final Future<void> Function(ConnectionSnapshot) _restore;
  final void Function() _onChange;
  final RecoveryPolicy Function()? _readPolicy;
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
  int _sameServerAttempts = 0;
  bool _confirmed = false;
  TunnelProbeKind _probeKind = TunnelProbeKind.controlUnreachable;
  bool _exhausted = false;
  bool _stickyReason = false;
  String? _reason;
  bool get exhausted => _exhausted;
  String? get reason => _reason;

  /// A failed restart is a confirmed break. A dead control page alone is not.
  void confirmFailure() => _confirmed = true;

  static Future<int> _measureHealth(CoreDiagnostics session) => session.measureHealth();

  bool _canProbe(RecoveryState state) => state.idle && state.status == CoreStatus.running && state.active != null;

  void reset() {
    _cancelRetry();
    _cancelProbe();
    _snapshot = null;
    _retryCount = 0;
    _healthFailures = 0;
    _hasSuccessfulProbe = false;
    _sameServerAttempts = 0;
    _confirmed = false;
    _probeKind = TunnelProbeKind.controlUnreachable;
    _exhausted = false;
    _stickyReason = false;
    _reason = null;
  }

  /// The network is down. The same server stays selected and this is not its fault.
  void noteOffline() {
    final snapshot = _snapshot;
    if (snapshot == null) return;
    _cancelRetry();
    _confirmed = false;
    if (_sameServerAttempts > 0) _sameServerAttempts--;
    if (_retryCount > 0) _retryCount--;
    _stickyReason = false;
    _reason = 'Нет подключения к интернету. Повторяем тот же сервер, это не ошибка сервера.';
    _arm(const Duration(seconds: 15), snapshot);
    _onChange();
  }

  void clearProbe() {
    _cancelProbe();
    _delayMs = null;
    _reported = false;
    _healthFailures = 0;
    _hasSuccessfulProbe = false;
  }

  void watch() {
    final state = _readState();
    if (!_canProbe(state)) return;
    _cancelRetry();
    _snapshot = null;
    _sameServerAttempts = 0;
    _confirmed = false;
    _exhausted = false;
    _retryCount = 0;
    if (!_stickyReason) _reason = null;
    if (state.diagnostics != null) _scheduleProbe(const Duration(seconds: 5));
  }

  // A new network invalidates failures measured on the old one.
  int _networkEpoch = 0;
  int get networkEpoch => _networkEpoch;

  Future<void> networkChanged() async {
    _networkEpoch++;
    _healthFailures = 0;
    final state = _readState();
    if (!state.idle) return;
    final pending = _snapshot;
    if (pending == null) {
      await checkConnection();
      return;
    }
    if (!state.enabled || _retryTimer == null || _waitingForStart) return;
    if (state.status == CoreStatus.stopped || state.status == CoreStatus.error) {
      _cancelRetry();
      await _restore(pending);
    } else if (!_confirmed && state.active == pending && state.status == CoreStatus.running) {
      // Only the old network failed its probes. Give the live tunnel a chance
      // on the new network before tearing it down.
      _cancelRetry();
      _snapshot = null;
      _retryCount = 0;
      _onChange();
      await checkConnection();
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
    final epoch = _networkEpoch;
    _checkingConnection = true;
    final started = _clock();
    var localFailure = false;
    int? delay;
    try {
      final measured = await _measureConnection(session).timeout(
        const Duration(seconds: 20),
        onTimeout: () => throw const ProbeUnavailable(),
      );
      if (measured > 0) {
        delay = measured;
      } else {
        localFailure = true;
      }
    } on ProbeUnavailable {
      localFailure = true;
    } on TunnelProbeException catch (error) {
      if (epoch == _networkEpoch) _probeKind = error.kind;
    } catch (_) {
      if (epoch == _networkEpoch) _probeKind = TunnelProbeKind.controlUnreachable;
    } finally {
      _checkingConnection = false;
    }
    final current = _readState();
    if (!_canProbe(current) || current.active != active || current.diagnostics != session || _snapshot != null) {
      return;
    }

    if (epoch != _networkEpoch) {
      // Coalesce any number of changes during one measurement. Starting here
      // cancels the periodic timer and keeps only one Clash request in flight.
      await checkConnection();
      return;
    }
    if (localFailure) {
      _healthFailures = 0;
      _scheduleProbe(const Duration(seconds: 45));
      return;
    }
    if (delay != null && !_reported) {
      _reported = true;
      _onMeasured?.call(active, delay, started);
    }
    final delayChanged = _delayMs != delay;
    _delayMs = delay;
    if (current.enabled) {
      if (delay != null) {
        _hasSuccessfulProbe = true;
        _healthFailures = 0;
        _retryCount = 0;
        _probeKind = TunnelProbeKind.reachable;
        if (!_stickyReason && _reason != null) {
          _reason = null;
          _onChange();
        }
      } else if ((_hasSuccessfulProbe || _readPolicy?.call().manual == false) && ++_healthFailures >= 2) {
        // Smart mode warns even if the new session has never carried traffic.
        // Manual retries still require a previous successful probe.
        final policy = _readPolicy?.call();
        final manual = policy?.manual ?? true;
        if (!manual && policy?.internet == false) {
          _healthFailures = 0;
          _stickyReason = false;
          _reason = 'Нет подключения к интернету. Повторяем тот же сервер, это не ошибка сервера.';
          _scheduleProbe(const Duration(seconds: 15));
          _onChange();
          return;
        }
        // The core is still running. A dead page or a DNS miss inside the
        // tunnel is not a reason to tear that tunnel down.
        if (!manual) {
          _healthFailures = 0;
          _stickyReason = false;
          _reason = switch (_probeKind) {
            TunnelProbeKind.dnsFailed =>
              'Не удалось проверить DNS через ядро. Сохраняем текущее подключение.',
            TunnelProbeKind.timedOut =>
              'Превышено время ожидания контрольных сайтов. Работающий сервер не заменяем: это не доказывает отказ VPN.',
            _ => 'Контрольные сайты недоступны. Работающий сервер не заменяем: это не доказывает отказ VPN.',
          };
          _scheduleProbe(const Duration(seconds: 45));
          _onChange();
          return;
        }
        begin(active);
        _onChange();
        return;
      }
    }
    _scheduleProbe(Duration(seconds: _healthFailures > 0 ? 5 : 45));
    if (delayChanged) _onChange();
  }

  void giveUp(String reason) {
    _cancelRetry();
    _cancelProbe();
    _snapshot = null;
    _exhausted = true;
    _stickyReason = true;
    _reason = reason;
    _onChange();
  }

  void begin(ConnectionSnapshot lost, {bool confirmed = false}) {
    _cancelProbe();
    _healthFailures = 0;
    _snapshot = lost;
    _confirmed = confirmed;
    _exhausted = false;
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
    final policy = _readPolicy?.call();
    if (policy != null && !policy.manual) {
      _scheduleAuto(state, interrupted, policy);
      return;
    }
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

  void _scheduleAuto(RecoveryState state, ConnectionSnapshot interrupted, RecoveryPolicy policy) {
    if (!policy.internet) {
      _reason = 'Нет подключения к интернету. Повторяем тот же сервер, это не ошибка сервера.';
      _arm(const Duration(seconds: 15), interrupted);
      _onChange();
      return;
    }
    if (_confirmed && _sameServerAttempts >= 1) {
      final next = policy.fallback?.call(interrupted);
      if (next == null) {
        _exhausted = true;
        _snapshot = null;
        _stickyReason = true;
        _reason =
            'Резервные профили закончились. Соединение не переведено на прямое. '
            'Без включённого Kill Switch трафик вне VPN не защищён.';
        _onChange();
        return;
      }
      _snapshot = next;
      _sameServerAttempts = 0;
      _retryCount = 0;
      _stickyReason = true;
      _reason = 'Сервер не поднялся. Резерв: ${next.profile.name}.';
      interrupted = next;
    }
    _sameServerAttempts++;
    _waitingForStart = state.active != null && state.status == CoreStatus.starting;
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
    _arm(Duration(seconds: seconds), interrupted);
    _onChange();
  }

  void _arm(Duration delay, ConnectionSnapshot snapshot) {
    _retryTimer = Timer(delay, () {
      _retryTimer = null;
      _waitingForStart = false;
      unawaited(_restore(snapshot));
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
