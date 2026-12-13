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

class RootScreen extends StatefulWidget {
  const RootScreen({super.key, required this.state});
  final AppState state;
  @override
  State<RootScreen> createState() => _RootScreenState();
}

class _RootScreenState extends State<RootScreen> {
  int _tab = 0;

  static const _destinations = [
    NavigationDestination(icon: Icon(Icons.home_outlined), selectedIcon: Icon(Icons.home), label: 'Главная'),
    NavigationDestination(icon: Icon(Icons.dns_outlined), selectedIcon: Icon(Icons.dns), label: 'Профили'),
    NavigationDestination(icon: Icon(Icons.article_outlined), selectedIcon: Icon(Icons.article), label: 'Логи'),
    NavigationDestination(icon: Icon(Icons.settings_outlined), selectedIcon: Icon(Icons.settings), label: 'Настройки'),
    NavigationDestination(icon: Icon(Icons.alt_route), label: 'Маршруты'),
  ];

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
        final destinations = _destinations.take(pages.length).toList();
        final title = destinations[_tab].label;
        final wide = !s.isAndroid && MediaQuery.sizeOf(context).width >= 900;
        final connected = s.status == CoreStatus.running && _tab != 0;
        final statusIcon = Icon(
          Icons.verified_user_outlined,
          color: StatusColors.of(context).connected,
          semanticLabel: 'Подключено',
          size: 20,
        );
        return Scaffold(
          appBar: wide
              ? null
              : AppBar(
                  centerTitle: false,
                  title: _tab == 0 ? const _BrandTitle() : Text(title),
                  actions: [if (connected) Padding(padding: const EdgeInsets.only(right: 16), child: statusIcon)],
                ),
          body: SafeArea(
            top: wide,
            bottom: wide,
            child: Row(
              children: [
                if (wide) ...[
                  _DesktopSidebar(
                    destinations: destinations,
                    selectedIndex: _tab,
                    onSelect: (i) => setState(() => _tab = i),
                  ),
                  const VerticalDivider(width: 1),
                ],
                Expanded(
                  key: const ValueKey('active-page'),
                  child: Center(
                    child: ConstrainedBox(
                      constraints: const BoxConstraints(maxWidth: 1056),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          if (wide && _tab != 0)
                            Padding(
                              padding: const EdgeInsets.fromLTRB(26, 24, 26, 16),
                              child: Row(
                                children: [
                                  Expanded(
                                    child: Text(
                                      title,
                                      style: Theme.of(context).textTheme.headlineSmall
                                          ?.copyWith(fontFamily: displayFont),
                                    ),
                                  ),
                                  if (connected) statusIcon,
                                ],
                              ),
                            ),
                          Expanded(key: const ValueKey('page-content'), child: pages[_tab]),
                        ],
                      ),
                    ),
                  ),
                ),
              ],
            ),
          ),
          bottomNavigationBar: wide
              ? null
              : NavigationBar(
                  selectedIndex: _tab,
                  onDestinationSelected: (i) => setState(() => _tab = i),
                  destinations: destinations,
                ),
        );
      },
    );
  }
}

class _BrandTitle extends StatelessWidget {
  const _BrandTitle();

  @override
  Widget build(BuildContext context) => Row(
    mainAxisSize: MainAxisSize.min,
    children: [
      Image.asset('assets/brand/yotavpn.png', width: 29, height: 29, excludeFromSemantics: true),
      const SizedBox(width: 9),
      Flexible(
        child: Text(
          'YotaVPN',
          overflow: TextOverflow.ellipsis,
          style: Theme.of(context).textTheme.titleMedium?.copyWith(fontWeight: FontWeight.w700),
        ),
      ),
    ],
  );
}

class _DesktopSidebar extends StatelessWidget {
  const _DesktopSidebar({required this.destinations, required this.selectedIndex, required this.onSelect});

  static const _settingsIndex = 3;
  final List<NavigationDestination> destinations;
  final int selectedIndex;
  final ValueChanged<int> onSelect;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return SizedBox(
      width: 216,
      child: Material(
        key: const Key('desktop-sidebar'),
        color: scheme.surfaceContainer,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 12),
          child: CustomScrollView(
            slivers: [
              const SliverToBoxAdapter(
                child: Padding(
                  padding: EdgeInsets.fromLTRB(9, 22, 9, 28),
                  child: Align(alignment: Alignment.centerLeft, child: _BrandTitle()),
                ),
              ),
              SliverList.list(
                children: [
                  for (final i in Iterable<int>.generate(destinations.length))
                    if (i != _settingsIndex) _destination(context, i),
                ],
              ),
              SliverFillRemaining(
                hasScrollBody: false,
                child: Align(
                  alignment: Alignment.bottomCenter,
                  child: Padding(
                    padding: const EdgeInsets.only(top: 16, bottom: 14),
                    child: _destination(context, _settingsIndex),
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _destination(BuildContext context, int index) {
    final destination = destinations[index];
    final selected = index == selectedIndex;
    final scheme = Theme.of(context).colorScheme;
    final foreground = selected ? scheme.onSurface : scheme.onSurfaceVariant;
    return Padding(
      padding: const EdgeInsets.only(bottom: 2),
      child: ListTile(
        dense: true,
        minTileHeight: 42,
        minLeadingWidth: 20,
        horizontalTitleGap: 10,
        contentPadding: const EdgeInsets.symmetric(horizontal: 12),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
        selected: selected,
        selectedTileColor: scheme.surfaceContainerHigh,
        iconColor: foreground,
        textColor: foreground,
        selectedColor: foreground,
        leading: IconTheme(
          data: IconThemeData(color: foreground, size: 19),
          child: selected ? destination.selectedIcon ?? destination.icon : destination.icon,
        ),
        title: Text(destination.label, style: TextStyle(fontWeight: selected ? FontWeight.w600 : FontWeight.w400)),
        onTap: () => onSelect(index),
      ),
    );
  }
}
