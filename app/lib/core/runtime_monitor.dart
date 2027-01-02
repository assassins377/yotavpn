import 'dart:async';
import 'dart:io';

import '../platform/releases.dart' show appVersion;
import 'android_core_service.dart';
import 'core_service.dart';
import 'daemon_core_service.dart';
import 'desktop_core_service.dart';
import 'process_usage.dart';
import 'window_notifier.dart';

enum CoreLocation { shared, daemon, linuxTun, unknown }

enum WindowPeriod {
  visible('Окно видно'),
  hidden('Окно скрыто'),
  mixed('Смена видимости');

  const WindowPeriod(this.label);
  final String label;
}

typedef ConnectionReading = ({bool tun, int? delayMs, int? down, int? up});
typedef Usage = ({double? cpu, int? bytes, int intervalUs});
typedef ResourceSample = ({
  Duration elapsed,
  CoreStatus status,
  WindowPeriod window,
  CoreLocation location,
  Usage app,
  Usage core,
  ConnectionReading? network,
});

/// Wall time is monotonic. 100% is one logical CPU. A process may use more.
class _Meter {
  ProcessCounters? _previous;
  Duration? _time;

  Usage read(ProcessCounters? now, Duration at) {
    final last = _previous;
    final us = (at - (_time ?? at)).inMicroseconds;
    _time = at;
    _previous = now;
    double? percent;
    final prev = last?.cpuUs;
    final next = now?.cpuUs;
    if (last?.generation == now?.generation &&
        prev != null &&
        next != null &&
        next >= prev &&
        us >= 250000) {
      percent = 100 * (next - prev) / us;
    }
    return (cpu: percent, bytes: now?.rssBytes, intervalUs: us);
  }
}

/// Distinguish shared engines from separate processes. Never export PIDs.
CoreLocation coreLocation(CoreService core) {
  if (core is DaemonCoreService) return CoreLocation.daemon;
  if (core is DesktopCoreService && core.linuxTunPid != null) {
    return CoreLocation.linuxTun;
  }
  if (core is AndroidCoreService || core is DesktopCoreService) {
    return CoreLocation.shared;
  }
  return CoreLocation.unknown;
}

Future<ProcessCounters?> coreCounters(CoreService core) async {
  if (core is DaemonCoreService) return core.resources();
  if (core is DesktopCoreService) {
    final pid = core.linuxTunPid;
    if (pid != null) {
      final result = await linuxTunCounters(pid);
      if (core.linuxTunPid == pid) return result;
    }
  }
  return null;
}

/// In-memory only. Read a fixed set of numbers, never parse the work log.
class RuntimeMonitor extends WindowNotifier {
  RuntimeMonitor({
    required this.location,
    required this.connection,
    required this.readCore,
    this.readApp = currentCounters,
    Duration Function()? elapsed,
  }) : _elapsed = elapsed ?? _timerClock();

  static Duration Function() _timerClock() {
    final watch = Stopwatch()..start();
    return () => watch.elapsed;
  }

  final CoreLocation Function() location;
  final ConnectionReading Function() connection;
  final Future<ProcessCounters?> Function() readCore;
  final ProcessCounters Function() readApp;
  final Duration Function() _elapsed;

  static const capacity = 60;
  final _samples = <ResourceSample>[];
  List<ResourceSample> get samples => List.unmodifiable(_samples);
  int get sampleCount => _samples.length;
  ResourceSample? get latest => _samples.lastOrNull;
  Duration? _startup;
  Duration? get startup => _startup;
  ({Duration elapsed, bool failed})? _initialLoad;
  String get initialLoadText {
    final load = _initialLoad;
    if (load == null) return '—';
    return '${load.elapsed.inMilliseconds} мс${load.failed ? " (с ошибкой)" : ""}';
  }

  bool _visibilityChanged = false;
  CoreStatus _status = CoreStatus.stopped;
  CoreStatus get status => _status;
  var _visible = false;
  var _closed = false;
  var _epoch = 0;
  Timer? _timer;
  var _app = _Meter();
  var _core = _Meter();

  // The initial catalog may finish before or after rasterization.
  void initialLoadFinished({required bool failed}) {
    if (_closed || _initialLoad != null) return;
    _initialLoad = (elapsed: _elapsed(), failed: failed);
    notifyListeners();
  }

  void firstFrame(Duration elapsed) {
    if (_closed || _startup != null) return;
    _startup = elapsed;
    _schedule();
    notifyListeners();
  }

  @override
  void setWindowVisible(bool value) {
    if (_closed || windowVisible == value) return;
    _visibilityChanged = true;
    super.setWindowVisible(value);
    if (_visible && _status != CoreStatus.running) _schedule();
  }

  void setVisible(bool visible) {
    if (_closed || _visible == visible) return;
    _visible = visible;
    if (_status != CoreStatus.running) _schedule();
  }

  void setStatus(CoreStatus value) {
    if (_closed || _status == value) return;
    _status = value;
    _schedule();
    notifyListeners();
  }

  void _schedule() {
    _timer?.cancel();
    _epoch++;
    _app = _Meter();
    _core = _Meter();
    if (_startup == null ||
        ((!_visible || !windowVisible) && _status != CoreStatus.running)) {
      return;
    }
    // Defer until connection listeners finish updating their own state.
    _timer = Timer(Duration.zero, () => _sample(_epoch, first: true));
  }

