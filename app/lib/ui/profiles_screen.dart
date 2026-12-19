import 'package:material_ui/material_ui.dart';
import 'package:phosphor_icons/phosphor_icons.dart' show PhosphorIconsRegular;
import 'package:flutter/services.dart';

import '../profiles/link_parser.dart';
import '../profiles/profile_store.dart';
import '../profiles/subscription.dart';
import 'app_state.dart';
import 'subscriptions_screen.dart';

class ProfilesScreen extends StatelessWidget {
  const ProfilesScreen({super.key, required this.state});
  final AppState state;

  Future<void> _paste(BuildContext context) async {
    final data = await Clipboard.getData(Clipboard.kTextPlain);
    final text = data?.text ?? '';
    if (!context.mounted) return;
    await _import(context, text);
  }

  Future<void> _import(BuildContext context, String text) async {
    final messenger = ScaffoldMessenger.of(context);
    if (text.trim().isEmpty) {
      messenger.showSnackBar(
        const SnackBar(content: Text('Буфер обмена пуст')),
      );
      return;
    }
    final ParseResult r;
    try {
      r = await state.importText(text);
    } on ProfileStorageException catch (e) {
      if (context.mounted) {
        messenger.showSnackBar(
          SnackBar(
            content: Text(e.message),
            duration: const Duration(seconds: 10),
          ),
        );
      }
      return;
    }
    if (!context.mounted) return;
    final warning = state.storageWarning;
    final savedUnencrypted = state.saveWarning != null;
    if (r.errors.isEmpty) {
      messenger.showSnackBar(
        SnackBar(
          content: Text(
            !savedUnencrypted
                ? 'Добавлено профилей: ${r.profiles.length}'
                : 'Добавлено профилей: ${r.profiles.length}. ⚠ Пароли сохранены без шифрования: защищённое хранилище недоступно',
          ),
          backgroundColor: !savedUnencrypted
              ? null
              : Theme.of(context).colorScheme.errorContainer,
          duration: !savedUnencrypted
              ? const Duration(seconds: 4)
              : const Duration(seconds: 10),
        ),
      );
      return;
    }
    await showDialog<void>(
      context: context,
      builder: (c) => AlertDialog(
        title: const Text('Импорт ссылок'),
        content: SizedBox(
          width: double.maxFinite,
          child: ListView(
            shrinkWrap: true,
            children: [
              Text(manualImportSummary(r)),
              if (warning != null)
                Padding(
                  padding: const EdgeInsets.only(bottom: 12),
                  child: Text('⚠ $warning'),
                ),
              for (final e in r.errors)
                Padding(
                  padding: const EdgeInsets.only(bottom: 12),
                  child: SelectableText(
                    '№${e.index}  ${e.preview}\n${e.reason}',
                  ),
                ),
            ],
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(c),
            child: const Text('OK'),
          ),
        ],
      ),
    );
  }

  Future<void> _manual(BuildContext context) async {
    final ctrl = TextEditingController();
    final text = await showDialog<String>(
      context: context,
      builder: (c) => AlertDialog(
        title: const Text('Добавить ссылки'),
        content: TextField(
          controller: ctrl,
          maxLines: 6,
          decoration: const InputDecoration(
            hintText: 'vless:// hy2:// tuic:// ss:// trojan:// vmess:// — по одной на строку, или base64-подписка',
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(c),
            child: const Text('Отмена'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(c, ctrl.text),
            child: const Text('Добавить'),
          ),
        ],
      ),
    );
    if (text != null && context.mounted) await _import(context, text);
  }

  Future<void> _guarded(BuildContext context, Future<void> action) async {
    final messenger = ScaffoldMessenger.of(context);
    try {
      await action;
    } on ProfileStorageException catch (e) {
      if (context.mounted) {
        messenger.showSnackBar(SnackBar(content: Text(e.message)));
      }
    }
  }

  Future<void> _chooseDetour(BuildContext context, String id) async {
    final others = state.profiles.where((p) => p.id != id).toList();
    final choice = await showDialog<String>(
      context: context,
      builder: (c) => SimpleDialog(
        title: const Text('Через какой профиль (каскад)'),
        children: [
          SimpleDialogOption(
            onPressed: () => Navigator.pop(c, ''),
            child: const Text('Без каскада'),
          ),
          for (final o in others)
            SimpleDialogOption(
              onPressed: () => Navigator.pop(c, o.id),
              child: Text(o.name),
            ),
        ],
      ),
    );
    if (choice != null && context.mounted) {
      await _guarded(
        context,
        state.setDetour(id, choice.isEmpty ? null : choice),
      );
    }
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: state.profilesScreenListenable,
    builder: (context, _) {
      final loadError = state.profilesLoadError;
      // Adding/deleting is blocked while loading and after a failed load: saving
      // from an empty in-memory list would overwrite the stored profiles.
      final loading = state.isLoadingProfiles || loadError != null;
      final warning = state.storageWarning;
      return Scaffold(
        body: Column(
          children: [
            if (loadError != null && !state.isLoadingProfiles)
              _LoadErrorBanner(
                message: loadError,
                onRetry: state.retryLoadProfiles,
              ),
            if (warning != null) _StorageWarningBanner(message: warning),
            Align(
              alignment: Alignment.centerLeft,
              child: TextButton.icon(
                icon: const Icon(PhosphorIconsRegular.rssSimple),
                label: const Text('Подписки'),
                onPressed: () => Navigator.of(context).push(
                  MaterialPageRoute<void>(
                    builder: (_) => SubscriptionsScreen(state: state),
                  ),
                ),
              ),
            ),
            Expanded(child: _body(context, loading)),
          ],
        ),
        floatingActionButton: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.end,
          children: [
            FloatingActionButton.small(
              heroTag: 'manual',
              onPressed: loading ? null : () => _manual(context),
              tooltip: 'Ввести вручную',
              child: const Icon(PhosphorIconsRegular.pencilSimple),
            ),
            const SizedBox(height: 12),
            FloatingActionButton.extended(
              heroTag: 'paste',
              onPressed: loading ? null : () => _paste(context),
              icon: const Icon(PhosphorIconsRegular.clipboardText),
              label: const Text('Вставить'),
            ),
          ],
        ),
      );
    },
  );

