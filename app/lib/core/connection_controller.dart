import 'dart:async';
import 'dart:convert';
import 'dart:io';

import '../config/app_settings.dart';
import '../config/config_generator.dart';
import '../config/rule_set_store.dart';
import '../platform/linux_dns_check.dart';
import '../platform/proxy_controller.dart';
import '../platform/windows_tun.dart';
import '../profiles/profile.dart';
import '../profiles/profile_stats.dart';
import 'connection_snapshot.dart';
import 'core_diagnostics.dart';
import 'core_service.dart';
import 'probe_config.dart';
import 'profile_probe.dart';
import 'recovery_controller.dart';
import 'session_memory.dart';
import 'smart_select.dart';

typedef ConnectionConfiguration = ({
  Profile? selected,
  List<Profile> profiles,
  AppSettings settings,
  String? profilesLoadError,
  String? settingsLoadError,
});

/// One automatic connect. The source is frozen here so a settings change
/// mid-search cannot widen the pool. Tried ids are not persisted.
class _AutoSearch {
  _AutoSearch({
    required this.mode,
    required this.subscriptionId,
    required this.group,
    required this.deadline,
  });

  final SmartConnectMode mode;
  final String? subscriptionId;
  final String? group;
  DateTime deadline;
  DateTime? pausedAt;
  final Set<String> tried = <String>{};
  int groups = 0;
  int attempts = 0;

  bool expired(DateTime now) => pausedAt == null && !now.isBefore(deadline);

  void pause(DateTime now) => pausedAt ??= now;

  /// Connected time does not spend the search budget. The wait after a drop does.
  void resume(DateTime now) {
    final paused = pausedAt;
    if (paused == null) return;
    deadline = deadline.add(now.difference(paused));
    pausedAt = null;
  }
}

const _searchLimitReason =
    'Лимит попыток или времени исчерпан. Соединение не переведено на прямое. '
    'Без включённого Kill Switch трафик вне VPN не защищён.';

/// Owns the active session and serializes manual operations and recovery.
class ConnectionController {
  ConnectionController({
    required this._core,
    required this._proxy,
    required this.isAndroid,
    required this._diagnosticsEnabled,
    required this._ready,
    required this._readConfiguration,
    required this._onChange,
    required this._onLog,
    this._session,
    Future<int> Function(CoreDiagnostics)? measureConnection,
    this._measureTag,
    Future<bool> Function()? hasInternet,
    DateTime Function()? clock,
    Map<String, ProfileStat> Function()? readStats,
    this._onConnected,
    void Function(ProbeSample)? onMeasured,
    bool? isWindows,
    bool Function()? isElevated,
    PrepareRuleSets? prepareRuleSets,
    this._resolvectlRunner,
  }) : _isWindowsOverride = isWindows,
       // ignore: prefer_initializing_formals
       _prepareRuleSets = prepareRuleSets,
       _isElevated = isElevated ?? isWindowsElevated,
       _hasInternet = hasInternet ?? (() async => true),
       _clock = clock ?? DateTime.now,
       _readStats = readStats ?? (() => const <String, ProfileStat>{}) {
    _recovery = RecoveryController(
      readState: _recoveryState,
      restore: _restoreConnection,
      onChange: _notify,
      readPolicy: _policy,
      measureConnection: measureConnection,
      clock: _clock,
      onMeasured: (session, delay, started) => onMeasured?.call(ProbeSample(
        id: session.profile.id,
        outcome: ProfileCheckState.available,
        startedAt: started,
        stamp: connectionStamp(session.profile, byId: {for (final p in session.profiles) p.id: p}),
        delayMs: delay,
      )),
    );
    _status = _core.currentStatus;
    _statusSub = _core.status.listen(_onCoreStatus);
  }

  final CoreService _core;
  final ProxyController _proxy;
  final bool _diagnosticsEnabled;
  final Future<void> Function() _ready;
  final ConnectionConfiguration Function() _readConfiguration;
  final void Function() _onChange;
  final void Function(CoreLogLine) _onLog;
  final SessionMemory? _session;
  final Future<int> Function(CoreDiagnostics diagnostics, String tag)? _measureTag;
  final Future<bool> Function() _hasInternet;
  final DateTime Function() _clock;
  final Map<String, ProfileStat> Function() _readStats;
  final void Function(Profile profile)? _onConnected;
  late final RecoveryController _recovery;
  late final StreamSubscription<CoreStatus> _statusSub;

