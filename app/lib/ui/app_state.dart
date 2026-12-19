import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';

import '../config/app_settings.dart';
import '../config/config_generator.dart';
import '../core/connection_controller.dart';
import '../core/core_diagnostics.dart';
import '../core/core_service.dart';
import '../core/performance_log.dart';
import '../core/session_memory.dart';
import '../core/traffic_account.dart';
import '../core/work_log.dart';
import '../core/masked_server_ip.dart';
import '../core/profile_check.dart';
import '../platform/proxy_controller.dart';
import '../platform/system_proxy.dart';
import '../profiles/link_parser.dart';
import '../profiles/profile.dart';
import '../profiles/profile_store.dart';
import '../profiles/subscription.dart';
import 'logs_controller.dart';
import 'mutation_gate.dart';
import 'profiles_controller.dart';
import 'settings_controller.dart';
import 'subscriptions_controller.dart';

export 'profiles_controller.dart' show ProfilesUnavailableException;

/// Facade over the profile, subscription, settings, connection and log slices.
///
/// Screens listen to the [Listenable] that matches the slice they draw.
/// [notifyListeners] still fires for every slice so existing listeners keep working.
class AppState extends ChangeNotifier {
  /// [isAndroid] defaults to the running platform; tests inject it to cover both.
  AppState({
    required this.core,
    ProfileStore? store,
    SystemProxy? systemProxy,
    bool? isAndroid,
    this.diagnosticsEnabled = false,
    Future<SubscriptionDocument> Function(Uri)? fetchSubscription,
    Future<int> Function(CoreDiagnostics)? measureConnection,
    WorkLog? workLog,
  }) : _fetchSubscription = fetchSubscription ?? downloadSubscription,
       _workLog = workLog,
       isAndroid = isAndroid ?? (!kIsWeb && Platform.isAndroid),
       store = store ?? ProfileStore(),
       systemProxy = systemProxy ?? SystemProxy.forPlatform() {
    _logs = LogsController(isDisposed: () => _disposed, workLog: workLog);
    _performance = workLog == null ? null : PerformanceLog(workLog);
    _gate = MutationGate(startLoad: load);
    _profiles = ProfilesController(
      store: this.store,
      gate: _gate,
      logs: _logs,
      isDisposed: () => _disposed,
    );
    _settings = SettingsController(
      store: this.store,
      gate: _gate,
      isAndroid: this.isAndroid,
      isDisposed: () => _disposed,
      onAutoReconnect: (enabled) => _connection.autoReconnectChanged(enabled),
    );
    _subscriptions = SubscriptionsController(
      store: this.store,
      gate: _gate,
      profiles: _profiles,
      logs: _logs,
      fetch: _fetchSubscription,
      isDisposed: () => _disposed,
    );
    _connection = ConnectionController(
      core: core,
      proxy: ProxyController(
        this.systemProxy,
        isAndroid: this.isAndroid,
        onLog: _logs.add,
      ),
      isAndroid: this.isAndroid,
      diagnosticsEnabled: diagnosticsEnabled,
      ready: _gate.ready,
      readConfiguration: () => (
        settings: _settings.settings,
        selected: _profiles.selected,
        profiles: _profiles.profiles,
        profilesLoadError: _profiles.profilesLoadError,
        settingsLoadError: _settings.settingsLoadError,
      ),
      onChange: _onConnection,
      onLog: _logs.add,
      session: SessionMemory(),
      measureConnection: measureConnection,
    );
    _logs.listenToCore(core.logs);
    _performance?.prime(CoreStatus.stopped);
    for (final slice in <Listenable>[
      _profiles,
      _settings,
      _subscriptions,
      _logs,
      _signals,
    ]) {
      slice.addListener(_relay);
    }
    homeListenable = Listenable.merge([_signals, _profiles, _settings]);
    profilesScreenListenable = Listenable.merge([_profiles, _signals]);
    settingsScreenListenable = Listenable.merge([
      _settings,
      _signals,
      _profiles,
    ]);
    diagnosticsListenable = Listenable.merge([_signals, _settings, _profiles]);
    subscriptionsListenable = Listenable.merge([_subscriptions, _profiles]);
    profilePickerListenable = Listenable.merge([_profiles, _signals]);
    comparisonListenable = Listenable.merge([_profiles, _signals, _settings]);
  }

