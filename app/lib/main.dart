import 'dart:async';
import 'dart:io';
import 'dart:ui' show AppExitResponse;

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:phosphor_icons/phosphor_icons.dart' show PhosphorIconsRegular;

import 'config/app_settings.dart';
import 'config/rule_set_native.dart';
import 'config/rule_set_store.dart';
import 'core/core_factory.dart';
import 'core/daemon_core_service.dart';
import 'core/desktop_core_service.dart';
import 'core/core_service.dart';
import 'core/network_watch.dart';
import 'core/work_log.dart';
import 'profiles/profile.dart';
import 'profiles/profile_store.dart' show ProfileStorageException;
import 'ui/app_state.dart';
import 'platform/linux_dns_check.dart';
import 'platform/releases.dart';
import 'platform/update_controller.dart';
import 'ui/update_dialog.dart';
import 'ui/session_dashboard.dart';
import 'ui/app_theme.dart';
import 'ui/diagnostics_panel.dart';
import 'ui/guide_screen.dart';
import 'ui/home_screen.dart';
import 'ui/logs_screen.dart';
import 'ui/performance_screen.dart';
import 'ui/profile_picker_sheet.dart';
import 'ui/profiles_screen.dart';
import 'ui/route_editor.dart';
import 'ui/routes_screen.dart';
import 'ui/settings_screen.dart';

void main() async {
  final startup = Stopwatch()..start();
  WidgetsFlutterBinding.ensureInitialized();
  final filesDir = await _androidFilesDir();
  final openingLog = WorkLog.tryOpen(androidFilesDir: filesDir);
  final rulesDirectory = defaultRuleSetDirectory(androidFilesDir: filesDir);
  final inspect = rulesDirectory == null || Platform.isAndroid
      ? null
      : nativeRuleSetInspector(DesktopCoreService.defaultLibraryPath());
  final rules = rulesDirectory == null ? null : RuleSetStore(directory: rulesDirectory, inspect: inspect);
  final initial = createCoreService();
  final core = Platform.isWindows && initial is DaemonCoreService
      ? await selectWindowsCore(initial, openBundled: () => DesktopCoreService())
      : initial;
  final state = AppState(
    core: core,
    elapsedSinceMain: () => startup.elapsed,
    diagnosticsEnabled: !fakeCoreEnabled,
    resolvectlRunner: Platform.isLinux && !fakeCoreEnabled ? runResolvectlStatus : null,
    workLog: await openingLog,
    prepareRuleSets: rules?.prepare,
    readRuleSetTimes: rules?.readTimes,
  );
  final updates = UpdateController();
  runApp(YotaHost(stateFactory: () => state, updates: updates));
  await WidgetsBinding.instance.waitUntilFirstFrameRasterized;
  state.runtimeMonitor.firstFrame(startup.elapsed);
  if (WidgetsBinding.instance.lifecycleState == AppLifecycleState.resumed) {
    unawaited(updates.resume());
  }
}

Future<String?> _androidFilesDir() async {
  if (!Platform.isAndroid) return null;
  const channel = MethodChannel('io.yotavpn/android');
  try {
    return await channel.invokeMethod<String>('filesDir');
  } on PlatformException {
    return null;
  } on MissingPluginException {
    return null;
  }
}

/// Owns the [AppState]: starts it, restores the system proxy when the window is
/// closed (desktop `onExitRequested`) and disposes it when unmounted.
class YotaHost extends StatefulWidget {
  const YotaHost({
    super.key,
    required this.stateFactory,
    this.updates,
    this.exitTimeout = const Duration(seconds: 8),
  });
  final AppState Function() stateFactory;
  final UpdateController? updates;

  /// Upper bound for the shutdown work on exit so closing never hangs.
  final Duration exitTimeout;

  @override
  State<YotaHost> createState() => _YotaHostState();
}

class _YotaHostState extends State<YotaHost> {
  late final AppState _state = widget.stateFactory();
  late final AppLifecycleListener _lifecycle;
  late final _network = NetworkWatch(() => unawaited(_state.networkChanged()));

