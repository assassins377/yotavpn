import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';

import 'app_state.dart';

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
      messenger.showSnackBar(const SnackBar(content: Text('Буфер обмена пуст')));
      return;
    }
    final r = await state.importText(text);
    if (!context.mounted) return;
    if (r.errors.isEmpty) {
      messenger.showSnackBar(SnackBar(content: Text('Добавлено профилей: ${r.profiles.length}')));
      return;
    }
    await showDialog<void>(
      context: context,
      builder: (c) => AlertDialog(
        title: Text('Добавлено: ${r.profiles.length}, не принято: ${r.errors.length}'),
        content: SizedBox(
          width: double.maxFinite,
          child: ListView(
            shrinkWrap: true,
            children: [
              for (final e in r.errors)
                Padding(
                  padding: const EdgeInsets.only(bottom: 12),
                  child: SelectableText('№${e.index}  ${e.preview}\n${e.reason}'),
                ),
            ],
          ),
        ),
        actions: [TextButton(onPressed: () => Navigator.pop(c), child: const Text('OK'))],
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
          TextButton(onPressed: () => Navigator.pop(c), child: const Text('Отмена')),
          FilledButton(onPressed: () => Navigator.pop(c, ctrl.text), child: const Text('Добавить')),
        ],
      ),
    );
    if (text != null && context.mounted) await _import(context, text);
  }

  Future<void> _chooseDetour(BuildContext context, String id) async {
    final others = state.profiles.where((p) => p.id != id).toList();
    final choice = await showDialog<String>(
      context: context,
      builder: (c) => SimpleDialog(
        title: const Text('Через какой профиль (каскад)'),
        children: [
          SimpleDialogOption(onPressed: () => Navigator.pop(c, ''), child: const Text('Без каскада')),
          for (final o in others) SimpleDialogOption(onPressed: () => Navigator.pop(c, o.id), child: Text(o.name)),
        ],
      ),
    );
    if (choice != null) await state.setDetour(id, choice.isEmpty ? null : choice);
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      body: state.profiles.isEmpty
          ? const Center(
              child: Text('Профилей пока нет.\nСкопируйте ссылку и нажмите «Вставить».', textAlign: TextAlign.center),
            )
          : ListView(
              children: [
                for (final p in state.profiles)
                  ListTile(
                    leading: Icon(p.id == state.selected?.id ? Icons.radio_button_checked : Icons.radio_button_off),
                    title: Text(p.name),
                    subtitle: Text(
                      [
                        '${p.protocolLabel} • ${p.displayAddress}',
                        if (p.detourId != null)
                          'через ${state.profiles.where((o) => o.id == p.detourId).map((o) => o.name).firstOrNull ?? '?'}',
                      ].join('\n'),
                    ),
                    onTap: () => state.select(p.id),
                    trailing: PopupMenuButton<String>(
                      onSelected: (v) {
                        if (v == 'delete') state.deleteProfile(p.id);
                        if (v == 'detour') _chooseDetour(context, p.id);
                      },
                      itemBuilder: (_) => const [
                        PopupMenuItem(value: 'detour', child: Text('Каскад…')),
                        PopupMenuItem(value: 'delete', child: Text('Удалить')),
                      ],
                    ),
                  ),
              ],
            ),
      floatingActionButton: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.end,
        children: [
          FloatingActionButton.small(
            heroTag: 'manual',
            onPressed: () => _manual(context),
            tooltip: 'Ввести вручную',
            child: const Icon(Icons.edit),
          ),
          const SizedBox(height: 12),
          FloatingActionButton.extended(
            heroTag: 'paste',
            onPressed: () => _paste(context),
            icon: const Icon(Icons.content_paste),
            label: const Text('Вставить'),
          ),
        ],
      ),
    );
  }
}