  final bool isAndroid;
  final bool? _isWindowsOverride;
  final PrepareRuleSets? _prepareRuleSets;
  Map<String, String> _ruleSetFiles = const {};
  bool _localRuleSets = false;
  final bool Function() _isElevated;
  final ResolvectlRunner? _resolvectlRunner;
  int _linuxDnsCheck = 0;
  String? _linuxDnsWarning;

  /// Non-fatal warning after a Linux TUN start: the system DNS may bypass
  /// the tunnel. Null when the check passed or does not apply.
  String? get linuxDnsWarning => _linuxDnsWarning;
  bool get isWindows => _isWindowsOverride ?? (!isAndroid && Platform.isWindows);

  bool get _linuxTun => !isAndroid && !isWindows;

  /// The config a new start would use, including prepared rule-set files.
  Map<String, dynamic> renderConfig(Profile profile, AppSettings settings, List<Profile> profiles) =>
      ConfigGenerator(android: isAndroid, windows: isWindows, linux: _linuxTun).generate(
        profile,
        settings,
        all: profiles,
        ruleSetFiles: _ruleSetFiles,
        localRuleSets: _localRuleSets,
      );

  String renderConfigJson(Profile profile, AppSettings settings, List<Profile> profiles) =>
      const JsonEncoder.withIndent('  ').convert(renderConfig(profile, settings, profiles));

  void adoptRuleSets(Map<String, String> files) {
    _ruleSetFiles = Map.unmodifiable(files);
    _localRuleSets = true;
  }
  bool _needsWindowsElevation = false;
  bool get needsWindowsElevation => _needsWindowsElevation;
  bool _restartingElevated = false;
  bool get restartingElevated => _restartingElevated;

  CoreStatus _status = CoreStatus.stopped;
  CoreStatus get status => _status;
  bool get isActive => _status == CoreStatus.running || _status == CoreStatus.starting;
  String? _lastError;
  String? get lastError => _lastError;
  String? _diagnosticsSecret;
  CoreDiagnostics? diagnostics;
  int? get delayMs => _recovery.delayMs;
  ConnectionSnapshot? _active;
  int? _awaitingRunning;
  ConnectionSnapshot? get active => _active;
  ConnectionSnapshot? get recovering => _recovery.snapshot;
  String? get failoverReason => _recovery.reason;
  bool get recoveryExhausted => _recovery.exhausted;

  /// True while a headless check owns the single core. That is not a VPN session.
  bool _held = false;
  bool get coreHeldForProbe => _held;
  bool _internet = true;
  List<Profile>? _chain;
  _AutoSearch? _search;

  void noteInternet(bool online) => _internet = online;

  /// Starts one search. [chain] is the first window. Later windows use the same source.
  void armSearch({
    required SmartConnectMode mode,
    required String? subscriptionId,
    required String? group,
    required List<Profile> chain,
  }) {
    final started = _clock();
    _search = _AutoSearch(
      mode: mode,
      subscriptionId: subscriptionId,
      group: group,
      deadline: started.add(smartSearchBudget),
    );
    _rememberWindow(chain);
  }

  void _rememberWindow(List<Profile> chain) {
    final search = _search;
    if (search != null) {
      search.groups++;
      for (final profile in chain) {
        search.tried.add(profile.id);
      }
    }
    _chain = List<Profile>.unmodifiable(chain);
  }

  void clearChain() {
    _chain = null;
    _search = null;
  }

  RecoveryPolicy _policy() {
    final settings = _readConfiguration().settings;
    return RecoveryPolicy(
      manual: settings.smartMode == SmartConnectMode.manual,
      internet: _internet,
      fallback: (failed) => _chooseCandidate(failed.settings, after: failed.profile.id),
    );
  }

