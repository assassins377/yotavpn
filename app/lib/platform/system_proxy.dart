import 'dart:convert';
import 'dart:ffi';
import 'dart:io';

import 'package:shared_preferences/shared_preferences.dart';

part 'kde_system_proxy.dart';

/// Sets / clears the OS-wide HTTP(S)+SOCKS proxy for system-proxy mode.
///
/// Implementations remember the system settings that were in place before
/// [enable] and put them back on [disable], so a proxy the user (or their
/// company) had configured before is not lost.
///
/// The original settings are also persisted ([ProxySnapshotStorage]) while our
/// proxy is applied, so [recoverStale] can put them back after a crash or a
/// force-kill that never ran [disable].
abstract class SystemProxy {
  Future<void> enable(String host, int port);

  /// Restores the settings captured by [enable]. The snapshot (in memory and
  /// persisted) is kept if any restore step fails, so calling it again retries.
  Future<void> disable();

  /// Startup crash recovery: if a persisted snapshot was left behind by an
  /// unclean exit, restore it. Returns true when stale settings were restored.
  /// Throws (keeping the snapshot for a later retry) when restoring fails.
  Future<bool> recoverStale();

  static SystemProxy forPlatform() {
    if (Platform.isWindows) return WindowsSystemProxy();
    if (Platform.isLinux) return forLinux(Platform.environment);
    return NoopSystemProxy();
  }

  static SystemProxy forLinux(Map<String, String> environment) {
    final desktop = [
      'XDG_CURRENT_DESKTOP',
      'XDG_SESSION_DESKTOP',
      'DESKTOP_SESSION',
    ].map((key) => environment[key]?.trim().toLowerCase() ?? '').where((value) => value.isNotEmpty).firstOrNull;
    const kdeNames = {'kde', 'plasma', 'plasmawayland', 'plasmax11', 'plasma-wayland', 'plasma-x11'};
    final kde = desktop == null
        ? environment['KDE_FULL_SESSION'] == 'true' || environment.containsKey('KDE_SESSION_VERSION')
        : desktop.split(':').any((name) => kdeNames.contains(name.trim()));
    if (kde) {
      return KdeSystemProxy(preferPlasma5: environment['KDE_SESSION_VERSION'] == '5');
    }
    return GnomeSystemProxy();
  }
}

class NoopSystemProxy implements SystemProxy {
  @override
  Future<void> enable(String host, int port) async {}
  @override
  Future<void> disable() async {}
  @override
  Future<bool> recoverStale() async => false;
}

/// A persisted snapshot: the original settings plus the process that owns it.
class StoredProxySnapshot {
  const StoredProxySnapshot(this.values, this.pid);
  final Map<String, dynamic> values;

  /// Process that applied our proxy; null for snapshots written by older versions.
  final int? pid;
}

/// Keep the existing Windows/GNOME key for old snapshots. KDE and GNOME
/// can share a home directory and must not overwrite each other's backups.
class ProxySnapshotStorage {
  static const key = 'yotavpn.system_proxy.snapshot';
  static String _keyFor(String kind) => kind == 'kde' ? '$key.kde' : key;

  static Future<void> save(String kind, Map<String, Object?> values, {int? ownerPid}) async {
    final prefs = await SharedPreferences.getInstance();
    final saved = await prefs.setString(
      _keyFor(kind),
      jsonEncode({'kind': kind, 'pid': ownerPid ?? pid, 'os': Platform.operatingSystem, 'values': values}),
    );
    if (!saved) throw StateError('Не удалось сохранить прежние настройки прокси.');
  }

  /// The stored snapshot for [kind]; null when absent, written by another
  /// implementation (left untouched) or invalid JSON (cleared). Retain
  /// identifiable snapshots with missing values for recovery.
  static Future<StoredProxySnapshot?> load(String kind) async {
    final prefs = await SharedPreferences.getInstance();
    final raw = prefs.getString(_keyFor(kind));
    if (raw == null) return null;
    final Object? decoded;
    try {
      decoded = jsonDecode(raw);
    } on FormatException {
      await prefs.remove(_keyFor(kind));
      return null;
    }
    if (decoded is! Map<String, dynamic> || decoded['kind'] != kind) return null;
    final values = decoded['values'];
    if (values is! Map<String, dynamic>) throw StateError('Резервная копия настроек прокси повреждена.');
    final owner = decoded['pid'];
    return StoredProxySnapshot(values, owner is int ? owner : null);
  }

