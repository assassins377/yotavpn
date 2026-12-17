import 'dart:io';

import 'core_service.dart';

final _secretField = RegExp(
  r'(password|passwd|uuid|obfs-password|obfsPassword)(\s*[:=]\s*)(\S+)',
  caseSensitive: false,
);
final _bearer = RegExp(r'Bearer\s+\S+', caseSensitive: false);

/// Hides credentials that must not land in a log file. Server names stay.
String redactLog(String message) => message
    .replaceAllMapped(_secretField, (match) => '${match[1]}${match[2]}***')
    .replaceAll(_bearer, 'Bearer ***');

/// Directory for [WorkLog] when the process is a desktop or the override is set.
/// Android uses the app files directory from the platform channel instead.
Directory? defaultWorkLogDirectory([Map<String, String>? environment]) =>
    workLogDirectory(
      operatingSystem: Platform.operatingSystem,
      environment: environment ?? Platform.environment,
    );

/// Picks the journal directory from an OS name and an environment map.
Directory? workLogDirectory({
  required String operatingSystem,
  required Map<String, String> environment,
}) {
  final override = environment['YOTAVPN_LOG_DIR'];
  if (override != null && override.isNotEmpty) return Directory(override);
  if (operatingSystem == 'linux') {
    final state = environment['XDG_STATE_HOME'];
    if (state != null && state.isNotEmpty) return Directory('$state/yotavpn');
    final home = environment['HOME'];
    if (home == null || home.isEmpty) return null;
    return Directory('$home/.local/state/yotavpn');
  }
  if (operatingSystem == 'windows') {
    final local = environment['LOCALAPPDATA'];
    if (local == null || local.isEmpty) return null;
    return Directory('$local\\YotaVPN');
  }
  return null;
}

/// Append-only journal of the on-screen log and of performance samples.
///
/// Each file keeps one previous generation. A line that would pass [maxBytes]
/// rotates the current file to `*.1`.
class WorkLog {
  WorkLog(this.directory, {this.maxBytes = 1024 * 1024});

  static const workName = 'yotavpn.log';
  static const performanceName = 'yotavpn-perf.log';

  final Directory directory;
  final int maxBytes;

  String get workPath => _child(workName);
  String get performancePath => _child(performanceName);

  String _child(String name) =>
      '${directory.path}${Platform.pathSeparator}$name';

  /// Opens the platform journal. Returns null when the directory cannot be
  /// created. [androidFilesDir] is the app files path on Android.
  static Future<WorkLog?> tryOpen({
    Future<String?> Function()? androidFilesDir,
  }) async {
    Directory? directory;
    if (Platform.isAndroid && androidFilesDir != null) {
      try {
        final path = await androidFilesDir();
        if (path != null && path.isNotEmpty) {
          directory = Directory('$path${Platform.pathSeparator}logs');
        }
      } catch (_) {
        directory = null;
      }
    }
    directory ??= defaultWorkLogDirectory();
    if (directory == null) return null;
    try {
      return await WorkLog.open(directory);
    } on FileSystemException {
      return null;
    }
  }

  static Future<WorkLog> open(
    Directory directory, {
    int maxBytes = 1024 * 1024,
  }) async {
    await directory.create(recursive: true);
    if (!Platform.isWindows) {
      try {
        await Process.run('chmod', ['700', directory.path]);
      } on ProcessException {
        // The directory stays with the process umask.
      }
    }
    return WorkLog(directory, maxBytes: maxBytes);
  }

  void write(CoreLogLine line) {
    _append(workName, line.format());
  }

  void performance(DateTime time, String kind, String detail) {
    _append(performanceName, '${time.toIso8601String()} $kind $detail');
  }

  void _append(String name, String line) {
    final text = redactLog(line).replaceAll('\n', ' ').replaceAll('\r', '');
    final file = File(_child(name));
    final previous = File('${file.path}.1');
    try {
      if (file.existsSync()) {
        final size = file.lengthSync();
        if (size > 0 && size + text.length + 1 > maxBytes) {
          if (previous.existsSync()) previous.deleteSync();
          file.renameSync(previous.path);
        }
      }
      file.writeAsStringSync('$text\n', mode: FileMode.append, flush: true);
    } on FileSystemException {
      // A full disk must not stop the VPN session that produced the line.
    }
  }
}