  /// Validate a candidate against one current catalog, including its hops.
  /// Invalid configurations spend a window slot, but never start the core.
  ConnectionSnapshot? _chooseCandidate(AppSettings settings, {String? after}) {
    final search = _search;
    final first = _chain;
    if (search == null || first == null) return null;
    List<Profile> chain = first;
    var index = 0;
    if (after != null) {
      index = chain.indexWhere((candidate) => candidate.id == after) + 1;
      if (index == 0) return null;
    }
    final current = _readConfiguration();
    final profiles = List<Profile>.unmodifiable(current.profiles);
    final byId = {for (final profile in profiles) profile.id: profile};
    final allowExperimental = current.settings.allowExperimentalCandidates;
    search.resume(_clock());
    while (search.attempts < smartAttemptLimit && !search.expired(_clock())) {
      if (index == chain.length) {
        if (search.groups >= smartGroupLimit) return null;
        final plan = chooseSmartPlan(
          mode: search.mode,
          profiles: profiles,
          stats: _readStats(),
          now: _clock(),
          subscriptionId: search.subscriptionId,
          group: search.group,
          exclude: search.tried,
          allowExperimental: allowExperimental,
        );
        if (plan.chain.isEmpty) return null;
        chain = plan.chain;
        _rememberWindow(chain);
        index = 0;
      }
      final live = byId[chain[index++].id];
      if (live == null || (!allowExperimental && live.experimentalTransport)) continue;
      if (!inSmartSource(live, search.mode, search.subscriptionId, search.group)) continue;
      try {
        final config = renderConfigJson(live, settings, profiles);
        return (profile: live, settings: settings, profiles: profiles, config: config);
      } on ConfigException {
        continue;
      }
    }
    return null;
  }

  Future<void>? _lifecycle;
  int _generation = 0;
  bool? _requestedConnected;
  bool _closing = false;
  bool _disposed = false;

  bool get isBusy => _lifecycle != null;
  bool get _closed => _closing || _disposed;
  bool get _mayRecover {
    final configuration = _readConfiguration();
    return !_closed && configuration.settings.autoReconnect && configuration.settingsLoadError == null;
  }

  RecoveryState _recoveryState() => (
    active: _active,
    diagnostics: diagnostics,
    status: _core.currentStatus,
    idle: !_closed && !isBusy,
    enabled: _mayRecover,
  );

  void _onCoreStatus(CoreStatus next) {
    final previous = _status;
    _status = next;
    if (next == CoreStatus.error && _lastError == null && !_held) {
      final detail = _core.recentError;
      _lastError = detail == null || detail.isEmpty ? 'Не удалось подключить VPN.' : detail;
    }
    if (next == CoreStatus.stopped || next == CoreStatus.error) {
      _search?.resume(_clock());
      final lost = _active;
      _clearActive();
      if (!isBusy && _mayRecover) {
        if (lost != null && previous == CoreStatus.running) {
          // Android publishes stopped when the OS or notification stops VPN.
          if (isAndroid && next == CoreStatus.stopped) {
            _recovery.reset();
          } else {
            _recovery.begin(lost, confirmed: true);
          }
        } else if (recovering != null) {
          _recovery.coreStopped();
        }
      }
      _restoreProxyIfOffline();
    }
    if (next == CoreStatus.running) {
      _attachDiagnostics();
      _confirmRunning();
      _recovery.watch();
    }
    _notify();
  }

  void _clearActive() {
    _awaitingRunning = null;
    _recovery.clearProbe();
    _diagnosticsSecret = null;
    diagnostics = null;
    _active = null;
    _linuxDnsCheck++;
    _linuxDnsWarning = null;
  }

  void autoReconnectChanged(bool enabled) {
    if (!enabled) {
      _recovery.reset();
      _restoreProxyIfOffline();
    }
    _recovery.watch();
  }

  // A scheduled retry already restores via _stop. If none will run, don't
  // leave desktop applications pointing at a dead loopback listener.
  void _restoreProxyIfOffline() {
    if (_closed || !_proxy.applied || _requestedConnected == false || recovering != null) return;
    if (_core.currentStatus != CoreStatus.error && _core.currentStatus != CoreStatus.stopped) return;
    unawaited(_serialize(() async {
      if (_active != null || isActive || recovering != null || !_proxy.applied) return;
      try {
        await _proxy.restore();
      } catch (error) {
        _onLog(CoreLogLine('error', 'Не удалось восстановить системный прокси после остановки ядра: $error'));
      }
    }));
  }

