import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';

import '../config/app_settings.dart';
import '../config/config_generator.dart';
import '../core/core_diagnostics.dart';
import '../core/core_service.dart';
import '../platform/system_proxy.dart';
import '../platform/windows_tun.dart';
import '../profiles/link_parser.dart';
import '../profiles/profile.dart';
import '../profiles/profile_store.dart';
import '../profiles/subscription.dart';

class AppState extends ChangeNotifier {
  /// [isAndroid] defaults to the running platform; tests inject it to cover both.
  AppState({
    required this.core,
    ProfileStore? store,
    SystemProxy? systemProxy,
    bool? isAndroid,
    this.diagnosticsEnabled = false,
    Future<String> Function(Uri)? fetchSubscription,
  }) : _fetchSubscription = fetchSubscription ?? downloadSubscription,
       isAndroid = isAndroid ?? (!kIsWeb && Platform.isAndroid),
       store = store ?? ProfileStore(),
       systemProxy = systemProxy ?? SystemProxy.forPlatform() {
    _statusSub = core.status.listen((s) {
      status = s;
      // The core ended (stopped, crashed): no connection is active any more.
      if (s == CoreStatus.stopped || s == CoreStatus.error) _clearActive();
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
  final bool diagnosticsEnabled;
  CoreDiagnostics? diagnostics;

  /// Android: always TUN (no system proxy mode).
  final bool isAndroid;
  bool get isWindows => !isAndroid && Platform.isWindows;
  bool needsWindowsElevation = false;
  bool restartingElevated = false;

  Future<bool> restartAsAdministrator() async {
    if (!isWindows || !needsWindowsElevation || restartingElevated || isActive) return false;
    restartingElevated = true;
    notifyListeners();
    try {
      if (await launchElevated()) return true;
      lastError = 'Запуск с правами администратора отменён или недоступен.';
    } catch (_) {
      lastError = 'Не удалось запустить приложение с правами администратора.';
    }
    restartingElevated = false;
    notifyListeners();
    return false;
  }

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

  /// Settings the CURRENT connection was started with (null when not connected).
  /// Changing settings while connected does not alter the running connection,
  /// so the UI must show these, not [settings], until the next reconnect.
  AppSettings? get activeSettings => _activeSettings;
  AppSettings? _activeSettings;

  /// What the connection really uses: the active connection's settings while
  /// connecting/connected/stopping, otherwise the configured ones.
  AppSettings get effectiveSettings =>
      (isActive || status == CoreStatus.stopping) ? (_activeSettings ?? settings) : settings;

  /// Connected with settings that differ from the configured ones.
  bool get settingsChangeRequiresReconnect {
    final a = _activeSettings;
    return isActive && a != null && !a.sameConnectionAs(settings);
  }

  /// Connected, and reconnecting now would use a different profile
  /// configuration: another profile is selected, or the active one (or a
  /// profile in its detour chain) was edited or deleted.
  bool get profileChangeRequiresReconnect {
    final a = _activeProfile;
    final cfg = _activeConfig;
    if (!isActive || a == null || cfg == null) return false;
    final sel = selected;
    if (sel == null || sel.id != a.id) return true;
    try {
      // With the settings the connection runs with: only profile changes count.
      return ConfigGenerator(
            android: isAndroid,
            windows: isWindows,
          ).generateJson(sel, _activeSettings ?? settings, all: profiles) !=
          cfg;
    } catch (_) {
      return true; // e.g. a detour profile of the chain was deleted
    }
  }

  /// Connected with settings or a profile configuration that differ from the
  /// running connection: the change takes effect only after reconnecting.
  bool get reconnectNeeded => settingsChangeRequiresReconnect || profileChangeRequiresReconnect;

  /// Profile (and the full profile list, for its detour chain) the CURRENT
  /// connection was started with; null when not connected. Selecting, editing
  /// or deleting profiles while connected does not alter the running
  /// connection, so the UI must show this snapshot until the next reconnect.
  Profile? get activeProfile => _activeProfile;
  Profile? _activeProfile;
  List<Profile>? _activeProfiles;
  String? _activeConfig;

  void _clearActive() {
    diagnostics = null;
    _activeSettings = null;
    _activeProfile = null;
    _activeProfiles = null;
    _activeConfig = null;
  }

  bool get _showsActive => isActive || status == CoreStatus.stopping;

  /// The profile the connection really uses: the one it was started with while
  /// connecting/connected/stopping, otherwise the selected one.
  Profile? get effectiveProfile => _showsActive ? (_activeProfile ?? selected) : selected;

  /// The detour profile of [p] as the connection uses it (snapshot while
  /// connected), or null.
  Profile? effectiveDetourOf(Profile p) {
    final id = p.detourId;
    if (id == null) return null;
    final all = _showsActive && _activeProfile != null ? (_activeProfiles ?? profiles) : profiles;
    for (final o in all) {
      if (o.id == id) return o;
    }
    return null;
  }

  /// Text of the home-screen note shown while [reconnectNeeded]; null otherwise.
  String? get reconnectNote {
    final settingsChanged = settingsChangeRequiresReconnect;
    final profileChanged = profileChangeRequiresReconnect;
    if (!settingsChanged && !profileChanged) return null;
    final mode = settings.mode == ConnectionMode.tun ? 'TUN' : 'системный прокси';
    if (!profileChanged) return 'Новые настройки ($mode) применятся после переподключения';
    final sel = selected;
    final active = _activeProfile;
    final String what;
    if (sel != null && active != null && sel.id != active.id) {
      what = 'Выбран профиль «${sel.name}»';
    } else if (sel == null) {
      what = 'Активный профиль удалён';
    } else {
      what = 'Профиль изменён';
    }
    if (settingsChanged) return '$what, новые настройки ($mode) — применятся после переподключения';
    return '$what — применится после переподключения';
  }

  bool get isActive => status == CoreStatus.running || status == CoreStatus.starting;

  /// True from the start of [load] until it finished. Profile mutations wait
  /// for it, and the UI disables add/delete meanwhile, so a save can never run
  /// against a not-yet-loaded (empty) list and wipe stored profiles/secrets.
  bool isLoadingProfiles = false;

  /// Set when the stored profiles could not be loaded. While set, profile
  /// mutations are refused (they would overwrite the unreadable stored data
  /// and delete its secrets); [retryLoadProfiles] clears it on success.
  String? profilesLoadError;
  bool get hasProfilesLoadError => profilesLoadError != null;

  /// Same for the stored settings (updating them would replace unread values).
  String? settingsLoadError;

  /// Active secure-storage warnings: unread credentials from the last load
  /// (kept until a clean reload / the affected profiles are gone or re-saved)
  /// and, separately, a fallback to unencrypted credentials in the last save.
  String? get storageWarning => store.warning;

  /// Only the last save's fallback (credentials written unencrypted).
  String? get saveWarning => store.saveWarning;

  Future<void>? _loadFuture;
  Future<void>? _initFuture;
  Future<void>? _queue; // created lazily, in the caller's zone
  String? _loggedWarning;

  final Future<String> Function(Uri) _fetchSubscription;
  List<ProfileSubscription> subscriptions = [];
  bool subscriptionsLoadFailed = false;
  final updatingSubscriptions = <String>{};
  final subscriptionErrors = <String, String>{};
  Timer? _subscriptionTimer;
  bool _disposed = false;
  static const subscriptionRefreshInterval = Duration(hours: 24);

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
    await loading;
    unawaited(_updateDueSubscriptions());
  }

  /// Loads profiles, selection and settings. Never throws: failures are kept in
  /// [profilesLoadError] / [settingsLoadError] and block overwriting mutations.
  Future<void> load() {
    final f = _load();
    _loadFuture = f;
    return f;
  }

  Future<void> retryLoadProfiles() => load();

  Future<void> _load() async {
    isLoadingProfiles = true;
    notifyListeners();
    try {
      try {
        profiles = await store.loadProfiles();
        profilesLoadError = null;
      } catch (e) {
        profilesLoadError = '$e';
        logs.add(CoreLogLine('error', 'Не удалось загрузить профили: $e'));
      }
      _syncStoreWarning();
      try {
        subscriptions = await store.loadSubscriptions();
        subscriptionsLoadFailed = false;
      } catch (_) {
        subscriptionsLoadFailed = true;
        logs.add(CoreLogLine('error', 'Не удалось загрузить список подписок.'));
      }
      try {
        selectedId = await store.loadSelectedId();
        settings = (await store.loadSettings()).normalizedFor(android: isAndroid);
        settingsLoadError = null;
      } catch (e) {
        settingsLoadError = '$e';
        logs.add(CoreLogLine('error', 'Не удалось загрузить настройки: $e'));
      }
    } finally {
      isLoadingProfiles = false;
      _scheduleSubscriptionUpdates();
      if (!_disposed) notifyListeners();
    }
  }

  /// Waits for the latest load (starting the initial one if nobody did).
  Future<void> _ready() async {
    await (_initFuture ?? (_loadFuture ??= load()));
    // A retry may have replaced the load; mutations wait for the newest one.
    final latest = _loadFuture;
    if (latest != null) await latest;
  }

  void _requireProfilesLoaded() {
    final e = profilesLoadError;
    if (e != null) throw ProfilesUnavailableException('Профили не загружены, изменения отключены: $e');
  }

  /// Runs profile/settings mutations one after another, after the initial load.
  Future<T> _mutate<T>(Future<T> Function() action) {
    final run = (_queue ?? Future<void>.value()).then((_) async {
      await _ready();
      return action();
    });
    _queue = run.then((_) {}, onError: (Object _) {});
    return run;
  }

  void _syncStoreWarning() {
    final w = store.warning;
    if (w != null && w != _loggedWarning) logs.add(CoreLogLine('warn', w));
    _loggedWarning = w;
  }

  /// Imports links / subscription text. Returns the parse result for UI feedback.
  /// Throws [ProfilesUnavailableException] if stored profiles could not be loaded.
  Future<ParseResult> importText(String text) => _mutate(() async {
    _requireProfilesLoaded();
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
    _requireProfilesLoaded();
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
    _requireProfilesLoaded();
    profiles = profiles
        .map((p) => p.id == id ? p.copyWith(detourId: detourId, clearDetour: detourId == null) : p)
        .toList();
    await store.saveProfiles(profiles);
    _syncStoreWarning();
    notifyListeners();
  });

  Future<void> select(String id) => _mutate(() async {
    _requireProfilesLoaded();
    selectedId = id;
    await store.saveSelectedId(id);
    notifyListeners();
  });

  void _requireSubscriptionsLoaded() {
    _requireProfilesLoaded();
    if (subscriptionsLoadFailed) throw const SubscriptionException('Не удалось загрузить список подписок.');
  }

  Future<void> _saveSubscriptions(List<ProfileSubscription> items) async {
    await store.saveSubscriptions(items);
    subscriptions = items;
    _scheduleSubscriptionUpdates();
    if (!_disposed) notifyListeners();
  }

  Future<void> addSubscription(String text) async {
    final uri = subscriptionUri(text);
    final id = await _mutate(() async {
      _requireSubscriptionsLoaded();
      try {
        for (final existing in subscriptions) {
          if (await store.readSubscriptionUrl(existing.id) == uri.toString()) return existing.id;
        }
        final source = ProfileSubscription(id: Profile.newId(), host: uri.host);
        await store.writeSubscriptionUrl(source.id, uri.toString());
        try {
          await _saveSubscriptions([...subscriptions, source]);
        } catch (_) {
          try {
            await store.deleteSubscriptionUrl(source.id);
          } catch (_) {
            // The URL remains protected and has no subscription referencing it.
          }
          rethrow;
        }
        return source.id;
      } catch (_) {
        throw const SubscriptionException('Не удалось сохранить ссылку подписки.');
      }
    });
    await refreshSubscription(id);
  }

  Future<void> setSubscriptionAutoRefresh(String id, bool enabled) => _mutate(() async {
    _requireSubscriptionsLoaded();
    await _saveSubscriptions([
      for (final item in subscriptions) item.id == id ? item.copyWith(autoRefresh: enabled) : item,
    ]);
  });

  Future<void> _replaceProfilesFromSubscription(List<Profile> next) async {
    await store.saveProfiles(next);
    profiles = next;
    _syncStoreWarning();
    if (!profiles.any((profile) => profile.id == selectedId)) {
      selectedId = profiles.firstOrNull?.id;
      await store.saveSelectedId(selectedId);
    }
    if (!_disposed) notifyListeners();
  }

  Future<void> refreshSubscription(String id) async {
    await _ready();
    if (_disposed || !subscriptions.any((item) => item.id == id) || !updatingSubscriptions.add(id)) return;
    subscriptionErrors.remove(id);
    notifyListeners();
    try {
      _requireSubscriptionsLoaded();
      final url = await store.readSubscriptionUrl(id);
      if (url == null) throw const SubscriptionException('Ссылка подписки недоступна в защищённом хранилище.');
      final body = await _fetchSubscription(subscriptionUri(url));
      await _mutate(() async {
        if (_disposed || !subscriptions.any((item) => item.id == id)) return;
        _requireSubscriptionsLoaded();
        final next = replaceSubscriptionProfiles(id, profiles, body);
        await _replaceProfilesFromSubscription(next);
        final updated = DateTime.now();
        await _saveSubscriptions([
          for (final item in subscriptions) item.id == id ? item.copyWith(lastUpdated: updated) : item,
        ]);
      });
    } catch (error) {
      if (subscriptions.any((item) => item.id == id)) {
        subscriptionErrors[id] = error is SubscriptionException ? error.message : 'Не удалось обновить подписку.';
      }
    } finally {
      updatingSubscriptions.remove(id);
      if (!_disposed) notifyListeners();
    }
  }

  Future<void> deleteSubscription(String id) => _mutate(() async {
    _requireSubscriptionsLoaded();
    final remaining = profiles.where((profile) => profile.subscriptionId != id).toList();
    await _replaceProfilesFromSubscription(removeMissingDetours(remaining));
    await _saveSubscriptions(subscriptions.where((item) => item.id != id).toList());
    await store.deleteSubscriptionUrl(id);
    subscriptionErrors.remove(id);
  });

  void _scheduleSubscriptionUpdates() {
    if (_disposed || subscriptionsLoadFailed || !subscriptions.any((source) => source.autoRefresh)) {
      _subscriptionTimer?.cancel();
      _subscriptionTimer = null;
      return;
    }
    _subscriptionTimer ??= Timer.periodic(const Duration(minutes: 15), (_) {
      unawaited(_updateDueSubscriptions());
    });
  }

  Future<void> _updateDueSubscriptions() async {
    final cutoff = DateTime.now().subtract(subscriptionRefreshInterval);
    for (final item in subscriptions) {
      if (_disposed) return;
      if (item.autoRefresh && (item.lastUpdated?.isBefore(cutoff) ?? true)) {
        await refreshSubscription(item.id);
      }
    }
  }

  /// Applies [update] to the CURRENT settings once loading is done (inside the
  /// mutation queue), so callers that built their change before the load
  /// finished can never overwrite loaded values with stale defaults.
  Future<void> updateSettings(AppSettings Function(AppSettings current) update) => _mutate(() async {
    final e = settingsLoadError;
    if (e != null) throw ProfilesUnavailableException('Настройки не загружены, изменения отключены: $e');
    settings = update(settings).normalizedFor(android: isAndroid);
    await store.saveSettings(settings);
    notifyListeners();
  });

  /// Whether a connection started with [s] configures the OS system proxy
  /// (desktop system-proxy mode only).
  bool _usesSystemProxyFor(AppSettings s) =>
      s.mode == ConnectionMode.systemProxy && !isAndroid && !kIsWeb && (Platform.isWindows || Platform.isLinux);

  /// The settings the running connection was started with, or the configured
  /// ones when nothing is active.
  AppSettings get _connectionSettings => _activeSettings ?? settings;

  /// True when the system proxy was switched on by us and not yet restored.
  bool _systemProxyApplied = false;

  // --- connection lifecycle -------------------------------------------------
  // connect / disconnect / shutdown run strictly one after another. A
  // disconnect or shutdown requested while a connect is in flight cancels it
  // (generation counter) and then runs AFTER the connect settled, so the final
  // state is always "core stopped, system proxy restored".

  Future<void>? _lifecycle; // created lazily, in the caller's zone
  int _generation = 0;
  int _pendingConnects = 0;
  int _pendingDisconnects = 0;

  Future<T> _serialLifecycle<T>(Future<T> Function() action) {
    final run = (_lifecycle ?? Future<void>.value()).then((_) => action());
    _lifecycle = run.then((_) {}, onError: (Object _) {});
    return run;
  }

  /// Flips the intended state: connects when idle (or while a disconnect is
  /// queued), disconnects when active or while a connect is in flight.
  Future<void> toggle() {
    if (_pendingDisconnects > 0) return connect();
    return (isActive || _pendingConnects > 0) ? disconnect() : connect();
  }

  Future<void> connect() {
    final gen = _generation;
    _pendingConnects++;
    return _serialLifecycle(() async {
      try {
        await _connect(gen);
      } finally {
        _pendingConnects--;
      }
    });
  }

  Future<void> disconnect() {
    _generation++; // cancels a connect that is still in flight
    _pendingDisconnects++;
    return _serialLifecycle(() async {
      try {
        await _disconnect();
      } finally {
        _pendingDisconnects--;
      }
    });
  }

  bool _cancelled(int gen) => gen != _generation;

  Future<void> _connect(int gen) async {
    lastError = null;
    needsWindowsElevation = false;
    await _ready(); // the selected profile is only known after loading
    try {
      if (_cancelled(gen)) return;
      if (hasProfilesLoadError) throw ProfilesUnavailableException('Профили не загружены: $profilesLoadError');
      final p = selected;
      if (p == null) throw StateError('Сначала добавьте профиль');
      // Snapshot taken once: the config, the active settings AND the system
      // proxy decision after the core started all come from exactly these
      // settings. Changing the mode (or port) while the core is starting only
      // affects the NEXT connection (reconnectNeeded), never a mix of both.
      final started = settings.normalizedFor(android: isAndroid);
      if (isWindows && started.mode == ConnectionMode.tun && !isWindowsElevated()) {
        needsWindowsElevation = true;
        throw StateError('Для Windows TUN нужны права администратора.');
      }
      final all = List<Profile>.of(profiles);
      final json = ConfigGenerator(android: isAndroid, windows: isWindows).generateJson(p, started, all: all);
      _activeSettings = started;
      _activeProfile = p; // and exactly from this profile (detour chain resolved in [all])
      _activeProfiles = all;
      _activeConfig = json;
      var runtimeConfig = json;
      if (diagnosticsEnabled) {
        final session = CoreDiagnostics();
        diagnostics = session;
        final config = jsonDecode(json) as Map<String, dynamic>;
        final experimental = config['experimental'] as Map<String, dynamic>;
        experimental['clash_api'] = {'external_controller': CoreDiagnostics.controller, 'secret': session.secret};
        runtimeConfig = jsonEncode(config);
      }
      await core.start(runtimeConfig);
      if (_cancelled(gen)) return; // the pending disconnect stops the core
      if (_usesSystemProxyFor(started)) {
        try {
          await systemProxy.enable('127.0.0.1', started.proxyPort);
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
    } catch (e) {
      lastError = '$e';
      _clearActive(); // the connection attempt failed
    }
    notifyListeners();
  }

  Future<void> _disconnect() async {
    lastError = null;
    try {
      Object? stopError;
      if (status != CoreStatus.stopped) {
        try {
          await core.stop();
        } catch (e) {
          stopError = e;
        }
      }
      // Always try to restore the previous system proxy, even if stop failed.
      // Based on the connection's own settings (not the configured ones, which
      // may have been changed meanwhile); disable() is a no-op if nothing was applied.
      if (_systemProxyApplied || _usesSystemProxyFor(_connectionSettings)) {
        try {
          await systemProxy.disable();
          _systemProxyApplied = false;
        } catch (e) {
          stopError ??= e;
          logs.add(CoreLogLine('error', 'Не удалось восстановить системный прокси: $e'));
        }
      }
      _clearActive();
      if (stopError != null) throw stopError;
    } catch (e) {
      lastError = '$e';
    }
    notifyListeners();
  }

  void clearLogs() {
    logs.clear();
    notifyListeners();
  }

  /// Window-close path (desktop): cancels a connect in flight, waits for it to
  /// settle, restores the system proxy FIRST and then stops the core. Failures
  /// are logged; a failed proxy restore keeps its persisted snapshot so the
  /// next start retries it.
  Future<void> shutdown() {
    _generation++;
    return _serialLifecycle(() async {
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
    });
  }

  @override
  void dispose() {
    _disposed = true;
    _subscriptionTimer?.cancel();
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

/// Raised when a change is refused because the stored data could not be loaded
/// (saving would overwrite it).
class ProfilesUnavailableException implements Exception {
  ProfilesUnavailableException(this.message);
  final String message;
  @override
  String toString() => message;
}