  static Future<void> clear([String kind = '']) async {
    final prefs = await SharedPreferences.getInstance();
    if (!await prefs.remove(_keyFor(kind))) {
      throw StateError('Не удалось удалить резервную копию настроек прокси.');
    }
  }
}

/// Whether process [pid] is a running yotavpn instance (used to tell a live
/// first instance from a crash leftover).
typedef PidAliveCheck = bool Function(int pid);

/// Executable names that identify a yotavpn process (so a recycled PID that
/// now belongs to some other program does not count as "owner still alive").
bool _isYotavpnName(String name) {
  final n = name.toLowerCase();
  if (n.contains('yotavpn')) return true;
  final own = Platform.resolvedExecutable.split(RegExp(r'[\\/]')).last.toLowerCase();
  return own.isNotEmpty && n.trim() == own;
}

/// True when `tasklist /FI "PID eq <pid>" /FO CSV /NH` output shows [pid] as a
/// yotavpn process. "INFO: No tasks..." and other image names mean not alive.
bool tasklistShowsYotavpn(String stdout, int pid) {
  for (final line in stdout.split(RegExp(r'\r?\n'))) {
    final cols = RegExp(r'"([^"]*)"').allMatches(line).map((m) => m[1]!).toList();
    if (cols.length >= 2 && cols[1] == '$pid') return _isYotavpnName(cols[0]);
  }
  return false;
}

/// True when the /proc entry of a process looks like yotavpn (comm or the
/// first element of cmdline).
bool procLooksLikeYotavpn({String? comm, String? cmdline}) {
  if (comm != null && _isYotavpnName(comm.trim())) return true;
  final exe = cmdline?.split('\u0000').first;
  return exe != null && exe.isNotEmpty && _isYotavpnName(exe.split('/').last);
}

/// Default liveness check: Windows via `tasklist`, Linux via `/proc`.
bool defaultIsPidAlive(int target) {
  if (Platform.isWindows) {
    final r = Process.runSync('tasklist', ['/FI', 'PID eq $target', '/FO', 'CSV', '/NH']);
    return r.exitCode == 0 && tasklistShowsYotavpn('${r.stdout}', target);
  }
  final dir = Directory('/proc/$target');
  if (!dir.existsSync()) return false;
  String? read(String f) {
    try {
      return File('/proc/$target/$f').readAsStringSync();
    } catch (_) {
      return null;
    }
  }

  return procLooksLikeYotavpn(comm: read('comm'), cmdline: read('cmdline'));
}

/// Loads the persisted snapshot for [kind] if it is a crash leftover.
/// Returns null when there is none, or when it belongs to ANOTHER yotavpn
/// instance that is still running (its snapshot must stay intact). Snapshots
/// without an owner pid (older versions) are treated as stale. If the
/// liveness check itself fails the snapshot is conservatively left alone.
Future<StoredProxySnapshot?> loadStaleSnapshot(
  String kind, {
  required int ownPid,
  required PidAliveCheck isAlive,
}) async {
  final stored = await ProxySnapshotStorage.load(kind);
  if (stored == null) return null;
  final owner = stored.pid;
  if (owner != null && owner != ownPid) {
    try {
      if (isAlive(owner)) return null;
    } catch (_) {
      return null;
    }
  }
  return stored;
}

/// Result of an external command (reg.exe, gsettings).
class CommandResult {
  const CommandResult(this.exitCode, this.stdout, this.stderr);
  final int exitCode;
  final String stdout;
  final String stderr;
}

/// Runs an external command. Injectable so snapshot/restore can be unit
/// tested with an in-memory fake instead of a real registry or gsettings.
typedef CommandRunner = Future<CommandResult> Function(String executable, List<String> args);

Future<CommandResult> runCommand(String executable, List<String> args) async {
  final r = await Process.run(executable, args);
  return CommandResult(r.exitCode, '${r.stdout}', '${r.stderr}');
}

