import 'package:material_ui/material_ui.dart';

import 'app_state.dart';

class LogsScreen extends StatelessWidget {
  const LogsScreen({super.key, required this.state});
  final AppState state;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final logs = state.logs.reversed.toList();
    return Scaffold(
      body: logs.isEmpty
          ? const Center(child: Text('Логов пока нет'))
          : ListView.builder(
              itemCount: logs.length,
              itemBuilder: (_, i) {
                final l = logs[i];
                final isErr = l.level == 'error' || l.level == 'fatal' || l.level == 'panic';
                final t = l.time;
                final ts =
                    '${t.hour.toString().padLeft(2, '0')}:${t.minute.toString().padLeft(2, '0')}:${t.second.toString().padLeft(2, '0')}';
                return Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 2),
                  child: Text(
                    '$ts ${l.level.toUpperCase()} ${l.message}',
                    style: TextStyle(fontFamily: 'monospace', fontSize: 12, color: isErr ? scheme.error : null),
                  ),
                );
              },
            ),
      floatingActionButton: FloatingActionButton.small(
        onPressed: state.clearLogs,
        tooltip: 'Очистить',
        child: const Icon(Icons.delete_sweep),
      ),
    );
  }
}
