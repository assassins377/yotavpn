import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';

import '../config/app_settings.dart';
import '../config/config_generator.dart';
import '../core/connection_controller.dart';
import '../core/core_diagnostics.dart';
import '../core/core_service.dart';
import '../core/masked_server_ip.dart';
import '../core/profile_check.dart';
import '../platform/proxy_controller.dart';
import '../platform/system_proxy.dart';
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
    Future<int> Function(CoreDiagnostics)? measureConnection,
  }) : _fetchSubscription = fetchSubscription ?? downloadSubscription,
       isAndroid = isAndroid ?? (!kIsWeb && Platform.isAndroid),
       store = store ?? ProfileStore(),
       systemProxy = systemProxy ?? SystemProxy.forPlatform() {
    _connection = ConnectionController(
      core: core,
      proxy: ProxyController(this.systemProxy, isAndroid: this.isAndroid, onLog: _onConnectionLog),
      isAndroid: this.isAndroid,
      diagnosticsEnabled: diagnosticsEnabled,
      ready: _ready,
      readConfiguration: () => (
        settings: settings,
        selected: selected,
        profiles: profiles,
        profilesLoadError: profilesLoadError,
        settingsLoadError: settingsLoadError,
      ),
      onChange: notifyListeners,
      onLog: _onConnectionLog,
      measureConnection: measureConnection,
    );
    _logSub = core.logs.listen(_onConnectionLog);
  }

  static const maxLogs = 1000;
  final CoreService core;
  final bool diagnosticsEnabled;
  late final ConnectionController _connection;
  CoreDiagnostics? get diagnostics => _connection.diagnostics;
  set diagnostics(CoreDiagnostics? value) => _connection.diagnostics = value;

  /// The most recent delay measured through the active profile.
  int? get connectionDelayMs => _connection.delayMs;

  /// Android: always TUN (no system proxy mode).
  final bool isAndroid;
  bool get isWindows => _connection.isWindows;
  bool get needsWindowsElevation => _connection.needsWindowsElevation;
  bool get restartingElevated => _connection.restartingElevated;

  Future<bool> restartAsAdministrator() => _connection.restartAsAdministrator();

  final ProfileStore store;
  final SystemProxy systemProxy;
  final List<CoreLogLine> logs = [];
  List<Profile> profiles = [];
  String? selectedId;
  AppSettings settings = const AppSettings();
  CoreStatus get status => _connection.status;
  String? get lastError => _connection.lastError;
  late final StreamSubscription<CoreLogLine> _logSub;

  Profile? get selected {
    for (final p in profiles) {
      if (p.id == selectedId) return p;
    }
    return profiles.isEmpty ? null : profiles.first;
  }

  bool get canCheckProfile =>
      !isLoadingProfiles &&
      !hasProfilesLoadError &&
      settingsLoadError == null &&
      !reconnecting &&
      !_connection.isBusy &&
      !isActive &&
      status != CoreStatus.stopping &&
      selected != null;

  Future<ProfileCheckResult> checkSelectedProfile() => _checkProfile(selected);

  Future<ProfileCheckResult> checkProfileById(String id) =>
      _checkProfile(profiles.where((profile) => profile.id == id).firstOrNull);

  Future<ProfileCheckResult> _checkProfile(Profile? profile) {
    if (!canCheckProfile || profile == null) throw StateError('Выберите профиль и отключите VPN.');
    return checkProfile(
      profile,
      settings,
      profiles: profiles,
      generator: ConfigGenerator(android: isAndroid, windows: isWindows),
    );
  }

  /// Settings the CURRENT connection was started with (null when not connected).
  /// Changing settings while connected does not alter the running connection,
  /// so the UI must show these, not [settings], until the next reconnect.
  AppSettings? get activeSettings => _connection.active?.settings;

  /// What the connection really uses: the active connection's settings while
  /// connecting/connected/stopping, otherwise the configured ones.
  AppSettings get effectiveSettings =>
      (isActive || status == CoreStatus.stopping) ? (activeSettings ?? settings) : settings;

  /// Connected with settings that differ from the configured ones.
  bool get settingsChangeRequiresReconnect {
    final a = activeSettings;
    return isActive && a != null && !a.sameConnectionAs(settings);
  }

  /// Connected, and reconnecting now would use a different profile
  /// configuration: another profile is selected, or the active one (or a
  /// profile in its detour chain) was edited or deleted.
  bool get profileChangeRequiresReconnect {
    final a = activeProfile;
    final cfg = _connection.active?.config;
    if (!isActive || a == null || cfg == null) return false;
    final sel = selected;
    if (sel == null || sel.id != a.id) return true;
    try {
      // With the settings the connection runs with: only profile changes count.
      return ConfigGenerator(
            android: isAndroid,
            windows: isWindows,
          ).generateJson(sel, activeSettings ?? settings, all: profiles) !=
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
  Profile? get activeProfile => _connection.active?.profile;

  bool get _showsActive => isActive || status == CoreStatus.stopping;

  /// The active profile, the profile being restored, or the current selection.
  Profile? get effectiveProfile => (_showsActive ? activeProfile : null) ?? _connection.recovering?.profile ?? selected;

  /// The detour profile of [p] as the connection uses it (snapshot while
  /// connected), or null.
  Profile? effectiveDetourOf(Profile p) {
    final id = p.detourId;
    if (id == null) return null;
    final all = (_showsActive ? _connection.active?.profiles : null) ?? _connection.recovering?.profiles ?? profiles;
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
    if (!profileChanged) return 'Новые настройки ($mode) применятся после ручного переподключения';
    final sel = selected;
    final active = activeProfile;
    final String what;
    if (sel != null && active != null && sel.id != active.id) {
      what = 'Выбран профиль «${maskServerInLabel(sel.name, sel.server)}»';
    } else if (sel == null) {
      what = 'Активный профиль удалён';
    } else {
      what = 'Профиль изменён';
    }
    if (settingsChanged) return '$what, новые настройки ($mode) — применятся после ручного переподключения';
    return '$what — применится после ручного переподключения';
  }

  bool get isActive => _connection.isActive;
  bool get reconnecting => _connection.recovering != null;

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
    await _connection.recoverStaleProxy();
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

  Future<void> _saveSelectedId(String? id) async {
    await store.saveSelectedId(id);
    selectedId = id;
  }

  Future<void> _saveProfiles(List<Profile> next, {required String? nextSelection}) async {
    await store.saveProfiles(next);
    profiles = next;
    _syncStoreWarning();
    try {
      if (nextSelection != selectedId) await _saveSelectedId(nextSelection);
    } on ProfileStorageException {
      throw const ProfileStorageException('Список профилей сохранён. Не удалось сохранить выбор сервера.');
    } finally {
      if (!_disposed) notifyListeners();
    }
  }

  /// Imports links / subscription text. Returns the parse result for UI feedback.
  /// Throws [ProfileStorageException] if the data could not be loaded or saved.
  Future<ParseResult> importText(String text) => _mutate(() async {
    _requireProfilesLoaded();
    final result = parseMany(text);
    if (result.profiles.isNotEmpty) {
      await _saveProfiles([...profiles, ...result.profiles], nextSelection: selectedId ?? result.profiles.first.id);
    }
    return result;
  });

  Future<void> deleteProfile(String id) => _mutate(() async {
    _requireProfilesLoaded();
    final next = profiles
        .where((p) => p.id != id)
        .map((p) => p.detourId == id ? p.copyWith(clearDetour: true) : p)
        .toList();
    await _saveProfiles(next, nextSelection: selectedId == id ? next.firstOrNull?.id : selectedId);
  });

  Future<void> setDetour(String id, String? detourId) => _mutate(() async {
    _requireProfilesLoaded();
    final next = profiles
        .map((p) => p.id == id ? p.copyWith(detourId: detourId, clearDetour: detourId == null) : p)
        .toList();
    await _saveProfiles(next, nextSelection: selectedId);
  });

  Future<void> select(String id) => _mutate(() async {
    _requireProfilesLoaded();
    await _saveSelectedId(id);
    if (!_disposed) notifyListeners();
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

  Future<void> _replaceProfilesFromSubscription(List<Profile> next) => _saveProfiles(
    next,
    nextSelection: next.any((profile) => profile.id == selectedId) ? selectedId : next.firstOrNull?.id,
  );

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
    final next = update(settings).normalizedFor(android: isAndroid);
    await store.saveSettings(next);
    final recoveryChanged = settings.autoReconnect != next.autoReconnect;
    settings = next;
    if (!_disposed) {
      if (recoveryChanged) _connection.autoReconnectChanged(next.autoReconnect);
      notifyListeners();
    }
  });

  Future<void> toggle() => _connection.toggle();
  Future<void> connect() => _connection.connect();
  Future<void> disconnect() => _connection.disconnect();
  Future<void> checkConnection() => _connection.checkConnection();
  Future<void> shutdown() => _connection.shutdown();

  void _onConnectionLog(CoreLogLine line) {
    if (_disposed) return;
    logs.add(line);
    if (logs.length > maxLogs) logs.removeRange(0, logs.length - maxLogs);
    notifyListeners();
  }

  void clearLogs() {
    logs.clear();
    notifyListeners();
  }

  @override
  void dispose() {
    _disposed = true;
    _connection.dispose();
    _subscriptionTimer?.cancel();
    unawaited(_logSub.cancel());
    super.dispose();
  }
}

/// Raised when a change is refused because the stored data could not be loaded
/// (saving would overwrite it).
class ProfilesUnavailableException extends ProfileStorageException {
  const ProfilesUnavailableException(super.message);
}