  void _syncNetwork() => _network.setEnabled(
    (_state.settings.autoReconnect && (_state.isActive || _state.reconnecting)) ||
        (Platform.isLinux && !fakeCoreEnabled && _state.isActive &&
            _state.activeSettings?.mode == ConnectionMode.tun),
  );

  @override
  void initState() {
    super.initState();
    _state.addListener(_syncNetwork);
    _syncNetwork();
    _state.init();
    _lifecycle = AppLifecycleListener(
      onExitRequested: _onExitRequested,
      onHide: () {
        _state.setWindowVisible(false);
        widget.updates?.pause();
      },
      onShow: () => _state.setWindowVisible(true),
      onResume: () {
        unawaited(widget.updates?.resume());
        unawaited(_network.resume(() {
          if (_state.isActive) unawaited(_state.checkConnection());
        }));
      },
    );
  }

  Future<AppExitResponse> _onExitRequested() async {
    try {
      await _state.shutdown().timeout(widget.exitTimeout);
    } catch (_) {
      // Timed out or failed: exit anyway; a persisted proxy snapshot is
      // restored on the next start.
    }
    return AppExitResponse.exit;
  }

  @override
  void dispose() {
    _state.removeListener(_syncNetwork);
    _network.setEnabled(false);
    _lifecycle.dispose();
    widget.updates?.dispose();
    _state.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => YotaApp(state: _state, updates: widget.updates);
}

class YotaApp extends StatelessWidget {
  const YotaApp({super.key, required this.state, this.updates});
  final UpdateController? updates;
  final AppState state;

  @override
  Widget build(BuildContext context) {
    // Loading settings and editing unrelated preferences should reuse the
    // same color palettes and component themes.
    final light = buildTheme(Brightness.light);
    final dark = buildTheme(Brightness.dark);
    return ListenableBuilder(
      listenable: state.themeListenable,
      // Theme changes apply immediately, without restarting the app.
      builder: (context, _) => MaterialApp(
        title: 'YotaVPN',
        debugShowCheckedModeBanner: false,
        themeMode: themeModeOf(state.settings.theme),
        theme: light,
        darkTheme: dark,
        home: RootScreen(state: state, updates: updates),
      ),
    );
  }
}

enum _Section {
  protection('Защита', 'YotaVPN', PhosphorIconsRegular.shield),
  profiles('Серверы', 'Профили', PhosphorIconsRegular.globeSimple),
  traffic('Трафик', 'Диагностика', PhosphorIconsRegular.chartBar),
  settings('Настройки', 'Настройки', PhosphorIconsRegular.slidersHorizontal),
  guide('Справка', 'Справка', PhosphorIconsRegular.question);

  const _Section(this.label, this.title, this.icon);

  final String label;
  final String title;
  final IconData icon;
}

class RootScreen extends StatefulWidget {
  const RootScreen({super.key, required this.state, this.updates});
  final UpdateController? updates;
  final AppState state;

  @override
  State<RootScreen> createState() => _RootScreenState();
}

class _RootScreenState extends State<RootScreen> {
  AppState get state => widget.state;
  _Section _section = _Section.protection;
  bool _pickerOpen = false;
  bool _updatesOpen = false;

  static const _tray = MethodChannel('io.yotavpn/tray');

  @override
  void initState() {
    super.initState();
    widget.updates?.onAvailable = (version) {
      if (!mounted || _updatesOpen) return;
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(
        content: Text('Доступна YotaVPN $version'),
        persist: false,
        action: SnackBarAction(label: 'Подробнее', onPressed: _updates),
      ));
    };
    if (Platform.isWindows || Platform.isLinux) {
      _tray.setMethodCallHandler((call) async {
        if (call.method != 'pickProfile') throw MissingPluginException();
        // Another dialog, sheet or pushed page must not swallow the tray
        // command. Only an already open profile picker is left alone.
        if (mounted && !_pickerOpen) {
          await _pickProfile();
        }
      });
    }
  }

