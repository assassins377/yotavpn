import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';

import '../config/app_settings.dart';
import '../config/config_generator.dart';
import '../core/core_service.dart';
import '../platform/system_proxy.dart';
import '../profiles/link_parser.dart';
import '../profiles/profile.dart';
import '../profiles/profile_store.dart';

class AppState extends ChangeNotifier {
  AppState({required this.core, ProfileStore? store, SystemProxy? systemProxy})
    : store = store ?? ProfileStore(),
      systemProxy = systemProxy ?? SystemProxy.forPlatform() {
    _statusSub = core.status.listen((s) {
      status = s;
      notifyListeners();
    });
    _logSub = core.logs.listen((l) {
      logs.add(l);
      if (logs.length > maxLogs) logs.removeRange(0, logs.length - maxLogs);
      notifyListeners();
    });
  }

  static const maxLogs = 1000;
  final CoreService core;
  final ProfileStore store;
  final SystemProxy systemProxy;
  final List<CoreLogLine> logs = [];
  List<Profile> profiles = [];
  String? selectedId;
  AppSettings settings = const AppSettings();
  CoreStatus status = CoreStatus.stopped;
  String? lastError;
  late final StreamSubscription<CoreStatus> _statusSub;
  late final StreamSubscription<CoreLogLine> _logSub;

  Profile? get selected {
    for (final p in profiles) {
      if (p.id == selectedId) return p;
    }
    return profiles.isEmpty ? null : profiles.first;
  }

  bool get isActive => status == CoreStatus.running || status == CoreStatus.starting;

  /// True from the start of [load] until it finished. Profile mutations wait
  /// for it, and the UI disables add/delete meanwhile, so a save can never run
  /// against a not-yet-loaded (empty) list and wipe stored profiles/secrets.
  bool isLoadingProfiles = false;

  /// Non-null while the last load/save could not use secure storage (e.g.
  /// credentials were kept unencrypted or could not be read). Cleared when a
  /// later load/save completes without a fallback.
  String? storageWarning;

  Future<void>? _loadFuture;
  Future<void>? _initFuture;
  Future<void> _queue = Future.value();

  /// Startup: loads profiles/settings and restores system proxy settings left
  /// behind by an earlier unclean exit. Safe to call more than once.
  Future<void> init() => _initFuture ??= _init();

  Future<void> _init() async {
    final loading = load();
    try {
      if (await systemProxy.recoverStale()) {
        logs.add(
          CoreLogLine('warn', 'Восстановлены настройки системного прокси, оставшиеся после некорректного завершения'),
        );
        notifyListeners();
      }
    } catch (e) {
      logs.add(CoreLogLine('error', 'Не удалось восстановить системный прокси после некорректного завершения: $e'));
      notifyListeners();
    }
    try {
      await loading;
    } catch (e) {
      logs.add(CoreLogLine('error', 'Не удалось загрузить профили: $e'));
      notifyListeners();
    }
  }

  Future<void> load() {
    final f = _load();
    _loadFuture = f;
    return f;
  }

  Future<void> _load() async {
    isLoadingProfiles = true;
    notifyListeners();
    try {
      profiles = await store.loadProfiles();
      _syncStoreWarning();
      selectedId = await store.loadSelectedId();
      settings = await store.loadSettings();
    } finally {
      isLoadingProfiles = false;
      notifyListeners();
    }
  }

  /// Waits for the initial load (starting it if nobody did). Never throws:
  /// load errors are reported by [init].
  Future<void> _ready() async {
    try {
      await (_initFuture ?? _loadFuture ?? load());
    } catch (_) {}
  }

  /// Runs profile mutations one after another, after the initial load.
  Future<T> _mutate<T>(Future<T> Function() action) {
    final run = _queue.then((_) async {
      await _ready();
      return action();
    });
    _queue = run.then((_) {}, onError: (Object _) {});
    return run;
  }

  void _syncStoreWarning() {
    final w = store.warning;
    if (w != null && w != storageWarning) logs.add(CoreLogLine('warn', w));
    storageWarning = w;
  }

  /// Imports links / subscription text. Returns the parse result for UI feedback.
  Future<ParseResult> importText(String text) => _mutate(() async {
    final result = parseMany(text);
    if (result.profiles.isNotEmpty) {
      profiles = [...profiles, ...result.profiles];
      selectedId ??= result.profiles.first.id;
      await store.saveProfiles(profiles);
      _syncStoreWarning();
      await store.saveSelectedId(selectedId);
      notifyListeners();
    }
    return result;
  });