  Future<void> networkChanged() {
    final active = _active;
    if (!_closed && active != null && _core.currentStatus == CoreStatus.running) {
      _scheduleLinuxDnsCheck(active.settings);
    }
    return _recovery.networkChanged();
  }

  Future<void> checkConnection() async {
    // A direct lookup while the tunnel is up can leave the VPN. Refresh the
    // cache only when nothing is connected. Health of a live tunnel stays on
    // the in-tunnel Clash calls.
    if (!_policy().manual && !isActive && recovering == null) _internet = await _hasInternet();
    await _recovery.checkConnection();
  }

  /// A connect that should not start and should not mark a server as failed.
  void failIdle(String message) {
    _search = null;
    _chain = null;
    _lastError = message;
    _recovery.reset();
    _notify();
  }

  Future<void> recoverStaleProxy() => _proxy.recoverStale();

  /// Startup: if the daemon still holds a tunnel, show it as connected and put
  /// the system proxy back. Otherwise restore a proxy left by a dead window.
  ///
  /// [profilesReady] is the in-flight profile load. A stopped daemon does not
  /// wait for it before restoring the proxy. [ready] is not used here: during
  /// startup that future includes this call and would deadlock.
  Future<void> adoptRunning({Future<void>? profilesReady}) async {
    if (_closed || _active != null) return;
    final observed = await _core.observe();
    if (_closed || _active != null) return;
    if (observed != CoreStatus.running && observed != CoreStatus.starting) {
      if (observed == CoreStatus.stopped) await _session?.clear();
      await recoverStaleProxy();
      await profilesReady;
      return;
    }
    await profilesReady;
    if (_closed || _active != null) return;
    final stored = await _session?.load();
    if (_closed || _active != null) return;
    // The daemon may have stopped while profiles or session data were loading.
    final actual = _core.currentStatus;
    if (actual != CoreStatus.running && actual != CoreStatus.starting) {
      if (actual == CoreStatus.stopped) await _session?.clear();
      await recoverStaleProxy();
      return;
    }
    final current = _readConfiguration();
    final settings = (stored?.settings ?? current.settings).normalizedFor(android: isAndroid);
    final profile = stored == null
        ? current.selected
        : current.profiles.where((item) => item.id == stored.profileId).firstOrNull ?? current.selected;
    if (profile != null) {
      final profiles = List<Profile>.unmodifiable(current.profiles);
      final config = renderConfigJson(profile, settings, profiles);
      _active = (profile: profile, settings: settings, profiles: profiles, config: config);
      if (_diagnosticsEnabled) _diagnosticsSecret = stored?.diagnosticsSecret;
      _attachDiagnostics();
      _recovery.watch();
    }
    try {
      await _proxy.apply(settings);
      _restoreProxyIfOffline();
    } catch (error) {
      _onLog(CoreLogLine('error', 'Не удалось снова включить системный прокси для работающего туннеля: $error'));
    }
    if (_closed || !isActive) return;
    await _remember();
    _onLog(CoreLogLine('info', 'Служба уже держит туннель. Окно показывает это подключение.'));
    _scheduleLinuxDnsCheck(settings);
    _notify();
  }

  Future<bool> restartAsAdministrator() async {
    if (_closed || !isWindows || !_needsWindowsElevation || _restartingElevated || isActive) return false;
    _restartingElevated = true;
    _notify();
    try {
      if (await launchElevated()) return true;
      _lastError = 'Запуск с правами администратора отменён или недоступен.';
    } catch (_) {
      _lastError = 'Не удалось запустить приложение с правами администратора.';
    }
    _restartingElevated = false;
    _notify();
    return false;
  }

  Future<void> toggle() {
    final connected = _requestedConnected ?? (recovering != null || isActive);
    return connected ? disconnect() : connect();
  }

  Future<void> connect() {
    if (_closed) return Future<void>.value();
    if (_requestedConnected == true) return _lifecycle!;
    _requestedConnected = true;
    if (recovering != null) _generation++;
    _recovery.reset();
    return _queueConnect(_generation);
  }

  Future<void> disconnect() {
    if (_closed) return Future<void>.value();
    if (_requestedConnected == false) return _lifecycle!;
    _requestedConnected = false;
    _generation++; // Cancel starts that have not applied their proxy yet.
    _search = null;
    _chain = null;
    _recovery.reset();
    return _serialize(_stop);
  }

