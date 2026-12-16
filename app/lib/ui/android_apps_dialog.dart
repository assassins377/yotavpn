import 'package:material_ui/material_ui.dart';
import 'package:phosphor_icons/phosphor_icons.dart' show PhosphorIconsRegular;

import '../config/app_settings.dart';

class AndroidApp {
  const AndroidApp({required this.packageName, required this.label});

  final String packageName;
  final String label;
}

/// Multi-select of launchable Android packages. Returns the checked package names.
class AndroidAppsDialog extends StatefulWidget {
  const AndroidAppsDialog({
    super.key,
    required this.selected,
    required this.loadApps,
  });

  final List<String> selected;
  final Future<List<AndroidApp>> Function() loadApps;

  @override
  State<AndroidAppsDialog> createState() => _AndroidAppsDialogState();
}

class _AndroidAppsDialogState extends State<AndroidAppsDialog> {
  late final Future<List<AndroidApp>> _apps = _load();
  late final Set<String> _checked = widget.selected.toSet();
  var _filter = '';

  Future<List<AndroidApp>> _load() async {
    final apps = (await widget.loadApps())
        .where((app) => isAndroidPackageName(app.packageName))
        .toList();
    final seen = <String>{};
    apps.retainWhere((app) => seen.add(app.packageName));
    apps.sort((a, b) {
      final byLabel = a.label.toLowerCase().compareTo(b.label.toLowerCase());
      return byLabel == 0 ? a.packageName.compareTo(b.packageName) : byLabel;
    });
    return apps;
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: const Text('Приложения'),
      content: SizedBox(
        width: 420,
        height: 360,
        child: Column(
          children: [
            TextField(
              autofocus: true,
              decoration: const InputDecoration(
                prefixIcon: Icon(PhosphorIconsRegular.magnifyingGlass),
                labelText: 'Поиск по названию или пакету',
              ),
              onChanged: (value) =>
                  setState(() => _filter = value.trim().toLowerCase()),
            ),
            const SizedBox(height: 8),
            Expanded(
              child: FutureBuilder<List<AndroidApp>>(
                future: _apps,
                builder: (context, snapshot) {
                  if (snapshot.connectionState != ConnectionState.done) {
                    return const Center(child: CircularProgressIndicator());
                  }
                  if (snapshot.hasError) {
                    return const Center(
                      child: Text('Не удалось получить список приложений.'),
                    );
                  }
                  final apps = snapshot.requireData;
                  final visible = apps.where((app) {
                    return app.label.toLowerCase().contains(_filter) ||
                        app.packageName.toLowerCase().contains(_filter);
                  }).toList();
                  if (visible.isEmpty) {
                    return Center(
                      child: Text(
                        apps.isEmpty
                            ? 'Нет приложений с ярлыком.'
                            : 'Совпадений нет.',
                      ),
                    );
                  }
                  return ListView.builder(
                    itemCount: visible.length,
                    itemBuilder: (context, index) {
                      final app = visible[index];
                      return CheckboxListTile(
                        value: _checked.contains(app.packageName),
                        title: Text(
                          app.label.isEmpty ? app.packageName : app.label,
                        ),
                        subtitle: Text(app.packageName),
                        onChanged: (value) => setState(() {
                          if (value ?? false) {
                            _checked.add(app.packageName);
                          } else {
                            _checked.remove(app.packageName);
                          }
                        }),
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
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: const Text('Отмена'),
        ),
        FilledButton(
          onPressed: () => Navigator.pop(context, _checked.toList()),
          child: const Text('Готово'),
        ),
      ],
    );
  }
}
