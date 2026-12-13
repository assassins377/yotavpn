import 'package:material_ui/material_ui.dart';
import 'package:phosphor_icons/phosphor_icons.dart' show PhosphorIconsRegular;

import '../config/app_settings.dart';

class RunningAppsDialog extends StatefulWidget {
  const RunningAppsDialog({super.key, required this.selected, required this.loadPaths});

  final List<String> selected;
  final Future<List<String>> Function() loadPaths;

  @override
  State<RunningAppsDialog> createState() => _RunningAppsDialogState();
}

class _RunningAppsDialogState extends State<RunningAppsDialog> {
  late Future<List<String>> _paths = _load();
  var _filter = '';

  String _name(String path) => path.split(r'\').last;

  Future<List<String>> _load() async {
    final seen = widget.selected.map((path) => path.toLowerCase()).toSet();
    final paths = (await widget.loadPaths())
        .where((path) => isWindowsExecutablePath(path) && seen.add(path.toLowerCase()))
        .toList();
    paths.sort((a, b) {
      final byName = _name(a).toLowerCase().compareTo(_name(b).toLowerCase());
      return byName == 0 ? a.toLowerCase().compareTo(b.toLowerCase()) : byName;
    });
    return paths;
  }

  void _refresh() => setState(() => _paths = _load());

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: const Text('Запущенные приложения'),
      content: SizedBox(
        width: 540,
        height: 350,
        child: Column(
          children: [
            TextField(
              autofocus: true,
              decoration: const InputDecoration(
                prefixIcon: Icon(PhosphorIconsRegular.magnifyingGlass),
                labelText: 'Поиск по имени или пути',
              ),
              onChanged: (value) => setState(() => _filter = value.trim().toLowerCase()),
            ),
            const SizedBox(height: 8),
            Expanded(
              child: FutureBuilder<List<String>>(
                future: _paths,
                builder: (context, snapshot) {
                  if (snapshot.connectionState != ConnectionState.done) {
                    return const Center(child: CircularProgressIndicator());
                  }
                  if (snapshot.hasError) {
                    return const Center(child: Text('Не удалось получить список запущенных приложений.'));
                  }
                  final paths = snapshot.requireData;
                  final visible = paths.where((path) => path.toLowerCase().contains(_filter)).toList();
                  if (visible.isEmpty) {
                    return Center(
                      child: Text(paths.isEmpty ? 'Нет доступных приложений для добавления.' : 'Совпадений нет.'),
                    );
                  }
                  return ListView.builder(
                    itemCount: visible.length,
                    itemBuilder: (context, index) {
                      final path = visible[index];
                      return ListTile(
                        title: Text(_name(path)),
                        subtitle: Text(path),
                        onTap: () => Navigator.pop(context, path),
                      );
                    },
                  );
                },
              ),
            ),
          ],
        ),
      ),
      actions: [
        TextButton(onPressed: _refresh, child: const Text('Обновить')),
        TextButton(onPressed: () => Navigator.pop(context), child: const Text('Отмена')),
      ],
    );
  }
}