  final CoreService core;
  final WorkLog? _workLog;
  final bool diagnosticsEnabled;
  final bool isAndroid;
  final ProfileStore store;
  final SystemProxy systemProxy;
  final Future<SubscriptionDocument> Function(Uri) _fetchSubscription;

  final _signals = _ConnectionSignals();
  late final LogsController _logs;
  final TrafficAccount _traffic = TrafficAccount();
  late final PerformanceLog? _performance;
  late final MutationGate _gate;
  late final ProfilesController _profiles;
  late final SettingsController _settings;
  late final SubscriptionsController _subscriptions;
  late final ConnectionController _connection;

  /// Home: connection, the selected profile, and the mode shown on the button.
  late final Listenable homeListenable;

  /// Profile list, selection, load errors, and the active-profile badge.
  late final Listenable profilesScreenListenable;

  /// Settings form, including the lock while a profile load or a VPN session runs.
  late final Listenable settingsScreenListenable;

  /// Settings, including the theme. Log lines and connection changes do not.
  Listenable get themeListenable => _settings;

  late final Listenable diagnosticsListenable;
  late final Listenable subscriptionsListenable;
  late final Listenable profilePickerListenable;
  late final Listenable comparisonListenable;

  /// Log buffer only.
  Listenable get logsListenable => _logs;

  /// Performance samples. Null when the process has no work log.
  Listenable? get performanceListenable => _performance;

  /// Session download and upload totals, shared by the home screen.
  TrafficAccount get traffic => _traffic;

  /// Path of `yotavpn.log`, or null when file logging is off.
  String? get workLogPath => _workLog?.workPath;

  /// Path of `yotavpn-perf.log`, or null when file logging is off.
  String? get performanceLogPath => _workLog?.performancePath;

  /// Short Russian snapshot of the latest performance sample.
  String get performanceSummary =>
      _performance?.summary ?? 'Журнал на диск не пишется';

  bool _disposed = false;

  void _relay() {
    if (!_disposed) notifyListeners();
  }

  void _onConnection() {
    if (_disposed) return;
    _signals.ping();
    final running = _connection.status == CoreStatus.running
        ? _connection.diagnostics
        : null;
    _traffic.follow(running);
    final performance = _performance;
    if (performance == null) return;
    performance.noteStatus(_connection.status);
    performance.noteDelay(_connection.delayMs);
    performance.followStream(running == null ? null : _traffic.samples);
  }

  CoreDiagnostics? get diagnostics => _connection.diagnostics;
  set diagnostics(CoreDiagnostics? value) => _connection.diagnostics = value;

  /// The most recent delay measured through the active profile.
  int? get connectionDelayMs => _connection.delayMs;

  bool get isWindows => _connection.isWindows;
  bool get needsWindowsElevation => _connection.needsWindowsElevation;
  bool get restartingElevated => _connection.restartingElevated;

  Future<bool> restartAsAdministrator() => _connection.restartAsAdministrator();

  List<CoreLogLine> get logs => _logs.logs;
  List<Profile> get profiles => _profiles.profiles;
  set profiles(List<Profile> value) => _profiles.profiles = value;
  String? get selectedId => _profiles.selectedId;
  set selectedId(String? value) => _profiles.selectedId = value;
  AppSettings get settings => _settings.settings;
  set settings(AppSettings value) => _settings.settings = value;
  CoreStatus get status => _connection.status;
  String? get lastError => _connection.lastError;

