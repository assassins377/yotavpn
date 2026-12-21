import 'package:material_ui/material_ui.dart';

import '../platform/startup.dart';

class StartupTile extends StatefulWidget {
  const StartupTile({super.key});
  @override
  State<StartupTile> createState() => _StartupTileState();
}

class _StartupTileState extends State<StartupTile> {
  bool? enabled;
  bool busy = true;
  bool failed = false;

  @override
  void initState() {
    super.initState();
    _update();
  }

  Future<void> _update([bool? value]) async {
    if (value != null) setState(() => busy = true);
    try {
      enabled = await LoginStartup.update(value);
      failed = false;
    } catch (_) {
      failed = true;
    }
    if (mounted) setState(() => busy = false);
  }

  @override
  Widget build(BuildContext context) => SwitchListTile(
    title: const Text('Запускать при входе в систему'),
    subtitle: Text(
      failed ? 'Не удалось проверить автозапуск этой копии приложения.' : 'Открыть окно без подключения VPN. Чтобы убрать окно в трей, сверните его.',
    ),
    value: enabled ?? false,
    onChanged: busy || enabled == null ? null : _update,
  );
}