  Widget _body(BuildContext context, bool loading) {
    if (state.isLoadingProfiles) {
      return const Center(
        child: CircularProgressIndicator(key: Key('profiles-loading')),
      );
    }
    if (state.hasProfilesLoadError) return const SizedBox.shrink();
    if (state.profiles.isEmpty) {
      return const Center(
        child: Text(
          'Профилей пока нет.\nСкопируйте ссылку и нажмите «Вставить».',
          textAlign: TextAlign.center,
        ),
      );
    }
    return ListView(
      children: [
        for (final p in state.profiles)
          ListTile(
            leading: Icon(
              p.id == state.selected?.id
                  ? PhosphorIconsRegular.radioButton
                  : PhosphorIconsRegular.circle,
            ),
            title: Text(p.name),
            subtitle: Text(
              [
                '${p.protocolLabel} • ${p.displayAddress}',
                if (p.detourId != null)
                  'через ${state.profiles.where((o) => o.id == p.detourId).map((o) => o.name).firstOrNull ?? '?'}',
                // Connected through another profile: this one applies after reconnecting.
                if (state.isActive && p.id == state.activeProfile?.id)
                  'Подключено',
              ].join('\n'),
            ),
            onTap: () => _guarded(context, state.select(p.id)),
            trailing: PopupMenuButton<String>(
              icon: const Icon(PhosphorIconsRegular.dotsThreeVertical),
              onSelected: (v) {
                if (v == 'delete') _guarded(context, state.deleteProfile(p.id));
                if (v == 'detour') _chooseDetour(context, p.id);
              },
              itemBuilder: (_) => const [
                PopupMenuItem(value: 'detour', child: Text('Каскад…')),
                PopupMenuItem(value: 'delete', child: Text('Удалить')),
              ],
            ),
          ),
      ],
    );
  }
}

/// Shown when stored profiles could not be read: nothing can be changed until
/// a retry succeeds.
class _LoadErrorBanner extends StatelessWidget {
  const _LoadErrorBanner({required this.message, required this.onRetry});
  final String message;
  final VoidCallback onRetry;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Material(
      key: const Key('profiles-load-error'),
      color: scheme.errorContainer,
      child: Padding(
        padding: const EdgeInsets.all(12),
        child: Row(
          children: [
            Icon(
              PhosphorIconsRegular.warningCircle,
              color: scheme.onErrorContainer,
            ),
            const SizedBox(width: 12),
            Expanded(
              child: Text(
                'Не удалось загрузить сохранённые профили. Добавление и удаление отключены, чтобы не потерять данные.\n$message',
                style: TextStyle(color: scheme.onErrorContainer),
              ),
            ),
            TextButton(
              key: const Key('profiles-retry'),
              onPressed: onRetry,
              child: const Text('Повторить'),
            ),
          ],
        ),
      ),
    );
  }
}

/// Persistent warning shown while credentials could not use secure storage.
class _StorageWarningBanner extends StatelessWidget {
  const _StorageWarningBanner({required this.message});
  final String message;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Material(
      key: const Key('storage-warning'),
      color: scheme.errorContainer,
      child: Padding(
        padding: const EdgeInsets.all(12),
        child: Row(
          children: [
            Icon(PhosphorIconsRegular.warning, color: scheme.onErrorContainer),
            const SizedBox(width: 12),
            Expanded(
              child: Text(
                'Защищённое хранилище недоступно: пароли профилей могут храниться без шифрования.\n$message',
                style: TextStyle(color: scheme.onErrorContainer),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