  Future<void> deleteProfile(String id) => _mutate(() async {
    profiles = profiles
        .where((p) => p.id != id)
        .map((p) => p.detourId == id ? p.copyWith(clearDetour: true) : p)
        .toList();
    if (selectedId == id) selectedId = profiles.isEmpty ? null : profiles.first.id;
    await store.saveProfiles(profiles);
    _syncStoreWarning();
    await store.saveSelectedId(selectedId);
    notifyListeners();
  });

  Future<void> setDetour(String id, String? detourId) => _mutate(() async {
    profiles = profiles
        .map((p) => p.id == id ? p.copyWith(detourId: detourId, clearDetour: detourId == null) : p)
        .toList();
    await store.saveProfiles(profiles);
    _syncStoreWarning();
    notifyListeners();
  });

  Future<void> select(String id) => _mutate(() async {
    selectedId = id;
    await store.saveSelectedId(id);
    notifyListeners();
  });

  Future<void> updateSettings(AppSettings s) => _mutate(() async {
    settings = s;
    await store.saveSettings(s);
    notifyListeners();
  });

  bool get _usesSystemProxy =>
      settings.mode == ConnectionMode.systemProxy && !kIsWeb && (Platform.isWindows || Platform.isLinux);

  /// True when the system proxy was switched on by us and not yet restored.
  bool _systemProxyApplied = false;

  Future<void> toggle() async {
    lastError = null;
    if (!isActive) await _ready(); // the selected profile is only known after loading
    try {
      if (isActive) {
        Object? stopError;
        try {
          await core.stop();
        } catch (e) {
          stopError = e;
        }
        // Always try to restore the previous system proxy, even if stop failed.
        if (_systemProxyApplied || _usesSystemProxy) {
          try {
            await systemProxy.disable();
            _systemProxyApplied = false;
          } catch (e) {
            stopError ??= e;
            logs.add(CoreLogLine('error', 'Не удалось восстановить системный прокси: $e'));
          }
        }
        if (stopError != null) throw stopError;
      } else {
        final p = selected;
        if (p == null) throw StateError('Сначала добавьте профиль');
        final json = ConfigGenerator(android: Platform.isAndroid).generateJson(p, settings, all: profiles);
        await core.start(json);
        if (_usesSystemProxy) {
          try {
            await systemProxy.enable('127.0.0.1', settings.proxyPort);
            _systemProxyApplied = true;
          } catch (e) {
            // The core is running but the proxy could not be applied: roll back.
            try {
              await systemProxy.disable();
            } catch (rollbackError) {
              logs.add(CoreLogLine('error', 'Откат системного прокси не удался: $rollbackError'));
            }
            _systemProxyApplied = false;
            try {
              await core.stop();
            } catch (stopError) {
              logs.add(CoreLogLine('error', 'Остановка ядра после ошибки прокси не удалась: $stopError'));
            }
            throw StateError('Не удалось включить системный прокси: $e');
          }
        }
      }
    } catch (e) {
      lastError = '$e';
    }
    notifyListeners();
  }

  void clearLogs() {
    logs.clear();
    notifyListeners();
  }

  /// Window-close path (desktop): restore the system proxy FIRST, then stop
  /// the core, awaiting both. Failures are logged; a failed proxy restore keeps
  /// its persisted snapshot so the next start retries it.
  Future<void> shutdown() async {
    if (_systemProxyApplied) {
      try {
        await systemProxy.disable();
        _systemProxyApplied = false;
      } catch (e) {
        logs.add(CoreLogLine('error', 'Не удалось восстановить системный прокси при выходе: $e'));
      }
    }
    if (isActive) {
      try {
        await core.stop();
      } catch (e) {
        logs.add(CoreLogLine('error', 'Не удалось остановить ядро при выходе: $e'));
      }
    }
  }

  @override
  void dispose() {
    // Last resort when the state is torn down without [shutdown] (the app is
    // normally closed through AppLifecycleListener.onExitRequested).
    if (_systemProxyApplied) {
      _systemProxyApplied = false;
      systemProxy.disable().catchError((Object _) {});
    }
    _statusSub.cancel();
    _logSub.cancel();
    super.dispose();
  }
}