  Future<void> _restoreConnection(ConnectionSnapshot snapshot) {
    if (!_mayRecover || recovering != snapshot) return Future<void>.value();
    return _queueConnect(_generation, restoring: snapshot);
  }

  Future<void> _queueConnect(int generation, {ConnectionSnapshot? restoring}) => _serialize(() async {
    try {
      if (_cancelled(generation)) return;
      if (restoring != null && !await _prepareRecovery(generation, restoring)) return;
      await _start(generation, restoring: restoring);
    } on TimeoutException {
      _lastError = 'Ядро не завершило предыдущее подключение.';
    }
  });

  Future<bool> _prepareRecovery(int generation, ConnectionSnapshot snapshot) async {
    if (recovering != snapshot || !_mayRecover) return false;
    await _stop();
    if (_core.currentStatus == CoreStatus.stopping) {
      await _core.status
          .firstWhere((status) => status == CoreStatus.stopped || status == CoreStatus.error)
          .timeout(const Duration(seconds: 10));
    }
    if (_cancelled(generation) || recovering != snapshot || !_mayRecover || _lastError != null) return false;
    // A removed profile should never be started again automatically.
    if (!_readConfiguration().profiles.any((profile) => profile.id == snapshot.profile.id)) {
      _recovery.reset();
      return false;
    }
    return true;
  }

  Future<void> _serialize(Future<void> Function() action) {
    late final Future<void> run;
    run = (_lifecycle ?? Future<void>.value())
        .then<void>((_) => action(), onError: (Object _) => action())
        .whenComplete(() {
          if (!identical(_lifecycle, run)) return;
          _lifecycle = null;
          _requestedConnected = null;
          _recovery.watch();
          _recovery.scheduleRetry();
          _notify();
        });
    _lifecycle = run;
    return run;
  }

  bool _cancelled(int generation) => _closed || generation != _generation;