typedef _SetOptC = Int32 Function(Pointer<Void>, Uint32, Pointer<Void>, Uint32);
typedef _SetOptD = int Function(Pointer<Void>, int, Pointer<Void>, int);

/// A registry value as read from `reg query`: [present] false means the value
/// did not exist. [type] is e.g. REG_SZ / REG_DWORD, [data] the raw text.
class RegValue {
  const RegValue.absent() : present = false, type = '', data = '';
  const RegValue(this.type, this.data) : present = true;
  final bool present;
  final String type;
  final String data;

  @override
  String toString() => present ? '$type:$data' : '<absent>';
}

/// WinINet proxy via HKCU registry + InternetSetOptionW so running apps
/// pick the change up immediately. No admin rights needed.
class WindowsSystemProxy implements SystemProxy {
  WindowsSystemProxy({CommandRunner? run, void Function()? notify, PidAliveCheck? isPidAlive, int? currentPid})
    : _run = run ?? runCommand,
      _notify = notify ?? _winInetNotify,
      _isPidAlive = isPidAlive ?? defaultIsPidAlive,
      _ownPid = currentPid ?? pid;

  static const _key = r'HKCU\Software\Microsoft\Windows\CurrentVersion\Internet Settings';
  static const _optionSettingsChanged = 39;
  static const _optionRefresh = 37;
  static const _names = ['ProxyEnable', 'ProxyServer', 'ProxyOverride'];

  static const _busy = 'Системный прокси уже используется другим экземпляром YotaVPN.';

  /// Local/LAN addresses never go through the proxy.
  static const bypass =
      'localhost;127.*;10.*;172.16.*;172.17.*;172.18.*;172.19.*;172.20.*;172.21.*;172.22.*;172.23.*;172.24.*;'
      '172.25.*;172.26.*;172.27.*;172.28.*;172.29.*;172.30.*;172.31.*;192.168.*;<local>';

  final CommandRunner _run;
  final void Function() _notify;
  final PidAliveCheck _isPidAlive;
  final int _ownPid;
  Map<String, RegValue>? _snapshot;

  /// True while our proxy is applied (a snapshot is held).
  bool get hasSnapshot => _snapshot != null;

  Future<void> _reg(List<String> args) async {
    final r = await _run('reg', ['add', _key, ...args, '/f']);
    if (r.exitCode != 0) throw ProcessException('reg', args, r.stderr, r.exitCode);
  }

  Future<RegValue> _query(String name) async {
    final r = await _run('reg', ['query', _key, '/v', name]);
    if (r.exitCode != 0) {
      // reg.exe returns 1 for both a missing value and access denied. Only a
      // successful listing of the parent can confirm absence across locales.
      if (r.exitCode == 1) {
        final listing = await _run('reg', ['query', _key]);
        final lines = const LineSplitter().convert(listing.stdout.trim());
        final header = _key.replaceFirst('HKCU', 'HKEY_CURRENT_USER');
        final entry = RegExp('^\\s*${RegExp.escape(name)}(?:\\s|\$)', caseSensitive: false);
        if (listing.exitCode == 0 &&
            listing.stderr.trim().isEmpty &&
            lines.isNotEmpty &&
            lines.first.toLowerCase() == header.toLowerCase() &&
            !lines.any(entry.hasMatch)) {
          return const RegValue.absent();
        }
      }
      throw StateError('Не удалось проверить наличие параметра $name в реестре Windows.');
    }
    // "    ProxyEnable    REG_DWORD    0x1"
    final re = RegExp('^\\s*${RegExp.escape(name)}\\s+(REG_\\w+)\\s*(.*)\$', caseSensitive: false, multiLine: true);
    final m = re.firstMatch(r.stdout.replaceAll('\r\n', '\n'));
    if (m == null) throw StateError('Не удалось прочитать параметр $name в реестре Windows.');
    return RegValue(m[1]!.toUpperCase(), m[2]!.trim());
  }

  Future<void> _restoreValue(String name, RegValue v) async {
    if (!v.present) {
      // Did not exist before: remove what we (or the user meanwhile) wrote.
      if ((await _query(name)).present) {
        final r = await _run('reg', ['delete', _key, '/v', name, '/f']);
        if (r.exitCode != 0) throw ProcessException('reg', ['delete', name], r.stderr, r.exitCode);
      }
      return;
    }
    var data = v.data;
    if (v.type == 'REG_DWORD') {
      // reg query prints 0x1; reg add accepts decimal or hex, keep hex.
      data = data.isEmpty ? '0' : data;
    }
    await _reg(['/v', name, '/t', v.type, '/d', data]);
  }

