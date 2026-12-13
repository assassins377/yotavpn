import 'dart:async';
import 'dart:ui' show AppExitResponse;

import 'package:material_ui/material_ui.dart';

import 'config/app_settings.dart';
import 'core/core_factory.dart';
import 'core/core_service.dart';
import 'ui/app_state.dart';
import 'ui/app_theme.dart';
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
    _lifecycle = AppLifecycleListener(onExitRequested: _onExitRequested);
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
        title: 'Yotavpn',
        debugShowCheckedModeBanner: false,
        themeMode: themeModeOf(state.settings.theme),
        theme: buildTheme(Brightness.light),
        darkTheme: buildTheme(Brightness.dark),
        home: RootScreen(state: state),
      ),
    );
  }
}

class RootScreen extends StatefulWidget {
  const RootScreen({super.key, required this.state});
  final AppState state;
  @override
  State<RootScreen> createState() => _RootScreenState();
}

class _RootScreenState extends State<RootScreen> {
  int _tab = 0;
  static const _titles = ['Yotavpn', 'Профили', 'Логи', 'Настройки', 'Маршруты'];

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: widget.state,
      builder: (context, _) {
        final s = widget.state;
        final diagnostics = s.status == CoreStatus.running && s.effectiveSettings.mode == ConnectionMode.tun
            ? s.diagnostics
            : null;
        final pages = [
          HomeScreen(state: s, onOpenProfiles: () => setState(() => _tab = 1)),
          ProfilesScreen(state: s),
          LogsScreen(state: s),
          SettingsScreen(state: s),
          if (s.isWindows) RoutesScreen(key: ObjectKey(diagnostics), diagnostics: diagnostics),
        ];
        return Scaffold(
          appBar: AppBar(
            title: Text(_titles[_tab]),
            actions: [
              if (s.status == CoreStatus.running)
                Padding(
                  padding: const EdgeInsets.only(right: 16),
                  child: Icon(Icons.shield, color: StatusColors.of(context).connected, semanticLabel: 'Подключено'),
                ),
            ],
          ),
          body: pages[_tab],
          bottomNavigationBar: NavigationBar(
            selectedIndex: _tab,
            onDestinationSelected: (i) => setState(() => _tab = i),
            destinations: [
              const NavigationDestination(icon: Icon(Icons.power_settings_new), label: 'Главная'),
              const NavigationDestination(icon: Icon(Icons.list), label: 'Профили'),
              const NavigationDestination(icon: Icon(Icons.article), label: 'Логи'),
              const NavigationDestination(icon: Icon(Icons.settings), label: 'Настройки'),
              if (s.isWindows) const NavigationDestination(icon: Icon(Icons.alt_route), label: 'Маршруты'),
            ],
          ),
        );
      },
    );
  }
}