  Future<void> _sample(int epoch, {bool first = false}) async {
    if (_closed || epoch != _epoch) return;
    final mixed = !first && _visibilityChanged;
    _visibilityChanged = false;
    final at = _elapsed();
    final where = location();
    final network = _status == CoreStatus.running ? connection() : null;
    final app = _app.read(readApp(), at);
    ProcessCounters? separate;
    if (where == CoreLocation.daemon || where == CoreLocation.linuxTun) {
      try {
        separate = await readCore();
      } catch (_) {
        // Optional measurements may fail without affecting tunnel health.
      }
    }
    if (_closed || epoch != _epoch) return;
    final sample = (
      elapsed: at,
      status: _status,
      // A change during a daemon read can straddle both CPU intervals.
      // Keep the flag for the next sample in that case.
      window: mixed || _visibilityChanged
          ? WindowPeriod.mixed
          : windowVisible
          ? WindowPeriod.visible
          : WindowPeriod.hidden,
      location: where,
      app: app,
      core: _core.read(separate, _elapsed()),
      network: network,
    );
    _samples.add(sample);
    if (_samples.length > capacity) _samples.removeAt(0);
    _timer = Timer(Duration(seconds: first ? 2 : 10), () => _sample(epoch));
    notifyListeners();
  }

  /// Human-readable clipboard format. Only numeric data and known enums.
  String report() {
    final output = StringBuffer()
      ..writeln('YotaVPN $appVersion · ${Platform.operatingSystem}')
      ..writeln('Первый кадр от main, мс: ${_startup?.inMilliseconds ?? "—"}')
      ..writeln('Профили и настройки от main: $initialLoadText')
      ..writeln('Состояние: ${status.name}. CPU в % одного ядра, RAM в МиБ.')
      ..writeln('shared = общий процесс. — = нет замера.');
    _writeSummary(output, _samples);
    output.writeln(
      'Секунды до отчёта | VPN | процесс | CPU приложения | RAM приложения | CPU ядра | RAM ядра | режим | пинг мс | приём Б/с | передача Б/с | окно',
    );
    final now = _elapsed();
    for (final item in _samples) {
      final net = item.network;
      output.writeln(
        [
          (now - item.elapsed).inSeconds,
          item.status.name,
          item.location.name,
          item.app.cpu?.toStringAsFixed(2),
          toMiB(item.app.bytes),
          item.core.cpu?.toStringAsFixed(2),
          toMiB(item.core.bytes),
          if (net == null) null else if (net.tun) 'TUN' else 'proxy',
          net?.delayMs,
          net?.down,
          net?.up,
          item.window.label,
        ].map((v) => v ?? '—').join(' | '),
      );
    }
    return output.toString();
  }

  @override
  void dispose() {
    _closed = true;
    _timer?.cancel();
    super.dispose();
  }
}

String? toMiB(int? bytes) =>
    bytes == null ? null : (bytes / (1024 * 1024)).toStringAsFixed(1);

/// Average only observed values. CPU readings cover intervals of unequal
/// duration (the second reading is after 2 seconds, later ones after 10).
String _range(
  Iterable<(num?, int)> values, {
  int decimals = 1,
  int divisor = 1,
}) {
  double sum = 0;
  double? peak;
  var weight = 0;
  for (final (raw, span) in values) {
    if (raw == null || span <= 0) continue;
    final value = raw / divisor;
    weight += span;
    sum += value * span;
    if (peak == null || value > peak) peak = value;
  }
  if (peak == null) return '—';
  return '${(sum / weight).toStringAsFixed(decimals)} / ${peak.toStringAsFixed(decimals)}';
}

void _writeUsage(StringBuffer out, String name, Iterable<Usage> usages) {
  final cpu = _range(usages.map((u) => (u.cpu, u.intervalUs)), decimals: 2);
  final ram = _range(usages.map((u) => (u.bytes, 1)), divisor: 1024 * 1024);
  out.writeln('$name · CPU % $cpu · RAM МиБ $ram');
}

/// Build on export only. Independent processes and modes must not be added
/// together or averaged across, even if the user reconnects during the window.
void _writeSummary(StringBuffer out, List<ResourceSample> samples) {
  if (samples.isEmpty) return;
  final groups = <(CoreLocation, bool?, WindowPeriod), List<ResourceSample>>{};
  for (final sample in samples) {
    (groups[(sample.location, sample.network?.tun, sample.window)] ??= []).add(
      sample,
    );
  }
  out.writeln('Сводка по таблице · среднее / максимум');
  out.writeln(
    'Среднее CPU взвешено по времени. Для каждого показателя пропуски исключены.',
  );
  for (final entry in groups.entries) {
    final (location, tun, window) = entry.key;
    final rows = entry.value;
    final mode = tun == null
        ? 'Без активного VPN'
        : tun
        ? 'TUN'
        : 'Прокси';
    out.writeln(
      '$mode · ${location.name} · замеров ${rows.length} · ${window.label}',
    );
    _writeUsage(
      out,
      location == CoreLocation.shared ? 'Общий процесс' : 'Приложение',
      rows.map((s) => s.app),
    );
    if (location == CoreLocation.daemon || location == CoreLocation.linuxTun) {
      _writeUsage(out, 'Ядро', rows.map((s) => s.core));
    }
    if (tun != null) {
      final network = rows.map((s) => s.network!);
      final delay = _range(network.map((n) => (n.delayMs, 1)));
      final down = _range(network.map((n) => (n.down, 1)));
      final up = _range(network.map((n) => (n.up, 1)));
      out.writeln('Пинг мс $delay · приём Б/с $down · передача Б/с $up');
    }
  }
  if (groups.keys.any((key) => key.$2 != null)) {
    out.writeln(
      'Пинг может повторяться до новой проверки. Скорость отражает момент замера.',
    );
  }
  out.writeln();
}
