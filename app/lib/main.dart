import 'package:material_ui/material_ui.dart';

import 'core/core_factory.dart';
import 'core/core_service.dart';
import 'ui/app_state.dart';
import 'ui/app_theme.dart';
import 'ui/home_screen.dart';
import 'ui/logs_screen.dart';
import 'ui/profiles_screen.dart';
import 'ui/settings_screen.dart';

void main() {
  WidgetsFlutterBinding.ensureInitialized();
  final state = AppState(core: createCoreService());
  state.load();
  runApp(YotaApp(state: state));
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
  static const _titles = ['Yotavpn', 'Профили', 'Логи', 'Настройки'];

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: widget.state,
      builder: (context, _) {
        final s = widget.state;
        final pages = [
          HomeScreen(state: s, onOpenProfiles: () => setState(() => _tab = 1)),
          ProfilesScreen(state: s),
          LogsScreen(state: s),
          SettingsScreen(state: s),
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
            destinations: const [
              NavigationDestination(icon: Icon(Icons.power_settings_new), label: 'Главная'),
              NavigationDestination(icon: Icon(Icons.list), label: 'Профили'),
              NavigationDestination(icon: Icon(Icons.article), label: 'Логи'),
              NavigationDestination(icon: Icon(Icons.settings), label: 'Настройки'),
            ],
          ),
        );
      },
    );
  }
}
