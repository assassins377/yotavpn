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
    if (result == null || !context.mounted) return;
    String? id;
    await _run(context, () async {
      id = await state.addSubscription(result);
    });
    if (id != null && context.mounted) await _afterRefresh(context, id!);
  }

  Future<void> _refresh(BuildContext context, String id) async {
    await _run(context, () => state.refreshSubscription(id));
    if (context.mounted) await _afterRefresh(context, id);
  }

  Future<void> _afterRefresh(BuildContext context, String id) async {
    final pending = state.pendingSubscription(id);
    if (pending != null) {
      final apply = await _confirmPartial(context, pending);
      if (!context.mounted) return;
      if (apply) {
        await _run(context, () async {
          final result = await state.applyPendingSubscription(id, pending);
          if (!context.mounted) return;
          if (result == null) {
            ScaffoldMessenger.of(context).showSnackBar(
              const SnackBar(content: Text('Подписка уже изменилась. Обновите список ещё раз.')),
            );
            return;
          }
          _showSummary(context, result.summary);
        });
      } else {
        state.discardPendingSubscription(id, pending);
      }
      return;
    }
    final error = state.subscriptionErrors[id];
    if (error != null) {
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(error)));
      return;
    }
    final done = state.lastSubscriptionImport(id);
    if (done != null) _showSummary(context, done.summary);
  }

  Future<bool> _confirmPartial(BuildContext context, SubscriptionImport plan) async {
    final choice = await showDialog<bool>(
      context: context,
      builder: (dialog) => AlertDialog(
        title: const Text('Подписка разобрана не полностью'),
        content: SizedBox(
          width: double.maxFinite,
          child: ListView(
            shrinkWrap: true,
            children: [
              Text('${plan.summary}\n\nРабочие профили можно сохранить. Остальные ссылки пропущены.'),
              for (final error in plan.errors.take(30))
                Padding(
                  padding: const EdgeInsets.only(top: 12),
                  child: SelectableText('№${error.index}  ${error.preview}\n${error.reason}'),
                ),
            ],
          ),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(dialog, false), child: const Text('Оставить как было')),
          FilledButton(onPressed: () => Navigator.pop(dialog, true), child: const Text('Сохранить рабочие')),
        ],
      ),
    );
    return choice == true;
  }

  void _showSummary(BuildContext context, String summary) {
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(summary)));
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
                            title: Text(source.displayName),
                            subtitle: Text(_status(context, source)),
                            trailing: Row(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                IconButton(
                                  tooltip: 'Обновить подписку',
                                  onPressed: state.updatingSubscriptions.contains(source.id)
                                      ? null
                                      : () => _refresh(context, source.id),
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
                          Padding(
                            padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                DropdownButton<SubscriptionInterval>(
                                  isExpanded: true,
                                  value: source.refreshInterval,
                                  items: [
                                    for (final interval in SubscriptionInterval.values)
                                      DropdownMenuItem(value: interval, child: Text(interval.label)),
                                  ],
                                  onChanged: (interval) {
                                    if (interval == null) return;
                                    _run(context, () => state.setSubscriptionInterval(source.id, interval));
                                  },
                                ),
                                const Text(
                                  'Проверка раз в 15 минут и только пока приложение открыто. '
                                  'Закрытое окно на Android, Windows и Linux подписку не обновляет. '
                                  'После ошибки следующая попытка ждёт дольше.',
                                ),
                                const SizedBox(height: 8),
                                Align(
                                  alignment: Alignment.centerLeft,
                                  child: TextButton(
                                    onPressed: () => state.checkSubscription(source.id),
                                    child: const Text('Проверить серверы'),
                                  ),
                                ),
                                ..._details(context, source),
                              ],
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

  List<Widget> _details(BuildContext context, ProfileSubscription source) {
    final servers = state.profiles.where((profile) => profile.subscriptionId == source.id).length;
    final next = source.nextUpdateAt?.toLocal();
    final lines = <String>[
      'Серверов: $servers',
      if (source.usedBytes != null) 'Использовано: ${formatTraffic(source.usedBytes!)}',
      if (source.totalBytes == 0) 'Лимит: без ограничения',
      if (source.totalBytes != null && source.totalBytes! > 0) 'Лимит: ${formatTraffic(source.totalBytes!)}',
      if (source.remainingBytes != null) 'Осталось: ${formatTraffic(source.remainingBytes!)}',
      if (source.expireAt != null) 'Действует до ${_when(context, source.expireAt!.toLocal())}',
      if (!source.autoRefresh) 'Следующее обновление: выключено',
      if (source.autoRefresh && next != null) 'Следующее обновление: ${_when(context, next)}',
      if (source.autoRefresh && next == null) 'Следующее обновление: при ближайшей проверке',
    ];
    return [
      for (final line in lines) Text(line),
      if (source.supportUrl != null) SelectableText('Поддержка: ${source.supportUrl}'),
      if (source.webPageUrl != null) SelectableText('Страница: ${source.webPageUrl}'),
    ];
  }

  String _when(BuildContext context, DateTime value) {
    final localization = MaterialLocalizations.of(context);
    return '${localization.formatShortDate(value)} ${localization.formatTimeOfDay(TimeOfDay.fromDateTime(value))}';
  }

  String _status(BuildContext context, ProfileSubscription source) {
    if (state.updatingSubscriptions.contains(source.id)) return 'Обновление…';
    final error = state.subscriptionErrors[source.id];
    if (error != null) return error;
    final updated = source.lastUpdated?.toLocal();
    if (updated == null) return 'Ожидает первого обновления';
    return 'Обновлено ${_when(context, updated)}';
  }
}
