import 'package:material_ui/material_ui.dart';

import '../config/app_settings.dart';
import '../config/config_generator.dart';
import 'app_state.dart';

class SettingsScreen extends StatelessWidget {
  const SettingsScreen({super.key, required this.state});
  final AppState state;

  @override
  Widget build(BuildContext context) {
    final s = state.settings;
    return ListView(
      children: [
        const ListTile(title: Text('Режим подключения')),
        RadioGroup<ConnectionMode>(
          groupValue: s.mode,
          onChanged: (v) => state.updateSettings(s.copyWith(mode: v)),
          child: const Column(
            children: [
              RadioListTile(
                value: ConnectionMode.tun,
                title: Text('TUN (весь трафик)'),
                subtitle: Text('Android; на Windows/Linux нужны права администратора'),
              ),
              RadioListTile(
                value: ConnectionMode.systemProxy,
                title: Text('Системный прокси'),
                subtitle: Text('127.0.0.1:2080, без прав администратора (Windows/Linux)'),
              ),
            ],
          ),
        ),
        const Divider(),
        SwitchListTile(
          title: const Text('Российские сайты напрямую'),
          subtitle: const Text('.ru / .su / .рф и geoip:ru мимо прокси'),
          value: s.ruDirect,
          onChanged: state.isActive ? null : (v) => state.updateSettings(s.copyWith(ruDirect: v)),
        ),
        ListTile(title: const Text('DNS через прокси (DoH)'), subtitle: Text(s.dohServer)),
        const Divider(),
        const ListTile(title: Text('Тема оформления')),
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 0, 16, 12),
          child: SegmentedButton<ThemePreference>(
            key: const Key('theme-selector'),
            segments: const [
              ButtonSegment(value: ThemePreference.system, label: Text('Системная'), icon: Icon(Icons.brightness_auto)),
              ButtonSegment(value: ThemePreference.light, label: Text('Светлая'), icon: Icon(Icons.light_mode)),
              ButtonSegment(value: ThemePreference.dark, label: Text('Тёмная'), icon: Icon(Icons.dark_mode)),
            ],
            selected: {s.theme},
            showSelectedIcon: false,
            onSelectionChanged: (v) => state.updateSettings(s.copyWith(theme: v.first)),
          ),
        ),
        const Divider(),
        SwitchListTile(
          title: const Text('Подробные логи (debug)'),
          subtitle: const Text('Для поиска проблем; применяется при следующем подключении'),
          value: s.logLevel == 'debug' || s.logLevel == 'trace',
          onChanged: (v) => state.updateSettings(s.copyWith(logLevel: v ? 'debug' : 'info')),
        ),
        const ListTile(title: Text('Ядро'), subtitle: Text('sing-box $singBoxVersion')),
        if (state.isActive)
          const Padding(padding: EdgeInsets.all(16), child: Text('Изменения применятся после переподключения.')),
      ],
    );
  }
}
