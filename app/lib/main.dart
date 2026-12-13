import 'dart:async';
import 'dart:ui' show AppExitResponse;

import 'package:material_ui/material_ui.dart';
import 'package:phosphor_icons/phosphor_icons.dart' show PhosphorIconsRegular;

import 'config/app_settings.dart';
import 'core/core_factory.dart';
import 'core/core_service.dart';
import 'ui/app_state.dart';
import 'ui/app_theme.dart';
import 'ui/diagnostics_panel.dart';
import 'ui/home_screen.dart';
import 'ui/logs_screen.dart';
import 'ui/profiles_screen.dart';
import 'ui/routes_screen.dart';
import 'ui/settings_screen.dart';

void main() {
  WidgetsFlutterBinding.ensureInitialized();
  runApp(
    YotaHost(
      stateFactory: () => AppState(core: createCoreService(), diagnosticsEnabled: !fakeCoreEnabled),
    ),
  );
}

/// Owns the [AppState]: starts it, restores the system proxy when the window is
/// closed (desktop `onExitRequested`) and disposes it when unmounted.
class YotaHost extends StatefulWidget {
  const YotaHost({super.key, required this.stateFactory, this.exitTimeout = const Duration(seconds: 8)});
  final AppState Function() stateFactory;

  /// Upper bound for the shutdown work on exit so closing never hangs.
  final Duration exitTimeout;

  @override
  State<YotaHost> createState() => _YotaHostState();
}

class _YotaHostState extends State<YotaHost> {
  late final AppState _state = widget.stateFactory();
  late final AppLifecycleListener _lifecycle;

  @override
  void initState() {
    super.initState();
    _state.init();
    _lifecycle = AppLifecycleListener(
      onExitRequested: _onExitRequested,
      onResume: () => unawaited(_state.checkConnection()),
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
    _lifecycle.dispose();
    _state.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => YotaApp(state: _state);
}

class YotaApp extends StatelessWidget {
  const YotaApp({super.key, required this.state});
  final AppState state;

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: state,
      // Theme changes apply immediately, without restarting the app.
      builder: (context, _) => MaterialApp(
        title: 'YotaVPN',
        debugShowCheckedModeBanner: false,
        themeMode: themeModeOf(state.settings.theme),
        theme: buildTheme(Brightness.light),
        darkTheme: buildTheme(Brightness.dark),
        home: RootScreen(state: state),
      ),
    );
  }
}

class RootScreen extends StatelessWidget {
  const RootScreen({super.key, required this.state});
  final AppState state;

  AppBar _header(Widget title, {Widget? leading, List<Widget>? actions}) => AppBar(
    toolbarHeight: 56,
    centerTitle: false,
    title: title,
    leading: leading,
    actions: actions,
    bottom: const PreferredSize(preferredSize: Size.fromHeight(1), child: Divider(height: 1, thickness: 1)),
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
                child: ListenableBuilder(listenable: state, builder: (context, _) => page(context)),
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
        trailing: const Icon(PhosphorIconsRegular.caretRight),
        onTap: () => _open(context, 'Диагностика', (_) => DiagnosticsScreen(state: state)),
      ),
      if (state.isWindows)
        ListTile(
          leading: const Icon(PhosphorIconsRegular.path),
          title: const Text('Маршруты'),
          trailing: const Icon(PhosphorIconsRegular.caretRight),
          onTap: () => _open(context, 'Маршруты', (_) {
            final diagnostics = state.status == CoreStatus.running && state.effectiveSettings.mode == ConnectionMode.tun
                ? state.diagnostics
                : null;
            return RoutesScreen(key: ObjectKey(diagnostics), diagnostics: diagnostics);
          }),
        ),
      ListTile(
        leading: const Icon(PhosphorIconsRegular.article),
        title: const Text('Логи'),
        trailing: const Icon(PhosphorIconsRegular.caretRight),
        onTap: () => _open(context, 'Логи', (_) => LogsScreen(state: state)),
      ),
    ],
  );

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: _header(
      const _BrandTitle(),
      actions: [
        Padding(
          padding: const EdgeInsets.only(right: 8),
          child: IconButton(
            tooltip: 'Настройки',
            onPressed: () => _open(context, 'Настройки', _settings),
            icon: const Icon(PhosphorIconsRegular.gear, size: 21),
          ),
        ),
      ],
    ),
    body: SafeArea(
      top: false,
      child: ListenableBuilder(
        listenable: state,
        builder: (context, _) => HomeScreen(
          state: state,
          onOpenProfiles: () => _open(context, 'Профили', (_) => ProfilesScreen(state: state)),
        ),
      ),
    ),
  );
}

class _BrandTitle extends StatelessWidget {
  const _BrandTitle();

  @override
  Widget build(BuildContext context) => Row(
    mainAxisSize: MainAxisSize.min,
    children: [
      Image.asset('assets/brand/yotavpn.png', width: 25, height: 25, excludeFromSemantics: true),
      const SizedBox(width: 9),
      Flexible(
        child: Text(
          'YotaVPN',
          overflow: TextOverflow.ellipsis,
          style: Theme.of(context).textTheme.titleSmall?.copyWith(fontSize: 15, fontWeight: FontWeight.w700),
        ),
      ),
    ],
  );
}
