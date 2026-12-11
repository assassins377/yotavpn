import 'dart:ffi';
import 'dart:io';

/// Sets / clears the OS-wide HTTP(S)+SOCKS proxy for system-proxy mode.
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

typedef _SetOptC = Int32 Function(Pointer<Void>, Uint32, Pointer<Void>, Uint32);
typedef _SetOptD = int Function(Pointer<Void>, int, Pointer<Void>, int);

/// WinINet proxy via HKCU registry + InternetSetOptionW so running apps
/// pick the change up immediately. No admin rights needed.
class WindowsSystemProxy implements SystemProxy {
  static const _key = r'HKCU\Software\Microsoft\Windows\CurrentVersion\Internet Settings';
  static const _optionSettingsChanged = 39;
  static const _optionRefresh = 37;

  /// Local/LAN addresses never go through the proxy.
  static const bypass =
      'localhost;127.*;10.*;172.16.*;172.17.*;172.18.*;172.19.*;172.2*;172.30.*;172.31.*;192.168.*;<local>';

  Future<void> _reg(List<String> args) async {
    final r = await Process.run('reg', ['add', _key, ...args, '/f']);
    if (r.exitCode != 0) throw ProcessException('reg', args, '${r.stderr}', r.exitCode);
  }

  void _notify() {
    final lib = DynamicLibrary.open('wininet.dll');
    final setOption = lib.lookupFunction<_SetOptC, _SetOptD>('InternetSetOptionW');
    setOption(nullptr, _optionSettingsChanged, nullptr, 0);
    setOption(nullptr, _optionRefresh, nullptr, 0);
  }

  @override
  Future<void> enable(String host, int port) async {
    await _reg(['/v', 'ProxyServer', '/t', 'REG_SZ', '/d', '$host:$port']);
    await _reg(['/v', 'ProxyOverride', '/t', 'REG_SZ', '/d', bypass]);
    await _reg(['/v', 'ProxyEnable', '/t', 'REG_DWORD', '/d', '1']);
    _notify();
  }

  @override
  Future<void> disable() async {
    await _reg(['/v', 'ProxyEnable', '/t', 'REG_DWORD', '/d', '0']);
    _notify();
  }
}

/// GNOME (and most GTK desktops) via gsettings. KDE: TODO (kwriteconfig).
class GnomeSystemProxy implements SystemProxy {
  Future<void> _set(String schema, String key, String value) => Process.run('gsettings', ['set', schema, key, value]);

  @override
  Future<void> enable(String host, int port) async {
    for (final s in ['http', 'https', 'socks']) {
      await _set('org.gnome.system.proxy.$s', 'host', host);
      await _set('org.gnome.system.proxy.$s', 'port', '$port');
    }
    await _set(
      'org.gnome.system.proxy',
      'ignore-hosts',
      "['localhost', '127.0.0.0/8', '::1', '192.168.0.0/16', '10.0.0.0/8']",
    );
    await _set('org.gnome.system.proxy', 'mode', 'manual');
  }

  @override
  Future<void> disable() => _set('org.gnome.system.proxy', 'mode', 'none');
}