  Future<void> _start(int generation, {ConnectionSnapshot? restoring}) async {
    _lastError = null;
    _needsWindowsElevation = false;
    try {
      await _ready();
      if (_cancelled(generation) || (restoring != null && recovering != restoring)) return;
      final current = _readConfiguration();
      if (current.profilesLoadError case final error?) {
        _lastError = 'Профили не загружены: $error';
        _recovery.reset();
        _clearActive();
        return;
      }
      final manual = _policy().manual;
      final search = _search;
      if (search != null && !manual) {
        final now = _clock();
        search.resume(now);
        if (search.attempts >= smartAttemptLimit || search.expired(now)) {
          _search = null;
          _recovery.giveUp(_searchLimitReason);
          return;
        }
      }
      if (restoring != null && !manual) {
        // The core is stopped here. A lookup started before Wi-Fi returned
        // must not force a 15-second wait. Bound the extra check to one.
        final epoch = _recovery.networkEpoch;
        var online = await _hasInternet();
        if (_cancelled(generation) || recovering != restoring || !_mayRecover) return;
        if (!online && epoch != _recovery.networkEpoch && !isActive) {
          online = await _hasInternet();
          if (_cancelled(generation) || recovering != restoring || !_mayRecover) return;
        }
        _internet = online;
        if (!_internet) {
          _recovery.noteOffline();
          return;
        }
      }
      final profile = restoring?.profile ?? _profileForConnect(current);
      if (profile == null) throw StateError('Сначала добавьте профиль');
      final settings = restoring?.settings ?? current.settings.normalizedFor(android: isAndroid);
      final profiles = restoring?.profiles ?? List<Profile>.unmodifiable(current.profiles);
      if (restoring == null) {
        final prepare = _prepareRuleSets;
        if (prepare != null && settings.needsPreparedRuleSets) {
          try {
            final prepared = await prepare(settings, force: false);
            _ruleSetFiles = Map.unmodifiable(prepared.files);
            _localRuleSets = true;
          } on RuleSetUnavailable catch (error) {
            _lastError = error.message;
            _search = null;
            _recovery.reset();
            return;
          }
        }
      }
      if (_cancelled(generation)) return;
      if (isWindows && _core.elevatesWindowsTun && settings.mode == ConnectionMode.tun && !_isElevated()) {
        _needsWindowsElevation = true;
        throw StateError('Для Windows TUN нужны права администратора.');
      }
      final ConnectionSnapshot snapshot;
      if (restoring != null) {
        snapshot = restoring;
      } else if (!manual && search != null) {
        final candidate = _chooseCandidate(settings);
        if (candidate == null) {
          failIdle(
            search.expired(_clock())
                ? _searchLimitReason
                : 'В пределах поиска нет профиля с рабочей конфигурацией. Проверьте цепочки серверов.',
          );
          return;
        }
        snapshot = candidate;
      } else {
        try {
          final config = renderConfigJson(profile, settings, profiles);
          snapshot = (profile: profile, settings: settings, profiles: profiles, config: config);
        } on ConfigException catch (error) {
          failIdle(error.message);
          return;
        }
      }
      if (search != null && !manual) search.attempts++;
      _active = snapshot;
      _recovery.clearProbe();
      final runtimeConfig = _withDiagnostics(snapshot.config);
      if (restoring == null) {
        await _core.start(runtimeConfig);
      } else {
        final secret = _diagnosticsSecret;
        await _core.reconnect(runtimeConfig);
        // Desktop stop notifications can trail the stop reply and clear
        // this snapshot while reconnect is in flight. Only a successful
        // start of this still-requested session can reclaim it.
        if (!isAndroid && !_cancelled(generation) && _active == null &&
            recovering == snapshot && _mayRecover && _core.currentStatus == CoreStatus.running) {
          _active = snapshot;
          _diagnosticsSecret = secret;
          _attachDiagnostics();
        }
      }
      if (_cancelled(generation) || _active != snapshot) return;
      await _applyProxy(settings);
      if (_cancelled(generation) || _active != snapshot) return;
      await _remember();
      if (_cancelled(generation) || _active != snapshot) return;
      // Android acknowledges the service request before the TUN exists.
      // Either the running event or the end of startup can arrive first.
      _awaitingRunning = generation;
      _confirmRunning();
    } catch (error) {
      _lastError = '$error';
      final blocked = error is VpnPermissionRequired || error is IncompatibleCore || _needsWindowsElevation;
      final launched = _active;
      if (blocked || _cancelled(generation)) {
        if (blocked) _recovery.reset();
      } else if (!_policy().manual && _mayRecover && launched != null) {
        if (restoring != null) {
          _recovery.confirmFailure();
        } else {
          _recovery.begin(launched, confirmed: true);
        }
      }
      _clearActive();
    }
  }

  void _confirmRunning() {
    final generation = _awaitingRunning;
    final active = _active;
    if (generation == null || _cancelled(generation) || active == null || _core.currentStatus != CoreStatus.running) {
      return;
    }
    _awaitingRunning = null;
    _onConnected?.call(active.profile);
    _search?.pause(_clock());
    _scheduleLinuxDnsCheck(active.settings);
  }

  /// The Linux host supplies the OS runner. Simulated cores never spawn it.
  void _scheduleLinuxDnsCheck(AppSettings settings) {
    final runner = _resolvectlRunner;
    if (runner == null || isAndroid || settings.mode != ConnectionMode.tun) return;
    final token = ++_linuxDnsCheck;
    final active = _active;
    unawaited(() async {
      final result = await checkLinuxTunDns(runner: runner);
      if (_closed || token != _linuxDnsCheck || _active == null || _active != active) return;
      if (_core.currentStatus != CoreStatus.running) return;
      final warning = result.warning;
      if (warning == _linuxDnsWarning) return;
      _linuxDnsWarning = warning;
      if (warning != null) _onLog(CoreLogLine('warn', warning));
      _notify();
    }());
  }

  Profile? _profileForConnect(ConnectionConfiguration current) {
    if (current.settings.smartMode == SmartConnectMode.manual) return current.selected;
    return _chain?.firstOrNull;
  }

  bool get _sessionBusy =>
      _active != null || recovering != null || isActive ||
      (_core.currentStatus != CoreStatus.stopped && _core.currentStatus != CoreStatus.error);

