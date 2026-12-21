import 'dart:async';

import 'package:flutter/foundation.dart';

import 'core_diagnostics.dart';

/// Session traffic for one running core.
///
/// Clash `/traffic` sends the bytes moved since the previous sample, about
/// once a second. The sample is the current speed, and the sum is how much
/// has passed through this session. One subscription is shared so a second
/// screen does not steal the counters.
class TrafficAccount extends ChangeNotifier {
  CoreDiagnostics? _diagnostics;
  StreamSubscription<TrafficSample>? _subscription;
  var _generation = 0;
  var _closed = false;
  var _retryWait = false;
  Timer? _retryTimer;
  static const capacity = 60;
  final _recent = <TrafficSample?>[];
  List<TrafficSample?> get recent => List.unmodifiable(_recent);
  bool get measured => _measured;
  bool _measured = false;
  void _append(TrafficSample? sample) {
    _recent.add(sample);
    if (_recent.length > capacity) _recent.removeAt(0);
  }

  int _downloadTotal = 0;
  int _uploadTotal = 0;
  int? _downloadRate;
  int? _uploadRate;

  final _samples = StreamController<TrafficSample>.broadcast();

  /// Samples already counted in [downloadTotal] and [uploadTotal].
  Stream<TrafficSample> get samples => _samples.stream;

  int get downloadTotal => _downloadTotal;
  int get uploadTotal => _uploadTotal;
  int? get downloadRate => _downloadRate;
  int? get uploadRate => _uploadRate;

  void follow(CoreDiagnostics? diagnostics) {
    if (_closed || identical(_diagnostics, diagnostics)) return;
    final generation = ++_generation;
    final previous = _subscription;
    _subscription = null;
    _diagnostics = diagnostics;
    unawaited(previous?.cancel());
    _retryTimer?.cancel();
    _retryWait = false;
    _recent.clear();
    _measured = false;
    _downloadTotal = 0;
    _uploadTotal = 0;
    _downloadRate = null;
    _uploadRate = null;
    notifyListeners();
    if (diagnostics != null) _listen(diagnostics, generation);
  }

  void _listen(CoreDiagnostics diagnostics, int generation) {
    _subscription = diagnostics.traffic().listen(
      (sample) {
        if (generation != _generation || _closed) return;
        _append(sample);
        _measured = true;
        _downloadRate = sample.download;
        _uploadRate = sample.upload;
        _downloadTotal += sample.download;
        _uploadTotal += sample.upload;
        if (!_samples.isClosed) _samples.add(sample);
        notifyListeners();
      },
      onError: (Object _, StackTrace _) {
        if (generation != _generation || _closed) return;
        _subscription = null;
        _retry(diagnostics, generation);
      },
      onDone: () {
        if (generation != _generation || _closed) return;
        _subscription = null;
        _retry(diagnostics, generation);
      },
    );
  }

  void _retry(CoreDiagnostics diagnostics, int generation) {
    if (_retryWait) return;
    _retryWait = true;
    if (_recent.isNotEmpty && _recent.last != null) {
      _append(null);
      notifyListeners();
    }
    _retryTimer = Timer(const Duration(seconds: 2), () {
      _retryTimer = null;
      _retryWait = false;
      if (generation != _generation || _closed) return;
      _listen(diagnostics, generation);
    });
  }

  @override
  void dispose() {
    _closed = true;
    _generation++;
    _retryTimer?.cancel();
    _retryTimer = null;
    unawaited(_subscription?.cancel());
    _subscription = null;
    unawaited(_samples.close());
    super.dispose();
  }
}
