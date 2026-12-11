import 'dart:ffi';
import 'dart:io';

/// Sets / clears the OS-wide HTTP(S)+SOCKS proxy for system-proxy mode.
///
/// Implementations remember the system settings that were in place before
/// [enable] and put them back on [disable], so a proxy the user (or their
/// company) had configured before is not lost.
abstract class SystemProxy {
  Future<void> enable(String host, int port);
  Future<void> disable();

  static SystemProxy forPlatform() {
    if (Platform.isWindows) return WindowsSystemProxy();
    if (Platform.isLinux) return GnomeSystemProxy();
    return NoopSystemProxy();
  }
}

class NoopSystemProxy implements SystemProxy {
  @override
  Future<void> enable(String host, int port) async {}
  @override
  Future<void> disable() async {}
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
  WindowsSystemProxy({CommandRunner? run, void Function()? notify})
    : _run = run ?? runCommand,
      _notify = notify ?? _winInetNotify;

  static const _key = r'HKCU\Software\Microsoft\Windows\CurrentVersion\Internet Settings';
  static const _optionSettingsChanged = 39;
  static const _optionRefresh = 37;
  static const _names = ['ProxyEnable', 'ProxyServer', 'ProxyOverride'];

  /// Local/LAN addresses never go through the proxy.
  static const bypass =
      'localhost;127.*;10.*;172.16.*;172.17.*;172.18.*;172.19.*;172.2*;172.30.*;172.31.*;192.168.*;<local>';

  final CommandRunner _run;
  final void Function() _notify;
  Map<String, RegValue>? _snapshot;

  /// True while our proxy is applied (a snapshot is held).
  bool get hasSnapshot => _snapshot != null;

  Future<void> _reg(List<String> args) async {
    final r = await _run('reg', ['add', _key, ...args, '/f']);
    if (r.exitCode != 0) throw ProcessException('reg', args, r.stderr, r.exitCode);
  }

  Future<RegValue> _query(String name) async {
    final r = await _run('reg', ['query', _key, '/v', name]);
    if (r.exitCode != 0) return const RegValue.absent();
    // "    ProxyEnable    REG_DWORD    0x1"
    final re = RegExp('^\\s*${RegExp.escape(name)}\\s+(REG_\\w+)\\s*(.*)\$', caseSensitive: false, multiLine: true);
    final m = re.firstMatch(r.stdout.replaceAll('\r\n', '\n'));
    if (m == null) return const RegValue.absent();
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
      final snap = <String, RegValue>{};
      for (final n in _names) {
        snap[n] = await _query(n);
      }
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
    _snapshot = null;
    if (firstError != null) throw firstError;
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

/// GNOME (and most GTK desktops) via gsettings. KDE: TODO (kwriteconfig).
class GnomeSystemProxy implements SystemProxy {
  GnomeSystemProxy({CommandRunner? run}) : _run = run ?? runCommand;

  static const _schema = 'org.gnome.system.proxy';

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
    return r.stdout.trim();
  }

  @override
  Future<void> enable(String host, int port) async {
    if (_snapshot == null) {
      final snap = <(String, String), String>{};
      for (final k in _keys) {
        snap[k] = await _get(k.$1, k.$2);
      }
      _snapshot = snap;
    }
    try {
      for (final s in ['http', 'https', 'socks']) {
        await _set('$_schema.$s', 'host', host);
        await _set('$_schema.$s', 'port', '$port');
      }
      await _set(_schema, 'ignore-hosts', "['localhost', '127.0.0.0/8', '::1', '192.168.0.0/16', '10.0.0.0/8']");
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
      final v = snap[k];
      if (v == null || v.isEmpty) continue;
      try {
        final r = await _run('gsettings', ['set', k.$1, k.$2, v]);
        if (r.exitCode != 0) firstError ??= ProcessException('gsettings', ['set', k.$1, k.$2], r.stderr, r.exitCode);
      } catch (e) {
        firstError ??= e;
      }
    }
    _snapshot = null;
    if (firstError != null) throw firstError;
  }

  Future<void> _rollback() async {
    try {
      await _restore();
    } catch (_) {}
  }

  @override
  Future<void> disable() => _restore();
}
