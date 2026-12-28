import 'dart:ffi';
import 'dart:io';

import 'package:ffi/ffi.dart';

/// Cumulative CPU time for all threads and current resident memory.
/// The identity detects restarts. It is never included in the report.
typedef ProcessCounters = ({int? cpuUs, int? rssBytes, int generation});

ProcessCounters currentCounters() {
  int? rss;
  int? cpu;
  try {
    final bytes = ProcessInfo.currentRss;
    if (bytes > 0) rss = bytes;
  } catch (_) {
    // A restricted /proc may make only the time counter available.
  }
  try {
    if (Platform.isWindows) {
      cpu = _windowsCpu();
    } else if (Platform.isLinux || Platform.isAndroid) {
      cpu = _posixCpu();
    }
  } catch (_) {
    // Missing OS symbols should not prevent opening the report.
  }
  return (cpuUs: cpu, rssBytes: rss, generation: 0);
}

final _clockGetTime = DynamicLibrary.process()
    .lookupFunction<
      Int32 Function(Int32, Pointer<Long>),
      int Function(int, Pointer<Long>)
    >('clock_gettime');

int? _posixCpu() => using((arena) {
  // CLOCK_PROCESS_CPUTIME_ID on Linux and Android. Supported targets use
  // a timespec with two native longs.
  final time = arena<Long>(2);
  if (_clockGetTime(2, time) != 0) return null;
  return time[0] * 1000000 + time[1] ~/ 1000;
});

typedef _Time = Pointer<Uint64>;
final _getTimes = DynamicLibrary.open('kernel32.dll')
    .lookupFunction<
      Int32 Function(IntPtr, _Time, _Time, _Time, _Time),
      int Function(int, _Time, _Time, _Time, _Time)
    >('GetProcessTimes');

int? _windowsCpu() => using((arena) {
  // GetCurrentProcess() pseudo-handle, four FILETIMEs in 100 ns units.
  final times = arena<Uint64>(4);
  if (_getTimes(-1, times, times + 1, times + 2, times + 3) == 0) return null;
  return (times[2] + times[3]) ~/ 10;
});

// The optional Linux FFI backend launches its own TUN child. Read just that
// child's counters, never search the process list or export the command name.
final _sysconf = DynamicLibrary.process()
    .lookupFunction<Long Function(Int32), int Function(int)>('sysconf');
final _ticks = _sysconf(2); // _SC_CLK_TCK on Linux
final _pageSize = DynamicLibrary.process()
    .lookupFunction<Int32 Function(), int Function()>('getpagesize')();

Future<ProcessCounters?> linuxTunCounters(int pid) async {
  if (!Platform.isLinux || pid <= 0) return null;
  try {
    final stat = await File('/proc/$pid/stat').readAsString();
    // Field 3 follows the final ')' of comm. Fields 14,15,22,24 are
    // user ticks, system ticks, process start and RSS pages.
    final fields = stat.substring(stat.lastIndexOf(')') + 2).split(' ');
    final ticks = int.parse(fields[11]) + int.parse(fields[12]);
    final pages = int.parse(fields[21]);
    return (
      generation: int.parse(fields[19]),
      cpuUs: _ticks > 0 ? ticks * 1000000 ~/ _ticks : null,
      rssBytes: pages > 0 ? pages * _pageSize : null,
    );
  } catch (_) {
    return null;
  }
}
