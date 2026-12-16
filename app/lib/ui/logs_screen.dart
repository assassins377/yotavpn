import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:phosphor_icons/phosphor_icons.dart' show PhosphorIconsRegular;

import '../core/core_service.dart';
import 'app_state.dart';
import 'app_theme.dart';

class LogsScreen extends StatelessWidget {
  const LogsScreen({super.key, required this.state});
  final AppState state;

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: state.logsListenable,
    builder: (context, _) {
      final st = StatusColors.of(context);
      final logs = state.logs.reversed.toList();
      return Scaffold(
        backgroundColor: st.logBackground,
        body: logs.isEmpty
            ? const Center(child: Text('Логов пока нет'))
            : ListView.builder(
                itemCount: logs.length,
                itemBuilder: (_, i) {
                  final l = logs[i];
                  final isErr =
                      l.level == 'error' ||
                      l.level == 'fatal' ||
                      l.level == 'panic';
                  final isWarn = l.level == 'warn' || l.level == 'warning';
                  return Padding(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 12,
                      vertical: 2,
                    ),
                    child: Text(
                      l.format(),
                      style: TextStyle(
                        fontFamily: 'monospace',
                        fontSize: 12,
                        color: isErr
                            ? st.logError
                            : isWarn
                            ? st.logWarn
                            : st.logText,
                      ),
                    ),
                  );
                },
              ),
        floatingActionButton: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            FloatingActionButton.small(
              heroTag: 'copy-logs',
              onPressed: logs.isEmpty ? null : () => _copy(context),
              tooltip: 'Скопировать логи',
              child: const Icon(PhosphorIconsRegular.copy),
            ),
            const SizedBox(height: 8),
            FloatingActionButton.small(
              heroTag: 'clear-logs',
              onPressed: state.clearLogs,
              tooltip: 'Очистить',
              child: const Icon(PhosphorIconsRegular.trash),
            ),
          ],
        ),
      );
    },
  );

  Future<void> _copy(BuildContext context) async {
    await Clipboard.setData(ClipboardData(text: logsAsText(state.logs)));
    if (!context.mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text('Скопировано строк: ${state.logs.length}')),
    );
  }
}

/// Plain-text log dump (oldest first) for pasting into a chat.
String logsAsText(Iterable<CoreLogLine> logs) =>
    logs.map((l) => l.format()).join('\n');