  Profile? get selected => _profiles.selected;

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
    if (!canCheckProfile || profile == null) {
      throw StateError('Выберите профиль и отключите VPN.');
    }
    return checkProfile(
      profile,
      settings,
      profiles: profiles,
      generator: ConfigGenerator(android: isAndroid, windows: isWindows),
    );
  }

  /// Settings the current connection was started with (null when not connected).
  AppSettings? get activeSettings => _connection.active?.settings;

  /// What the connection really uses: the active connection's settings while
  /// connecting/connected/stopping, otherwise the configured ones.
  AppSettings get effectiveSettings =>
      (isActive || status == CoreStatus.stopping)
      ? (activeSettings ?? settings)
      : settings;

  /// Connected with settings that differ from the configured ones.
  bool get settingsChangeRequiresReconnect {
    final active = activeSettings;
    return isActive && active != null && !active.sameConnectionAs(settings);
  }

  /// Connected, and reconnecting now would use a different profile configuration.
  bool get profileChangeRequiresReconnect {
    final active = activeProfile;
    final config = _connection.active?.config;
    if (!isActive || active == null || config == null) return false;
    final current = selected;
    if (current == null || current.id != active.id) return true;
    try {
      return ConfigGenerator(
            android: isAndroid,
            windows: isWindows,
          ).generateJson(current, activeSettings ?? settings, all: profiles) !=
          config;
    } catch (_) {
      return true;
    }
  }

  /// Connected with settings or a profile configuration that differ from the
  /// running connection: the change takes effect only after reconnecting.
  bool get reconnectNeeded =>
      settingsChangeRequiresReconnect || profileChangeRequiresReconnect;

  Profile? get activeProfile => _connection.active?.profile;

  bool get _showsActive => isActive || status == CoreStatus.stopping;

  /// The active profile, the profile being restored, or the current selection.
  Profile? get effectiveProfile =>
      (_showsActive ? activeProfile : null) ??
      _connection.recovering?.profile ??
      selected;

  /// The detour profile of [profile] as the connection uses it, or null.
  Profile? effectiveDetourOf(Profile profile) {
    final id = profile.detourId;
    if (id == null) return null;
    final all =
        (_showsActive ? _connection.active?.profiles : null) ??
        _connection.recovering?.profiles ??
        profiles;
    for (final other in all) {
      if (other.id == id) return other;
    }
    return null;
  }

  /// Text of the home-screen note shown while [reconnectNeeded]; null otherwise.
  String? get reconnectNote {
    final settingsChanged = settingsChangeRequiresReconnect;
    final profileChanged = profileChangeRequiresReconnect;
    if (!settingsChanged && !profileChanged) return null;
    final mode = settings.mode == ConnectionMode.tun
        ? 'TUN'
        : 'системный прокси';
    if (!profileChanged) {
      return 'Новые настройки ($mode) применятся после ручного переподключения';
    }
    final current = selected;
    final active = activeProfile;
    final String what;
    if (current != null && active != null && current.id != active.id) {
      what =
          'Выбран профиль «${maskServerInLabel(current.name, current.server)}»';
    } else if (current == null) {
      what = 'Активный профиль удалён';
    } else {
      what = 'Профиль изменён';
    }
    if (settingsChanged) {
      return '$what, новые настройки ($mode) — применятся после ручного переподключения';
    }
    return '$what — применится после ручного переподключения';
  }

  bool get isActive => _connection.isActive;
  bool get reconnecting => _connection.recovering != null;

  bool get isLoadingProfiles => _profiles.isLoadingProfiles;
  String? get profilesLoadError => _profiles.profilesLoadError;
  bool get hasProfilesLoadError => _profiles.hasProfilesLoadError;
  String? get settingsLoadError => _settings.settingsLoadError;
  String? get storageWarning => _profiles.storageWarning;
  String? get saveWarning => _profiles.saveWarning;

  List<ProfileSubscription> get subscriptions => _subscriptions.subscriptions;
  bool get subscriptionsLoadFailed => _subscriptions.subscriptionsLoadFailed;
  Set<String> get updatingSubscriptions => _subscriptions.updatingSubscriptions;
  Map<String, String> get subscriptionErrors =>
      _subscriptions.subscriptionErrors;

  /// Startup: loads profiles and settings, then either shows a tunnel the
  /// service still holds or restores a system proxy left by a dead window.
  /// Safe to call more than once.
  Future<void> init() => _gate.initFuture ??= _init();

  Future<void> _init() async {
    final loading = load();
    await _connection.adoptRunning(profilesReady: loading);
    unawaited(_subscriptions.updateDue());
  }

  /// Loads profiles, selection and settings. Never throws: failures are kept in
  /// [profilesLoadError] / [settingsLoadError] and block overwriting mutations.
  Future<void> load() {
    final future = _load();
    _gate.loadFuture = future;
    return future;
  }

  Future<void> retryLoadProfiles() => load();

  Future<void> _load() async {
    _profiles.beginLoading();
    _profiles.publish();
    try {
      try {
        _profiles.useLoadedProfiles(await store.loadProfiles());
      } catch (error) {
        _profiles.failProfiles(error);
        _logs.add(CoreLogLine('error', 'Не удалось загрузить профили: $error'));
      }
      _profiles.syncWarning();
      try {
        _subscriptions.useLoaded(await store.loadSubscriptions());
      } catch (_) {
        _subscriptions.failLoad();
        _logs.add(
          CoreLogLine('error', 'Не удалось загрузить список подписок.'),
        );
      }
      try {
        _profiles.useSelected(await store.loadSelectedId());
        _settings.useLoaded(
          (await store.loadSettings()).normalizedFor(android: isAndroid),
        );
      } catch (error) {
        _settings.failLoad(error);
        _logs.add(
          CoreLogLine('error', 'Не удалось загрузить настройки: $error'),
        );
      }
    } finally {
      _profiles.finishLoading();
      _subscriptions.schedule();
      _profiles.publish();
      _subscriptions.publish();
      _settings.publish();
    }
  }

  Future<ParseResult> importText(String text) => _profiles.importText(text);
  Future<void> deleteProfile(String id) => _profiles.deleteProfile(id);
  Future<void> deleteProfiles(Iterable<String> ids) => _profiles.deleteProfiles(ids);
  Future<void> copyProfile(String id) => _profiles.copyProfile(id);
  Future<void> updateProfile(
    String id, {
    String? name,
    String? customGroup,
    bool? favorite,
    int? delayMs,
    bool clearDelay = false,
    DateTime? checkedAt,
    bool clearCheckedAt = false,
    DateTime? connectedAt,
    bool clearConnectedAt = false,
    int? consecutiveErrors,
  }) => _profiles.updateProfile(
    id,
    name: name,
    customGroup: customGroup,
    favorite: favorite,
    delayMs: delayMs,
    clearDelay: clearDelay,
    checkedAt: checkedAt,
    clearCheckedAt: clearCheckedAt,
    connectedAt: connectedAt,
    clearConnectedAt: clearConnectedAt,
    consecutiveErrors: consecutiveErrors,
  );
  Future<void> setDetour(String id, String? detourId) =>
      _profiles.setDetour(id, detourId);
  Future<void> select(String id) => _profiles.select(id);

  Future<String> addSubscription(String text) => _subscriptions.add(text);
  Future<void> setSubscriptionAutoRefresh(String id, bool enabled) =>
      _subscriptions.setAutoRefresh(id, enabled);
  Future<void> setSubscriptionInterval(String id, SubscriptionInterval interval) =>
      _subscriptions.setRefreshInterval(id, interval);
  Future<SubscriptionImport?> refreshSubscription(String id) => _subscriptions.refresh(id);
  SubscriptionImport? pendingSubscription(String id) => _subscriptions.pendingFor(id);
  SubscriptionImport? lastSubscriptionImport(String id) => _subscriptions.lastImportFor(id);
  Future<void> applyPendingSubscription(String id) => _subscriptions.applyPending(id);
  void discardPendingSubscription(String id) => _subscriptions.discardPending(id);
  Future<void> deleteSubscription(String id) => _subscriptions.delete(id);
  Future<void> refreshDueSubscriptions() => _subscriptions.updateDue();

  Future<void> updateSettings(
    AppSettings Function(AppSettings current) update,
  ) => _settings.update(update);

  Future<void> toggle() => _connection.toggle();
  Future<void> connect() => _connection.connect();
  Future<void> disconnect() => _connection.disconnect();
  Future<void> checkConnection() => _connection.checkConnection();
  Future<void> shutdown() => _connection.shutdown();

  void clearLogs() => _logs.clear();

  @override
  void dispose() {
    _disposed = true;
    _performance?.dispose();
    _traffic.dispose();
    _connection.dispose();
    for (final slice in <ChangeNotifier>[
      _profiles,
      _settings,
      _subscriptions,
      _signals,
      _logs,
    ]) {
      slice.removeListener(_relay);
    }
    _subscriptions.dispose();
    _logs.dispose();
    _profiles.dispose();
    _settings.dispose();
    _signals.dispose();
    super.dispose();
  }
}

class _ConnectionSignals extends ChangeNotifier {
  void ping() => notifyListeners();
}