  /// One batch through the real profile. A busy tunnel measures only its own tag.
  Future<List<ProbeSample>> measureBatch(List<Profile> profiles, bool Function() cancelled) async {
    if (profiles.isEmpty || _closed) return const [];
    if (!_held && _sessionBusy) {
      return _measureActive(profiles, cancelled);
    }
    final sink = <ProbeSample>[];
    await _serialize(() async {
      // A connect already in the queue may have claimed the core.
      if (_closed || cancelled()) return;
      sink.addAll(await (_sessionBusy ? _measureActive(profiles, cancelled) : _measureIdle(profiles, cancelled)));
    });
    return sink;
  }

  Future<List<ProbeSample>> _measureActive(List<Profile> profiles, bool Function() cancelled) async {
    final active = _active;
    final byId = {for (final p in _readConfiguration().profiles) p.id: p};
    final activeStamp = active == null ? null :
        connectionStamp(active.profile, byId: {for (final p in active.profiles) p.id: p});
    final samples = <ProbeSample>[];
    for (final profile in profiles) {
      if (cancelled()) return samples;
      final started = _clock();
      final stamp = connectionStamp(profile, byId: byId);
      if (profile.id == active?.profile.id && activeStamp == stamp && diagnostics != null) {
        final session = diagnostics;
        final sample = await _sampleTag(profile, 'proxy', started, stamp, cancelled);
        if (identical(diagnostics, session) && !cancelled()) samples.add(sample);
      } else {
        samples.add(
          ProbeSample(id: profile.id, outcome: ProfileCheckState.blocked, startedAt: started, stamp: stamp),
        );
      }
    }
    return samples;
  }

  Future<List<ProbeSample>> _measureIdle(List<Profile> profiles, bool Function() cancelled) async {
    final started = _clock();
    if (cancelled()) return const [];
    _internet = await _hasInternet();
    if (cancelled() || _closed) return const [];
    if (_sessionBusy) return _measureActive(profiles, cancelled);
    final current = _readConfiguration();
    final byId = {for (final p in current.profiles) p.id: p};
    final stamps = {for (final p in profiles) p.id: connectionStamp(p, byId: byId)};
    if (!_internet) {
      return [
        for (final profile in profiles)
          ProbeSample(
            id: profile.id,
            outcome: ProfileCheckState.offline,
            startedAt: started,
            stamp: stamps[profile.id]!,
          ),
      ];
    }
    final plan = buildProbePlan(
      profiles,
      current.settings,
      all: current.profiles,
      generator: ConfigGenerator(android: isAndroid, windows: isWindows),
    );
    final samples = <ProbeSample>[
      for (final entry in plan.immediate.entries)
        ProbeSample(
          id: entry.key,
          outcome: entry.value,
          startedAt: started,
          stamp: stamps[entry.key]!,
        ),
    ];
    if (plan.config == null || cancelled()) return samples;
    _held = true;
    _notify();
    var startedCore = false;
    try {
      final port = await _core.startProbe(_withDiagnostics(jsonEncode(plan.config)));
      startedCore = true;
      if (cancelled()) return samples;
      final secret = _diagnosticsSecret;
      if (port == null || port < 1 || port > 65535 || secret == null) throw const ProbeUnavailable();
      diagnostics = CoreDiagnostics(port: port, secret: secret);
      final measured = await Future.wait([
        for (final entry in plan.tagById.entries)
          _sampleTag(
            profiles.firstWhere((profile) => profile.id == entry.key),
            entry.value,
            started,
            stamps[entry.key]!,
            cancelled,
          ),
      ]);
      if (!cancelled()) samples.addAll(measured);
      return samples;
    } catch (_) {
      throw const ProbeUnavailable();
    } finally {
      if (startedCore) {
        try {
          await _core.stopProbe();
        } catch (error) {
          _onLog(CoreLogLine('warn', 'Не удалось остановить проверку: $error'));
        }
      }
      // Status events are asynchronous. A failed start can still have a
      // queued "starting" event when ownership returns to the UI.
      _status = _core.currentStatus;
      _held = false;
      _diagnosticsSecret = null;
      diagnostics = null;
      _notify();
    }
  }