  static void _winInetNotify() {
    final lib = DynamicLibrary.open('wininet.dll');
    final setOption = lib.lookupFunction<_SetOptC, _SetOptD>('InternetSetOptionW');
    setOption(nullptr, _optionSettingsChanged, nullptr, 0);
    setOption(nullptr, _optionRefresh, nullptr, 0);
  }

  @override
  Future<void> enable(String host, int port) async {
    if (_snapshot == null) {
      if (await ProxySnapshotStorage.load('windows') != null && !await recoverStale()) {
        throw StateError(_busy);
      }
      final snap = <String, RegValue>{};
      for (final n in _names) {
        snap[n] = await _query(n);
      }
      // Persist before touching anything so a crash can still be recovered.
      await ProxySnapshotStorage.save('windows', {
        for (final e in snap.entries) e.key: {'present': e.value.present, 'type': e.value.type, 'data': e.value.data},
      }, ownerPid: _ownPid);
      _snapshot = snap;
    }
    try {
      await _reg(['/v', 'ProxyServer', '/t', 'REG_SZ', '/d', '$host:$port']);
      await _reg(['/v', 'ProxyOverride', '/t', 'REG_SZ', '/d', bypass]);
      await _reg(['/v', 'ProxyEnable', '/t', 'REG_DWORD', '/d', '1']);
      _notify();
    } catch (_) {
      await _rollback();
      rethrow;
    }
  }

  Future<void> _restore() async {
    final snap = _snapshot;
    if (snap == null) return; // nothing was changed by us
    Object? firstError;
    // Restore server/override first, ProxyEnable last.
    for (final n in ['ProxyServer', 'ProxyOverride', 'ProxyEnable']) {
      try {
        await _restoreValue(n, snap[n] ?? const RegValue.absent());
      } catch (e) {
        firstError ??= e;
      }
    }
    try {
      _notify();
    } catch (e) {
      firstError ??= e;
    }
    // Keep the snapshot until everything was restored, so disable() can retry.
    if (firstError != null) throw firstError;
    await ProxySnapshotStorage.clear();
    _snapshot = null;
  }

  @override
  Future<bool> recoverStale() async {
    if (_snapshot != null) return false; // our own live snapshot
    final stored = await loadStaleSnapshot('windows', ownPid: _ownPid, isAlive: _isPidAlive);
    if (stored == null) return false;
    final snap = <String, RegValue>{};
    for (final name in _names) {
      if (!stored.values.containsKey(name)) {
        throw StateError('Резервная копия настроек прокси повреждена.');
      }
      snap[name] = _storedReg(stored.values[name]);
    }
    _snapshot = snap;
    await _restore();
    return true;
  }

  /// A stored registry value. Throws before the caller assigns [_snapshot],
  /// so a damaged backup cannot be applied and is kept for the next start.
  static RegValue _storedReg(Object? raw) {
    if (raw is! Map) throw StateError('Резервная копия настроек прокси повреждена.');
    final present = raw['present'];
    if (present is! bool) throw StateError('Резервная копия настроек прокси повреждена.');
    if (!present) return const RegValue.absent();
    final type = raw['type'];
    final data = raw['data'];
    if (type is! String || data is! String) {
      throw StateError('Резервная копия настроек прокси повреждена.');
    }
    return RegValue(type, data);
  }

  Future<void> _rollback() async {
    try {
      await _restore();
    } catch (_) {
      // Keep the original enable() error.
    }
  }

  @override
  Future<void> disable() => _restore();
}

/// GNOME (and most GTK desktops) via gsettings.
class GnomeSystemProxy implements SystemProxy {
  GnomeSystemProxy({CommandRunner? run, PidAliveCheck? isPidAlive, int? currentPid})
    : _run = run ?? runCommand,
      _isPidAlive = isPidAlive ?? defaultIsPidAlive,
      _ownPid = currentPid ?? pid;

