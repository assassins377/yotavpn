part of 'system_proxy.dart';

/// Plasma 5 and 6 share the Proxy Settings group in kioslaverc. Using KConfig
/// respects XDG_CONFIG_HOME, escaping, locks and administrator restrictions.
class KdeSystemProxy implements SystemProxy {
  KdeSystemProxy({CommandRunner? run, PidAliveCheck? isPidAlive, int? currentPid, bool preferPlasma5 = false})
    : _run = run ?? runCommand,
      _isPidAlive = isPidAlive ?? defaultIsPidAlive,
      _ownPid = currentPid ?? pid,
      _versions = preferPlasma5 ? const [5, 6] : const [6, 5];

  final CommandRunner _run;
  final PidAliveCheck _isPidAlive;
  final int _ownPid;
  final List<int> _versions;
  int? _version;
  Map<String, String?>? _snapshot;

  static const _group = ['--file', 'kioslaverc', '--group', 'Proxy Settings'];
  static const _bypass = 'localhost,127.0.0.1,::1,127.0.0.0/8,10.0.0.0/8,172.16.0.0/12,192.168.0.0/16';

  // KConfig stores the port after a space. HTTPS uses HTTP CONNECT on the
  // mixed listener. Set ProxyType last so the endpoints are ready first.
  static const _protocols = {'httpProxy': 'http', 'httpsProxy': 'http', 'socksProxy': 'socks'};
  static const _options = {'NoProxyFor': _bypass, 'ReversedException': 'false', 'ProxyType': '1'};

  Future<int> _findTools() async {
    for (final version in _versions) {
      try {
        final read = await _run('kreadconfig$version', ['--help']);
        final write = await _run('kwriteconfig$version', ['--help']);
        if (read.exitCode == 0 && write.exitCode == 0) return version;
      } on ProcessException catch (error) {
        if (error.errorCode != 2) rethrow;
      }
    }
    throw StateError('Для системного прокси KDE установите kreadconfig и kwriteconfig версии 5 или 6.');
  }

  Future<String?> _read(String key) async {
    // Missing keys must be deleted on restore. An explicit empty string is
    // different (it may override a system default).
    final missing = '__yotavpn_missing_${DateTime.now().microsecondsSinceEpoch}__';
    final result = await _run('kreadconfig$_version', [..._group, '--key', key, '--default', missing]);
    if (result.exitCode != 0) throw StateError('Не удалось прочитать настройку KDE «$key».');
    final value = result.stdout.replaceFirst(RegExp(r'\r?\n$'), '');
    return value == missing ? null : value;
  }

  Future<void> _write(String key, String? value) async {
    final args = [
      ..._group,
      '--key',
      key,
      if (value == null) '--delete' else ...['--', value],
    ];
    try {
      final result = await _run('kwriteconfig$_version', args);
      // Some KConfig versions report success on a failed sync.
      if (result.exitCode == 0 && await _read(key) == value) return;
    } on ProcessException {
      // ProcessException includes the arguments, which may contain a private URL.
    }
    throw StateError('Не удалось изменить настройку KDE «$key». Проверьте права на kioslaverc.');
  }

  Future<void> _notify() async {
    try {
      final result = await _run('dbus-send', const [
        '--session',
        '--type=signal',
        '/KIO/Scheduler',
        'org.kde.KIO.Scheduler.reparseSlaveConfiguration',
        'string:',
      ]);
      if (result.exitCode != 0) throw StateError('Не удалось уведомить KDE об изменении прокси через D-Bus.');
    } on ProcessException {
      throw StateError('Для обновления настроек прокси KDE нужна утилита dbus-send.');
    }
  }

  @override
  Future<void> enable(String host, int port) async {
    _version ??= await _findTools();
    final settings = {for (final entry in _protocols.entries) entry.key: '${entry.value}://$host $port', ..._options};
    if (_snapshot == null) {
      if (await ProxySnapshotStorage.load('kde') != null && !await recoverStale()) {
        throw StateError('Системный прокси KDE уже используется другим экземпляром YotaVPN.');
      }
      final original = {for (final key in settings.keys) key: await _read(key)};
      await ProxySnapshotStorage.save('kde', original, ownerPid: _ownPid);
      _snapshot = original;
    }
    try {
      for (final entry in settings.entries) {
        await _write(entry.key, entry.value);
      }
      await _notify();
    } catch (_) {
      try {
        await disable();
      } catch (_) {
        // Keep the original error and the backup for ProxyController's retry.
      }
      rethrow;
    }
  }

  @override
  Future<void> disable() async {
    final snapshot = _snapshot;
    if (snapshot == null) return;
    _version ??= await _findTools();
    Object? failure;
    for (final entry in snapshot.entries) {
      try {
        if (await _read(entry.key) != entry.value) await _write(entry.key, entry.value);
      } catch (error) {
        failure ??= error;
      }
    }
    await _notify();
    if (failure != null) throw failure;
    await ProxySnapshotStorage.clear('kde');
    _snapshot = null;
  }

  @override
  Future<bool> recoverStale() async {
    if (_snapshot != null) return false;
    final stored = await loadStaleSnapshot('kde', ownPid: _ownPid, isAlive: _isPidAlive);
    if (stored == null) return false;
    final original = <String, String?>{};
    for (final key in [..._protocols.keys, ..._options.keys]) {
      final value = stored.values[key];
      if (!stored.values.containsKey(key) || (value != null && value is! String)) {
        throw StateError('Резервная копия настроек прокси KDE повреждена.');
      }
      original[key] = value as String?;
    }
    _snapshot = original;
    await disable();
    return true;
  }
}