  Future<ProbeSample> _sampleTag(
    Profile profile,
    String tag,
    DateTime started,
    String stamp,
    bool Function() cancelled,
  ) async {
    ProbeSample plain(ProfileCheckState outcome, {int? delayMs}) =>
        ProbeSample(id: profile.id, outcome: outcome, startedAt: started, stamp: stamp, delayMs: delayMs);
    if (cancelled() || diagnostics == null) return plain(ProfileCheckState.unchecked);
    try {
      final measure = _measureTag;
      final session = diagnostics!;
      final delay = await (measure == null ? session.measureHealth(tag: tag, dnsProbe: false) : measure(session, tag))
          .timeout(const Duration(seconds: 20), onTimeout: () => throw const ProbeUnavailable());
      if (cancelled()) return plain(ProfileCheckState.unchecked);
      if (delay <= 0) return plain(ProfileCheckState.unchecked);
      return plain(ProfileCheckState.available, delayMs: delay);
    } on TunnelProbeException catch (error) {
      if (cancelled()) return plain(ProfileCheckState.unchecked);
      if (error.kind == TunnelProbeKind.timedOut) return plain(ProfileCheckState.timeout);
      return plain(ProfileCheckState.unavailable);
    } on TimeoutException {
      if (cancelled()) return plain(ProfileCheckState.unchecked);
      return plain(ProfileCheckState.timeout);
    } catch (_) {
      return plain(ProfileCheckState.unchecked);
    }
  }

  String _withDiagnostics(String config) {
    if (!_diagnosticsEnabled) return config;
    final secret = CoreDiagnostics.createSecret();
    _diagnosticsSecret = secret;
    final runtime = jsonDecode(config) as Map<String, dynamic>;
    final experimental = runtime['experimental'] as Map<String, dynamic>;
    experimental['clash_api'] = {'external_controller': CoreDiagnostics.listenAddress, 'secret': secret};
    return jsonEncode(runtime);
  }

  Future<void> _remember() async {
    final active = _active;
    if (active == null) return;
    await _session?.save(
      StoredSession(profileId: active.profile.id, settings: active.settings, diagnosticsSecret: _diagnosticsSecret),
    );
  }

  void _attachDiagnostics() {
    final secret = _diagnosticsSecret;
    if (secret == null) return;
    final port = _core.diagnosticsPort;
    if (port == null) {
      _onLog(CoreLogLine('warn', 'Ядро не сообщило локальный порт диагностики.'));
      return;
    }
    diagnostics = CoreDiagnostics(port: port, secret: secret);
  }

  Future<void> _applyProxy(AppSettings settings) async {
    try {
      await _proxy.apply(settings);
      // The core can disappear while the OS is still applying the proxy.
      _restoreProxyIfOffline();
    } catch (_) {
      try {
        await _core.stop();
      } catch (stopError) {
        _onLog(CoreLogLine('error', 'Остановка ядра после ошибки прокси не удалась: $stopError'));
      }
      rethrow;
    }
  }

  Future<void> _stop() async {
    _lastError = null;
    Object? failure;
    try {
      if (_core.currentStatus != CoreStatus.stopped) await _core.stop();
      await _session?.clear();
    } catch (error) {
      failure = error;
    }
    try {
      await _proxy.restore();
    } catch (error) {
      failure ??= error;
      _onLog(CoreLogLine('error', 'Не удалось восстановить системный прокси: $error'));
    }
    _clearActive();
    _lastError = failure?.toString();
    _notify();
  }

  /// The desktop exit path restores the proxy before stopping the core.
  Future<void> shutdown() {
    _closing = true;
    _search = null;
    _recovery.reset();
    return _serialize(() async {
      try {
        await _proxy.restore();
      } catch (error) {
        _onLog(CoreLogLine('error', 'Не удалось восстановить системный прокси при выходе: $error'));
      }
      if (isActive) {
        try {
          await _core.stop();
          await _session?.clear();
        } catch (error) {
          _onLog(CoreLogLine('error', 'Не удалось остановить ядро при выходе: $error'));
        }
      }
    });
  }

  void _notify() {
    if (!_disposed) _onChange();
  }

  void dispose() {
    _disposed = true;
    _recovery.reset();
    unawaited(_statusSub.cancel());
    // An unmount can happen while enable is awaiting the OS. Wait for it before
    // restoring, just as for a regular shutdown.
    unawaited(_serialize(() => _proxy.restore()).catchError((Object _) {}));
  }
}
