import 'dart:async';

import 'package:flutter/foundation.dart';

import 'core_diagnostics.dart';
import 'core_service.dart';
import 'work_log.dart';

/// Writes connection timing, throughput and delay into [WorkLog].
///
/// Traffic lines are at most one per [sampleInterval]. The in-memory [summary]
/// is what the logs screen shows.
class PerformanceLog extends ChangeNotifier {
  PerformanceLog(
    this._file, {
    this.sampleInterval = const Duration(seconds: 10),
    DateTime Function()? clock,
  }) : _clock = clock ?? DateTime.now;

  final WorkLog _file;
  final Duration sampleInterval;
  final DateTime Function() _clock;

  CoreStatus? _status;
  DateTime? _statusSince;
  DateTime? _sessionStart;
  int? _delayMs;
  int? _down;
  int? _up;
  DateTime? _lastTrafficWrite;
  Stream<TrafficSample>? _followed;
  StreamSubscription<TrafficSample>? _traffic;
  var _closed = false;

  String? get workPath => _file.workPath;
  String? get performancePath => _file.performancePath;

  /// Russian one-line snapshot for the logs screen.
  String get summary {
    final parts = <String>[];
    if (_down != null && _up != null) {
      parts.add('приём ${formatRate(_down!)}');
      parts.add('передача ${formatRate(_up!)}');
    }
    if (_delayMs != null) parts.add('задержка $_delayMs мс');
    final started = _sessionStart;
    if (_status == CoreStatus.running && started != null) {
      parts.add('сессия ${formatElapsed(_clock().difference(started))}');
    }
    if (parts.isEmpty) return 'Замеров производительности пока нет';
    return parts.join(' · ');
  }

  /// Remember the status at startup so the first change has a duration.
  void prime(CoreStatus status) {
    _status = status;
    _statusSince = _clock();
  }

  void noteStatus(CoreStatus status) {
    if (_closed || _status == status) return;
    final now = _clock();
    final since = _statusSince;
    final previous = _status;
    if (previous != null && since != null) {
      final ms = now.difference(since).inMilliseconds;
      _file.performance(
        now,
        'status',
        'from=${previous.name} to=${status.name} ms=$ms',
      );
    }
    _status = status;
    _statusSince = now;
    if (status == CoreStatus.running) _sessionStart = now;
    if (status == CoreStatus.stopped || status == CoreStatus.error) {
      _sessionStart = null;
    }
    notifyListeners();
  }

  void noteDelay(int? milliseconds) {
    if (_closed || milliseconds == null || milliseconds == _delayMs) return;
    _delayMs = milliseconds;
    _file.performance(_clock(), 'delay', 'ms=$milliseconds');
    notifyListeners();
  }

  void followStream(Stream<TrafficSample>? stream) {
    if (_closed) return;
    if (identical(_followed, stream) && (stream == null || _traffic != null)) {
      return;
    }
    _followed = stream;
    unawaited(_traffic?.cancel());
    _traffic = null;
    if (stream == null) return;
    _traffic = stream.listen(_onTraffic, onError: (Object _, StackTrace _) {});
  }

  void _onTraffic(TrafficSample sample) {
    if (_closed) return;
    final changed = _down != sample.download || _up != sample.upload;
    _down = sample.download;
    _up = sample.upload;
    final now = _clock();
    final last = _lastTrafficWrite;
    final due = last == null || now.difference(last) >= sampleInterval;
    if (due) {
      _lastTrafficWrite = now;
      _file.performance(
        now,
        'traffic',
        'down=${sample.download} up=${sample.upload}',
      );
    }
    if (changed || due) notifyListeners();
  }

  @override
  void dispose() {
    _closed = true;
    unawaited(_traffic?.cancel());
    _traffic = null;
    super.dispose();
  }
}

/// Session volume: `976,6 КБ`, `3,8 МБ`.
String formatBytes(int bytes) {
  if (bytes < 1024) return '$bytes Б';
  const units = ['КБ', 'МБ', 'ГБ', 'ТБ'];
  var value = bytes / 1024;
  var unit = 0;
  while (value >= 1024 && unit < units.length - 1) {
    value /= 1024;
    unit++;
  }
  final text = value.toStringAsFixed(1).replaceAll('.', ',');
  return '$text ${units[unit]}';
}

String formatRate(int bytesPerSecond) {
  final megabits = bytesPerSecond * 8 / 1000000;
  if (megabits >= 1) {
    return '${megabits.toStringAsFixed(1).replaceAll('.', ',')} Мбит/с';
  }
  final kilobits = bytesPerSecond * 8 / 1000;
  if (kilobits >= 1) return '${kilobits.toStringAsFixed(0)} Кбит/с';
  return '$bytesPerSecond Б/с';
}

String formatElapsed(Duration duration) {
  final seconds = duration.inSeconds;
  if (seconds < 60) return '$seconds с';
  final minutes = seconds ~/ 60;
  final rest = seconds % 60;
  if (minutes < 60) return '$minutes мин $rest с';
  final hours = minutes ~/ 60;
  return '$hours ч ${minutes % 60} мин';
}