  static const _schema = 'org.gnome.system.proxy';
  static const _busy = 'Системный прокси уже используется другим экземпляром YotaVPN.';

  /// Private ranges stay off the proxy, including 172.16.0.0/12.
  static const ignoreHosts = "['localhost', '127.0.0.0/8', '::1', '10.0.0.0/8', '172.16.0.0/12', '192.168.0.0/16']";

  /// (schema, key) pairs we change, in restore order (mode last).
  static const _keys = <(String, String)>[
    ('$_schema.http', 'host'),
    ('$_schema.http', 'port'),
    ('$_schema.https', 'host'),
    ('$_schema.https', 'port'),
    ('$_schema.socks', 'host'),
    ('$_schema.socks', 'port'),
    (_schema, 'ignore-hosts'),
    (_schema, 'mode'),
  ];

  final CommandRunner _run;
  final PidAliveCheck _isPidAlive;
  final int _ownPid;
  Map<(String, String), String>? _snapshot;

  bool get hasSnapshot => _snapshot != null;

  Future<void> _set(String schema, String key, String value) async {
    final r = await _run('gsettings', ['set', schema, key, value]);
    if (r.exitCode != 0) throw ProcessException('gsettings', ['set', schema, key], r.stderr, r.exitCode);
  }

  Future<String> _get(String schema, String key) async {
    final r = await _run('gsettings', ['get', schema, key]);
    if (r.exitCode != 0) throw ProcessException('gsettings', ['get', schema, key], r.stderr, r.exitCode);
    // Output is a GVariant literal ("'manual'", "uint32 8080", "[...]"),
    // which gsettings set accepts back unchanged.
    final value = r.stdout.trim();
    if (value.isEmpty) throw StateError('GNOME не вернул значение параметра $schema.$key.');
    return value;
  }

  @override
  Future<void> enable(String host, int port) async {
    if (_snapshot == null) {
      if (await ProxySnapshotStorage.load('gnome') != null && !await recoverStale()) {
        throw StateError(_busy);
      }
      final snap = <(String, String), String>{};
      for (final k in _keys) {
        snap[k] = await _get(k.$1, k.$2);
      }
      await ProxySnapshotStorage.save('gnome', {
        for (final e in snap.entries) '${e.key.$1}|${e.key.$2}': e.value,
      }, ownerPid: _ownPid);
      _snapshot = snap;
    }
    try {
      for (final s in ['http', 'https', 'socks']) {
        await _set('$_schema.$s', 'host', host);
        await _set('$_schema.$s', 'port', '$port');
      }
      await _set(_schema, 'ignore-hosts', ignoreHosts);
      await _set(_schema, 'mode', 'manual');
    } catch (_) {
      await _rollback();
      rethrow;
    }
  }

  Future<void> _restore() async {
    final snap = _snapshot;
    if (snap == null) return;
    Object? firstError;
    for (final k in _keys) {
      final v = snap[k]!;
      try {
        final r = await _run('gsettings', ['set', k.$1, k.$2, v]);
        if (r.exitCode != 0) firstError ??= ProcessException('gsettings', ['set', k.$1, k.$2], r.stderr, r.exitCode);
      } catch (e) {
        firstError ??= e;
      }
    }
    // Keep the snapshot until everything was restored, so disable() can retry.
    if (firstError != null) throw firstError;
    await ProxySnapshotStorage.clear();
    _snapshot = null;
  }

  @override
  Future<bool> recoverStale() async {
    if (_snapshot != null) return false; // our own live snapshot
    final stored = await loadStaleSnapshot('gnome', ownPid: _ownPid, isAlive: _isPidAlive);
    if (stored == null) return false;
    // Validate every required GVariant before changing even one system key.
    // An empty string is printed as two quotes by gsettings, never a blank.
    final snap = <(String, String), String>{};
    for (final k in _keys) {
      final value = stored.values['${k.$1}|${k.$2}'];
      if (value is! String || value.trim().isEmpty) {
        throw StateError('Резервная копия настроек прокси повреждена.');
      }
      snap[k] = value;
    }
    _snapshot = snap;
    await _restore();
    return true;
  }

  Future<void> _rollback() async {
    try {
      await _restore();
    } catch (_) {}
  }

  @override
  Future<void> disable() => _restore();
}