  @override
  void dispose() {
    widget.updates?.onAvailable = null;
    if (Platform.isWindows || Platform.isLinux) {
      _tray.setMethodCallHandler(null);
    }
    super.dispose();
  }

  void _selectSection(_Section section) {
    if (_section != section) setState(() => _section = section);
  }

  Future<void> _pickProfile() async {
    if (state.profiles.isEmpty || state.hasProfilesLoadError) {
      _selectSection(_Section.profiles);
      return;
    }
    _pickerOpen = true;
    final Profile? profile;
    try {
      profile = await showModalBottomSheet<Profile>(
        context: context,
        isScrollControlled: true,
        showDragHandle: true,
        useSafeArea: true,
        backgroundColor: Theme.of(context).colorScheme.surface,
        constraints: const BoxConstraints(maxWidth: 460),
        builder: (context) => ProfilePickerSheet(
          state: state,
          onManage: () {
            Navigator.of(context).pop();
            _selectSection(_Section.profiles);
          },
        ),
      );
    } finally {
      _pickerOpen = false;
    }
    if (!mounted || profile == null) return;
    try {
      await state.select(profile.id);
    } on ProfileStorageException catch (error) {
      if (mounted) {
        ScaffoldMessenger.of(context)
            .showSnackBar(SnackBar(content: Text(error.message)));
      }
    }
  }

  Future<void> _updates() async {
    if (!mounted || _updatesOpen) return;
    _updatesOpen = true;
    try {
      await showDialog<void>(context: context, builder: (_) => UpdateDialog(controller: widget.updates));
    } finally {
      _updatesOpen = false;
    }
  }

  Widget _updateButton(BuildContext context) {
    final available = widget.updates?.availableVersion;
    final hint = available == null ? 'Обновления · v$appVersion' : 'Доступна версия $available';
    final icon = Badge(
      isLabelVisible: available != null,
      child: const Icon(PhosphorIconsRegular.downloadSimple, size: 18),
    );
    if (MediaQuery.sizeOf(context).width >= 400 && MediaQuery.textScalerOf(context).scale(14) <= 16) {
      return Tooltip(
        message: hint,
        child: TextButton.icon(onPressed: _updates, icon: icon, label: const Text('v$appVersion')),
      );
    }
    return IconButton(tooltip: hint, onPressed: _updates, icon: icon);
  }

  AppBar _header(Widget title, {Widget? leading, bool updates = false, bool history = false}) => AppBar(
    actions: updates ? [
      if (widget.updates != null)
        ListenableBuilder(listenable: widget.updates!, builder: (context, _) => _updateButton(context))
      else
        _updateButton(context),
    ] : history ? [
      IconButton(
        tooltip: 'История подключений',
        icon: const Icon(PhosphorIconsRegular.clockCounterClockwise),
        onPressed: () => _open(context, 'История подключений', (_) => SessionList(history: state.history)),
      ),
    ] : null,
    toolbarHeight: 56,
    centerTitle: false,
    title: title,
    leading: leading,
    bottom: const PreferredSize(
      preferredSize: Size.fromHeight(1),
      child: Divider(height: 1, thickness: 1),
    ),
  );

