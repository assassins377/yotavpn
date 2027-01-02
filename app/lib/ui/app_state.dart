import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';

import '../config/app_settings.dart';
import '../config/rule_set_store.dart';
import '../config/config_generator.dart';
import '../core/connection_controller.dart';
import '../core/core_diagnostics.dart';
import '../core/core_service.dart';
import '../core/performance_log.dart';
import '../core/profile_probe.dart';
import '../core/session_memory.dart';
import '../core/session_history.dart';
import '../core/runtime_monitor.dart';
import '../core/smart_select.dart';
import '../core/traffic_account.dart';
import '../core/work_log.dart';
import '../core/masked_server_ip.dart';
import '../core/profile_check.dart';
import '../platform/app_http_client.dart';
import '../platform/desktop_guard.dart';
import '../platform/linux_dns_check.dart';
import '../platform/proxy_controller.dart';
import '../platform/system_proxy.dart';
import '../profiles/link_parser.dart';
import '../profiles/profile.dart';
import '../profiles/profile_stats.dart';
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
    this.elapsedSinceMain,
    ProfileStore? store,
    SystemProxy? systemProxy,
    bool? isAndroid,
    this.diagnosticsEnabled = false,
    Future<SubscriptionDocument> Function(Uri)? fetchSubscription,
    Future<int> Function(CoreDiagnostics)? measureConnection,
    Future<int> Function(CoreDiagnostics diagnostics, String tag)? measureTag,
    Future<bool> Function()? hasInternet,
    DateTime Function()? clock,
    WorkLog? workLog,
    PrepareRuleSets? prepareRuleSets,
    this.readRuleSetTimes,
    ResolvectlRunner? resolvectlRunner,
  }) : _fetchSubscription = fetchSubscription ?? downloadSubscription,
       // ignore: prefer_initializing_formals
       _prepareRuleSets = prepareRuleSets,
       _hasInternet = hasInternet ?? lookupInternet,
       _clock = clock ?? DateTime.now,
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
      measureTag: measureTag,
      hasInternet: () => _hasInternet(),
      clock: _clock,
      readStats: () => _stats,
      onConnected: _rememberConnection,
      onMeasured: (sample) => unawaited(_applySamples([sample], confirmedSession: _verifySmartSession)),
      prepareRuleSets: _prepareRuleSets,
      resolvectlRunner: resolvectlRunner,
    );
    _probe = ProfileProbe(measure: _connection.measureBatch);
    bindAppLocalProxyPort(_appLocalProxyPort);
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
  final Future<bool> Function() _hasInternet;
  final DateTime Function() _clock;
  final PrepareRuleSets? _prepareRuleSets;
  final Future<Map<String, DateTime>> Function()? readRuleSetTimes;
  Map<String, DateTime> _ruleSetUpdatedAt = const {};
  String? _ruleSetWarning;
  bool _ruleSetsNeedReconnect = false;

  Map<String, DateTime> get ruleSetUpdatedAt => _ruleSetUpdatedAt;
  String? get ruleSetWarning => _ruleSetWarning;
  bool get ruleSetsNeedReconnect => _ruleSetsNeedReconnect;

  final _signals = _ConnectionSignals();
  late final LogsController _logs;
  final history = SessionHistory();
  final TrafficAccount _traffic = TrafficAccount();
  late final PerformanceLog? _performance;
  final Duration Function()? elapsedSinceMain;
  late final runtimeMonitor = RuntimeMonitor(
    elapsed: elapsedSinceMain,
    location: () => coreLocation(core),
    readCore: () => coreCounters(core),
    connection: () => (
      tun: effectiveSettings.mode == ConnectionMode.tun,
      delayMs: connectionDelayMs,
      down: _traffic.downloadRate,
      up: _traffic.uploadRate,
    ),
  );
  late final MutationGate _gate;
  late final ProfilesController _profiles;
  late final SettingsController _settings;
  late final SubscriptionsController _subscriptions;
  late final ConnectionController _connection;
  late final ProfileProbe _probe;
  final Map<String, ProfileStat> _stats = {};
  String? _statsSaveError;
  String? _smartExplanation;
  String? _plannedId;
  String? _checkNote;
  int _autoEpoch = 0;
  Future<void>? _autoConnect;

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

  /// Only suspend display notifications. The network watcher, reconnect
  /// policy, session totals and log writers must still see every event.
  void setWindowVisible(bool visible) {
    if (_disposed) return;
    _traffic.setWindowVisible(visible);
    _performance?.setWindowVisible(visible);
    _logs.setWindowVisible(visible);
    runtimeMonitor.setWindowVisible(visible);
  }

  void _onConnection() {
    if (_disposed) return;
    _signals.ping();
    final running = !_connection.coreHeldForProbe && _connection.status == CoreStatus.running
        ? _connection.diagnostics
        : null;
    final active = _connection.active;
    if (!_connection.coreHeldForProbe && _connection.status == CoreStatus.running && active != null) {
      history.begin(_clock(), active.profile.type, active.settings.mode == ConnectionMode.tun);
    } else {
      _finishSession();
    }
    _traffic.follow(running);
    runtimeMonitor.setStatus(status);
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

  bool get _verifySmartSession =>
      diagnosticsEnabled && activeSettings != null && activeSettings!.smartMode != SmartConnectMode.manual;

  bool get smartConnectionUnconfirmed =>
      status == CoreStatus.running && _verifySmartSession && connectionDelayMs == null;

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
  CoreStatus get status => _connection.coreHeldForProbe ? CoreStatus.stopped : _connection.status;
  String? get lastError => _connection.coreHeldForProbe ? null : _connection.lastError;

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

  /// Local mixed port while this app is connected in system proxy mode.
  /// TUN already carries the app's own traffic, and Android has no system proxy.
  int? _appLocalProxyPort() {
    if (isAndroid || status != CoreStatus.running) return null;
    final active = activeSettings;
    if (active == null || active.mode != ConnectionMode.systemProxy) return null;
    return active.proxyPort;
  }

  /// Non-fatal Linux warning: the system DNS may bypass the TUN.
  String? get linuxDnsWarning => _connection.linuxDnsWarning;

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
      return _connection.renderConfigJson(current, activeSettings ?? settings, profiles) != config;
    } catch (_) {
      return true;
    }
  }

  /// Connected with settings or a profile configuration that differ from the
  /// running connection: the change takes effect only after reconnecting.
  bool get reconnectNeeded =>
      settingsChangeRequiresReconnect || profileChangeRequiresReconnect || _ruleSetsNeedReconnect;

  final desktopGuard = DesktopGuard();
  GuardTarget? get guardTarget {
    if (isAndroid || status != CoreStatus.running || activeSettings?.mode != ConnectionMode.tun ||
        activeSettings?.smartMode != SmartConnectMode.manual) {
      return null;
    }
    return firstHop(activeProfile, effectiveDetourOf);
  }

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
    if (!settingsChanged && !profileChanged) {
      if (_ruleSetsNeedReconnect) {
        return 'Списки маршрутов обновлены — применятся после ручного переподключения';
      }
      return null;
    }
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

  bool get isActive => !_connection.coreHeldForProbe && _connection.isActive;
  bool get reconnecting => _connection.recovering != null;
  String? get failoverReason => _connection.failoverReason;
  bool get recoveryExhausted => _connection.recoveryExhausted;
  String? get smartExplanation {
    final active = _connection.active?.profile;
    if (active != null && _plannedId != null && active.id != _plannedId) {
      return 'Выбран резервный профиль «${active.name}».';
    }
    return _smartExplanation;
  }
  bool get checkingServers => _probe.running;
  int get checksDone => _probe.done;
  int get checksTotal => _probe.total;
  String? get statsSaveError => _statsSaveError;

  /// Why a full check cannot run, or the platform limit while it does.
  String? get checkLimitation {
    final parts = <String>[
      ?_checkNote,
      ?_probe.limitation,
      if (isAndroid && _probe.running)
        'Проверка серверов не создаёт второй туннель и не меняет маршруты приложений.',
    ];
    return parts.isEmpty ? null : parts.join(' ');
  }

  ProfileCheckState checkState(Profile profile) => effectiveCheckState(
    profile,
    _stats[profile.id],
    _clock(),
    checking: _probe.isChecking(profile.id),
    byId: profile.detourId == null ? const {} : _catalog,
  );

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
    final loading = load().then((_) {
      if (_disposed || elapsedSinceMain == null) return;
      runtimeMonitor.initialLoadFinished(
        failed: hasProfilesLoadError || subscriptionsLoadFailed || settingsLoadError != null,
      );
    });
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
    unawaited(history.load());
    _profiles.beginLoading();
    _profiles.publish();
    try {
      try {
        _profiles.useLoadedProfiles(await store.loadProfiles());
        _stats
          ..clear()
          ..addAll(await store.loadStats());
        if (_profiles.profilesLoadError == null) {
          _profiles.useLoadedProfiles(_displayProfiles(), statsApplied: true);
        }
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
        final readTimes = readRuleSetTimes;
        if (readTimes != null) {
          try {
            _ruleSetUpdatedAt = await readTimes();
          } catch (_) {
            _ruleSetUpdatedAt = const {};
          }
        }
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
  SubscriptionCounts? lastSubscriptionImport(String id) => _subscriptions.lastImportFor(id);
  Future<SubscriptionImport?> applyPendingSubscription(String id, SubscriptionImport preview) =>
      _subscriptions.applyPending(id, preview);
  void discardPendingSubscription(String id, SubscriptionImport preview) => _subscriptions.discardPending(id, preview);
  Future<void> deleteSubscription(String id) => _subscriptions.delete(id);
  Future<void> refreshDueSubscriptions() => _subscriptions.updateDue();

  Future<void> updateSettings(
    AppSettings Function(AppSettings current) update,
  ) => _settings.update(update);

  /// Downloads the enabled rule-sets again. Does not start or restart the tunnel.
  Future<String> refreshRuleSets() async {
    final prepare = _prepareRuleSets;
    if (prepare == null) return 'Загрузка списков на этой платформе недоступна.';
    try {
      final result = await prepare(settings, force: true);
      _connection.adoptRuleSets(result.files);
      _ruleSetUpdatedAt = result.updatedAt;
      _ruleSetWarning = result.warnings.isEmpty ? null : result.warnings.join(' ');
      _ruleSetsNeedReconnect = isActive;
      _signals.ping();
      if (_ruleSetWarning != null) return _ruleSetWarning!;
      return _ruleSetsNeedReconnect
          ? 'Списки обновлены. Переподключитесь, чтобы применить.'
          : 'Списки обновлены. Они применятся при следующем подключении.';
    } on RuleSetUnavailable catch (error) {
      _ruleSetWarning = error.message;
      _signals.ping();
      return error.message;
    }
  }

  Future<void> toggle() {
    if (settings.smartMode == SmartConnectMode.manual && !_probe.running) return _connection.toggle();
    if (reconnecting || isActive) return disconnect();
    final pending = _autoConnect;
    if (pending != null) return pending;
    return connect();
  }

  Future<void> connect() {
    if (settings.smartMode == SmartConnectMode.manual) {
      _plannedId = null;
      _smartExplanation = null;
      _connection.clearChain();
      if (!_probe.running) return _connection.connect();
      return _probe.cancel().then((_) => _connection.connect());
    }
    final pending = _autoConnect;
    if (pending != null) return pending;
    final run = _connectAuto();
    _autoConnect = run;
    return run.whenComplete(() {
      if (identical(_autoConnect, run)) _autoConnect = null;
    });
  }

  Future<void> disconnect() {
    _autoEpoch++;
    return _connection.disconnect();
  }

  Future<void> _connectAuto() async {
    final epoch = _autoEpoch;
    if (_probe.running) await _probe.cancel();
    if (epoch != _autoEpoch) return;
    final online = await _hasInternet();
    _connection.noteInternet(online);
    if (epoch != _autoEpoch) return;
    if (!online) {
      _smartExplanation = 'Нет подключения к интернету.';
      _connection.failIdle(_smartExplanation!);
      _signals.ping();
      return;
    }
    final plan = chooseSmartPlan(
      mode: settings.smartMode,
      profiles: profiles,
      stats: _stats,
      now: _clock(),
      subscriptionId: settings.smartSubscriptionId,
      group: settings.smartGroup,
      allowExperimental: settings.allowExperimentalCandidates,
    );
    _plannedId = plan.profile?.id;
    _smartExplanation = plan.explanation;
    _signals.ping();
    if (plan.profile == null) {
      _connection.failIdle(plan.explanation);
      return;
    }
    if (epoch != _autoEpoch) return;
    _connection.armSearch(
      mode: settings.smartMode,
      subscriptionId: settings.smartSubscriptionId,
      group: settings.smartGroup,
      chain: plan.chain,
    );
    await _connection.connect();
  }

  Future<void> checkProfiles(Iterable<Profile> requested) {
    final list = requested.toList();
    if (list.isEmpty) return Future<void>.value();
    _checkNote = diagnosticsEnabled ? null : 'Полная проверка недоступна: локальный Clash API выключен. Результаты не подменяются.';
    if (!diagnosticsEnabled) {
      _signals.ping();
      return Future<void>.value();
    }
    _probe.parallelism = settings.probeParallelism;
    return _probe.check(profiles: list, apply: _applySamples, onProgress: _signals.ping);
  }

  Future<void> checkServer(String id) => checkProfiles(profiles.where((profile) => profile.id == id));

  Future<void> checkGroup(String name) =>
      checkProfiles(profiles.where((profile) => profile.customGroup == name));

  Future<void> checkSubscription(String id) =>
      checkProfiles(profiles.where((profile) => profile.subscriptionId == id));

  Future<void> cancelChecks() => _probe.cancel();
  Future<void> networkChanged() => _connection.networkChanged();

  Future<void> checkConnection() => _connection.checkConnection();
  void _finishSession() {
    history.finish(_clock(), _traffic.measured ? _traffic.downloadTotal : null,
        _traffic.measured ? _traffic.uploadTotal : null);
  }

  Future<void> shutdown() async {
    final pending = _probe.cancel();
    await _connection.shutdown();
    _finishSession();
    await history.flushed;
    await pending;
  }

  Map<String, Profile> get _catalog => {for (final p in profiles) p.id: p};

  List<Profile> _displayProfiles() {
    if (_stats.isEmpty) return profiles;
    final byId = _catalog;
    return [for (final profile in profiles) applyStat(profile, _stats[profile.id], byId: byId)];
  }

  void _rememberConnection(Profile profile) {
    if (_disposed) return;
    if (_ruleSetsNeedReconnect) {
      _ruleSetsNeedReconnect = false;
      _signals.ping();
    }
    // A daemon can reach running with a dead remote peer. Only the first
    // successful health check of this session may raise its Smart Connect score.
    if (_verifySmartSession) return;
    final byId = _catalog;
    final live = byId[profile.id];
    final active = _connection.active;
    if (live == null || active == null) return;
    final stamp = connectionStamp(profile, byId: {for (final p in active.profiles) p.id: p});
    if (connectionStamp(live, byId: byId) != stamp) return;
    _stats[live.id] = recordConnection(live, _stats[live.id], _clock(), byId: byId);
    _showStats({live.id}, byId);
    unawaited(_persistStats());
  }

  Future<void> _applySamples(List<ProbeSample> samples, {bool confirmedSession = false}) async {
    if (_disposed || samples.isEmpty) return;
    final byId = _catalog;
    final changed = <String>{};
    for (final sample in samples) {
      final profile = byId[sample.id];
      if (profile == null || sample.outcome == ProfileCheckState.unchecked) continue;
      final next = nextStat(
        profile: profile,
        current: _stats[profile.id],
        outcome: sample.outcome,
        startedAt: sample.startedAt,
        finishedAt: _clock(),
        delayMs: sample.delayMs,
        stampAtStart: sample.stamp,
        confirmedSession: confirmedSession,
        byId: byId,
      );
      if (next == null || next == _stats[profile.id]) continue;
      _stats[profile.id] = next;
      changed.add(profile.id);
    }
    if (changed.isEmpty) return;
    _showStats(changed, byId);
    await _persistStats();
  }

  void _showStats(Set<String> changed, Map<String, Profile> byId) {
    _profiles.showMeasured(changed, (profile) => applyStat(profile, _stats[profile.id], byId: byId));
  }

  Future<void> _persistStats() async {
    try {
      await store.saveStats(_stats);
      if (_statsSaveError != null) {
        _statsSaveError = null;
        _signals.ping();
      }
    } catch (_) {
      _statsSaveError = 'Не удалось сохранить статистику проверок.';
      _logs.add(CoreLogLine('error', _statsSaveError!));
      _signals.ping();
    }
  }

  void clearLogs() => _logs.clear();

  @override
  void dispose() {
    _disposed = true;
    unbindAppLocalProxyPort(_appLocalProxyPort);
    desktopGuard.dispose();
    runtimeMonitor.dispose();
    _performance?.dispose();
    _finishSession();
    history.dispose();
    _traffic.dispose();
    unawaited(_probe.cancel());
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

/// Direct lookup used only to tell "no internet" from a dead server.
/// A successful answer is not proof that a VPN profile works.
Future<bool> lookupInternet() async {
  try {
    final records = await InternetAddress.lookup('dns.google').timeout(const Duration(seconds: 3));
    return records.any((record) => record.rawAddress.isNotEmpty);
  } catch (_) {
    return false;
  }
}
