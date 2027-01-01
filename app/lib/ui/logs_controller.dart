import 'dart:async';

import '../core/core_service.dart';
import '../core/work_log.dart';
import '../core/window_notifier.dart';

/// Keeps the on-screen log buffer. Connection and load failures share it.
class LogsController extends WindowNotifier {
  LogsController({required this.isDisposed, this.workLog});

  static const maxLogs = 1000;

  final bool Function() isDisposed;
  final WorkLog? workLog;
  final logs = <CoreLogLine>[];
  StreamSubscription<CoreLogLine>? _coreLogs;

  void listenToCore(Stream<CoreLogLine> logs) {
    _coreLogs = logs.listen(add);
  }

  void add(CoreLogLine line) {
    if (isDisposed()) return;
    logs.add(line);
    if (logs.length > maxLogs) logs.removeRange(0, logs.length - maxLogs);
    workLog?.write(line);
    notifyListeners();
  }

  void clear() {
    logs.clear();
    if (!isDisposed()) notifyListeners();
  }

  @override
  void dispose() {
    unawaited(_coreLogs?.cancel());
    super.dispose();
  }
}