  void _open(BuildContext context, String title, WidgetBuilder page) {
    Navigator.of(context).push<void>(
      MaterialPageRoute(
        builder: (context) => Scaffold(
          appBar: _header(
            Text(title),
            leading: IconButton(
              tooltip: 'Назад',
              onPressed: () => Navigator.of(context).pop(),
              icon: const BackButtonIcon(),
            ),
          ),
          body: SafeArea(
            top: false,
            child: Center(
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 680),
                child: page(context),
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _settings(BuildContext context) => SettingsScreen(
    state: state,
    shortcuts: [
      ListTile(
        leading: const Icon(PhosphorIconsRegular.gauge),
        title: const Text('Диагностика'),
        subtitle: const Text('Проверить сервер до подключения или узнать, проходит ли трафик через VPN.'),
        trailing: const Icon(PhosphorIconsRegular.caretRight),
        onTap: () => _open(
          context,
          'Диагностика',
          (_) => DiagnosticsScreen(state: state),
        ),
      ),
      if (state.isWindows)
        ListTile(
          leading: const Icon(PhosphorIconsRegular.path),
          title: const Text('Маршруты'),
          subtitle: const Text('Посмотреть соединения программ в режиме TUN и настроить правила.'),
          trailing: const Icon(PhosphorIconsRegular.caretRight),
          onTap: () => _open(context, 'Маршруты', (_) {
            final diagnostics =
                state.status == CoreStatus.running &&
                    state.effectiveSettings.mode == ConnectionMode.tun
                ? state.diagnostics
                : null;
            return RoutesScreen(
              key: ObjectKey(diagnostics),
              diagnostics: diagnostics,
              editor: RouteEditor(state: state),
            );
          }),
        ),
      ListTile(
        leading: const Icon(PhosphorIconsRegular.article),
        title: const Text('Логи'),
        subtitle: const Text('Посмотреть события и ошибки подключения.'),
        trailing: const Icon(PhosphorIconsRegular.caretRight),
        onTap: () => _open(context, 'Логи', (_) => LogsScreen(state: state)),
      ),
      ListTile(
        leading: const Icon(PhosphorIconsRegular.cpu),
        title: const Text('Производительность'),
        subtitle: const Text('Нагрузка на процессор, память, время запуска и отчёт без адресов серверов.'),
        trailing: const Icon(PhosphorIconsRegular.caretRight),
        onTap: () => _open(context, 'Производительность',
            (_) => PerformanceScreen(monitor: state.runtimeMonitor)),
      ),
    ],
  );

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final home = _section == _Section.protection;
    return PopScope(
      canPop: home,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop) _selectSection(_Section.protection);
      },
      child: Scaffold(
        appBar: _header(
          home ? const _BrandTitle() : Text(_section.title),
          history: _section == _Section.traffic,
          updates: home || _section == _Section.settings,
          leading: home
              ? null
              : IconButton(
                  tooltip: 'Назад',
                  onPressed: () => _selectSection(_Section.protection),
                  icon: const BackButtonIcon(),
                ),
        ),
        body: SafeArea(
          top: false,
          child: Center(
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 680),
              child: switch (_section) {
                _Section.protection => HomeScreen(
                  state: state,
                  onOpenProfiles: _pickProfile,
                ),
                _Section.profiles => ProfilesScreen(state: state),
                _Section.traffic => DiagnosticsScreen(state: state),
                _Section.settings => _settings(context),
                _Section.guide => const GuideScreen(),
              },
            ),
          ),
        ),
        bottomNavigationBar: Material(
          color: scheme.surface,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              const Divider(height: 1, thickness: 1),
              ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 600),
                child: NavigationBar(
                  height: 60,
                  backgroundColor: scheme.surface,
                  indicatorColor: scheme.primary.withValues(alpha: .13),
                  selectedIndex: _section.index,
                  onDestinationSelected: (index) =>
                      _selectSection(_Section.values[index]),
                  destinations: [
                    for (final section in _Section.values)
                      NavigationDestination(
                        key: ValueKey('nav-${section.name}'),
                        label: section.label,
                        tooltip: section.label,
                        icon: Icon(section.icon, size: 20),
                        selectedIcon: Icon(
                          section.icon,
                          size: 20,
                          color: scheme.primary,
                        ),
                      ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _BrandTitle extends StatelessWidget {
  const _BrandTitle();

  @override
  Widget build(BuildContext context) => Row(
    mainAxisSize: MainAxisSize.min,
    children: [
      Image.asset(
        'assets/brand/yotavpn.png',
        width: 25,
        height: 25,
        excludeFromSemantics: true,
      ),
      const SizedBox(width: 9),
      Flexible(
        child: Text(
          'YotaVPN',
          overflow: TextOverflow.ellipsis,
          style: Theme.of(context).textTheme.titleSmall
              ?.copyWith(fontSize: 15, fontWeight: FontWeight.w700),
        ),
      ),
    ],
  );
}
