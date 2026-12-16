import 'package:material_ui/material_ui.dart';
import 'package:phosphor_icons/phosphor_icons.dart' show PhosphorIconsRegular;

import '../profiles/profile_store.dart' show ProfileStorageException;
import '../profiles/subscription.dart';
import 'app_state.dart';

class SubscriptionsScreen extends StatelessWidget {
  const SubscriptionsScreen({super.key, required this.state});
  final AppState state;

  Future<void> _run(
    BuildContext context,
    Future<void> Function() action,
  ) async {
    try {
      await action();
    } catch (error) {
      if (context.mounted) {
        final message = switch (error) {
          SubscriptionException(:final message) => message,
          ProfileStorageException(:final message) => message,
          _ => 'Не удалось сохранить изменения.',
        };
        ScaffoldMessenger.of(context)
            .showSnackBar(SnackBar(content: Text(message)));
      }
    }
  }

  Future<void> _add(BuildContext context) async {
    var url = '';
    final result = await showDialog<String>(
      context: context,
      builder: (dialog) => AlertDialog(
        title: const Text('Добавить подписку'),
        content: TextField(
          autofocus: true,
          keyboardType: TextInputType.url,
          autocorrect: false,
          enableSuggestions: false,
          onChanged: (value) => url = value,
          onSubmitted: (value) => Navigator.pop(dialog, value),
          decoration: const InputDecoration(labelText: 'HTTPS-ссылка'),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialog),
            child: const Text('Отмена'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(dialog, url),
            child: const Text('Добавить'),
          ),
        ],
      ),
    );
    if (result != null && context.mounted) {
      await _run(context, () => state.addSubscription(result));
    }
  }

  Future<void> _delete(BuildContext context, ProfileSubscription source) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialog) => AlertDialog(
        title: Text('Удалить подписку ${source.host}?'),
        content: const Text('Профили из этой подписки тоже будут удалены.'),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialog, false),
            child: const Text('Отмена'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(dialog, true),
            child: const Text('Удалить'),
          ),
        ],
      ),
    );
    if (confirmed == true && context.mounted) {
      await _run(context, () => state.deleteSubscription(source.id));
    }
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: state.subscriptionsListenable,
    builder: (context, _) {
      final failed =
          state.subscriptionsLoadFailed || state.hasProfilesLoadError;
      final locked = failed || state.isLoadingProfiles;
      return Scaffold(
        appBar: AppBar(title: const Text('Подписки')),
        body: locked
            ? Center(
                child: failed
                    ? TextButton(
                        onPressed: state.retryLoadProfiles,
                        child: const Text('Повторить загрузку подписок'),
                      )
                    : const CircularProgressIndicator(),
              )
            : ListView(
                padding: const EdgeInsets.fromLTRB(12, 12, 12, 96),
                children: [
                  if (state.subscriptions.isEmpty)
                    const ListTile(
                      title: Text('Добавьте HTTPS-ссылку на список профилей.'),
                    ),
                  for (final source in state.subscriptions)
                    Card(
                      child: Column(
                        children: [
                          ListTile(
                            title: Text(source.host),
                            subtitle: Text(_status(context, source)),
                            trailing: Row(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                IconButton(
                                  tooltip: 'Обновить подписку',
                                  onPressed:
                                      state.updatingSubscriptions.contains(
                                        source.id,
                                      )
                                      ? null
                                      : () => state.refreshSubscription(
                                          source.id,
                                        ),
                                  icon: const Icon(
                                    PhosphorIconsRegular.arrowClockwise,
                                  ),
                                ),
                                IconButton(
                                  tooltip: 'Удалить подписку',
                                  onPressed: () => _delete(context, source),
                                  icon: const Icon(PhosphorIconsRegular.trash),
                                ),
                              ],
                            ),
                          ),
                          SwitchListTile(
                            title: const Text('Автообновление'),
                            subtitle: const Text(
                              'Раз в сутки, пока приложение запущено',
                            ),
                            value: source.autoRefresh,
                            onChanged: (enabled) => _run(
                              context,
                              () => state.setSubscriptionAutoRefresh(
                                source.id,
                                enabled,
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
                ],
              ),
        floatingActionButton: FloatingActionButton.extended(
          onPressed: locked ? null : () => _add(context),
          icon: const Icon(PhosphorIconsRegular.plus),
          label: const Text('Подписка'),
        ),
      );
    },
  );

  String _status(BuildContext context, ProfileSubscription source) {
    if (state.updatingSubscriptions.contains(source.id)) return 'Обновление…';
    final error = state.subscriptionErrors[source.id];
    if (error != null) return error;
    final updated = source.lastUpdated?.toLocal();
    if (updated == null) return 'Ожидает первого обновления';
    final localization = MaterialLocalizations.of(context);
    return 'Обновлено ${localization.formatShortDate(updated)} · ${localization.formatTimeOfDay(TimeOfDay.fromDateTime(updated))}';
  }
}
