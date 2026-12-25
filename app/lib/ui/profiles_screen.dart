import 'package:material_ui/material_ui.dart';
import 'package:phosphor_icons/phosphor_icons.dart' show PhosphorIconsFill, PhosphorIconsRegular;
import 'package:qr_flutter/qr_flutter.dart';
import 'package:flutter/services.dart';

import '../profiles/link_parser.dart';
import '../profiles/profile.dart';
import '../profiles/profile_share.dart';
import '../profiles/profile_stats.dart';
import '../profiles/profile_store.dart';
import '../profiles/subscription.dart';
import 'app_state.dart';
import 'app_theme.dart';
import 'qr_scan_screen.dart';
import 'subscriptions_screen.dart';

class ProfilesScreen extends StatelessWidget {
  const ProfilesScreen({super.key, required this.state});
  final AppState state;

  Future<void> _scan(BuildContext context) async {
    final text = await Navigator.of(context).push<String>(
      MaterialPageRoute(builder: (_) => const QrScanScreen()),
    );
    if (text != null && context.mounted) await _import(context, text);
  }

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
            if (state.isAndroid)
              FloatingActionButton.small(
                heroTag: 'scan',
                tooltip: 'Сканировать QR',
                onPressed: loading ? null : () => _scan(context),
                child: const Icon(PhosphorIconsRegular.qrCode),
              ),
            if (state.isAndroid) const SizedBox(height: 12),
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
    return _ProfileBrowser(screen: this);
  }
}

enum _ProfileSort { name, delay, check }

enum _ProfileGrouping { subscription, custom, flat }

class _ProfileBrowser extends StatefulWidget {
  const _ProfileBrowser({required this.screen});

  final ProfilesScreen screen;

  @override
  State<_ProfileBrowser> createState() => _ProfileBrowserState();
}

class _ProfileBrowserState extends State<_ProfileBrowser> {
  final _search = TextEditingController();
  ProfileType? _protocol;
  _ProfileSort _sort = _ProfileSort.name;
  _ProfileGrouping _grouping = _ProfileGrouping.subscription;
  var _bulk = false;
  final _picked = <String>{};

  AppState get state => widget.screen.state;

  @override
  void dispose() {
    _search.dispose();
    super.dispose();
  }

  List<Profile> _visible() {
    final query = _search.text.trim().toLowerCase();
    final list = state.profiles.where((profile) {
      if (query.isNotEmpty && !profile.name.toLowerCase().contains(query)) return false;
      if (_protocol != null && profile.type != _protocol) return false;
      return true;
    }).toList();
    list.sort(_compare);
    return list;
  }

  int _compare(Profile a, Profile b) {
    if (a.favorite != b.favorite) return a.favorite ? -1 : 1;
    if (_sort == _ProfileSort.delay) {
      final byDelay = (a.delayMs ?? 1 << 30).compareTo(b.delayMs ?? 1 << 30);
      if (byDelay != 0) return byDelay;
    }
    if (_sort == _ProfileSort.check) {
      final byState = _checkRank(state.checkState(a)).compareTo(_checkRank(state.checkState(b)));
      if (byState != 0) return byState;
      final byDelay = (a.delayMs ?? 1 << 30).compareTo(b.delayMs ?? 1 << 30);
      if (byDelay != 0) return byDelay;
    }
    return a.name.toLowerCase().compareTo(b.name.toLowerCase());
  }

  String _checkedAt(Profile profile) {
    final at = profile.checkedAt?.toLocal();
    if (at == null) return '';
    final day = at.day.toString().padLeft(2, '0');
    final month = at.month.toString().padLeft(2, '0');
    final hour = at.hour.toString().padLeft(2, '0');
    final minute = at.minute.toString().padLeft(2, '0');
    return 'проверка $day.$month $hour:$minute';
  }

  String _subscriptionName(String? id) {
    if (id == null) return 'Без подписки';
    for (final source in state.subscriptions) {
      if (source.id == id) return source.displayName;
    }
    return 'Подписка';
  }

  Map<String, List<Profile>> _groups(List<Profile> profiles) {
    final groups = <String, List<Profile>>{};
    for (final profile in profiles) {
      final key = switch (_grouping) {
        _ProfileGrouping.subscription => _subscriptionName(profile.subscriptionId),
        _ProfileGrouping.custom => profile.customGroup.isEmpty ? 'Без группы' : profile.customGroup,
        _ProfileGrouping.flat => '',
      };
      (groups[key] ??= []).add(profile);
    }
    return groups;
  }

  Future<void> _edit(Profile profile) async {
    final name = TextEditingController(text: profile.name);
    final group = TextEditingController(text: profile.customGroup);
    final saved = await showDialog<bool>(
      context: context,
      builder: (dialog) => AlertDialog(
        title: const Text('Профиль'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            TextField(controller: name, decoration: const InputDecoration(labelText: 'Название')),
            TextField(controller: group, decoration: const InputDecoration(labelText: 'Своя группа')),
          ],
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(dialog, false), child: const Text('Отмена')),
          FilledButton(onPressed: () => Navigator.pop(dialog, true), child: const Text('Сохранить')),
        ],
      ),
    );
    final nextName = name.text.trim();
    final nextGroup = group.text.trim();
    name.dispose();
    group.dispose();
    if (saved != true || !mounted) return;
    await widget.screen._guarded(
      context,
      state.updateProfile(profile.id, name: nextName.isEmpty ? profile.name : nextName, customGroup: nextGroup),
    );
  }

  Future<void> _deletePicked() async {
    final count = _picked.length;
    if (count == 0) return;
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialog) => AlertDialog(
        title: Text('Удалить выбранные профили: $count?'),
        content: const Text('Это действие нельзя отменить.'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(dialog, false), child: const Text('Отмена')),
          FilledButton(onPressed: () => Navigator.pop(dialog, true), child: const Text('Удалить')),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;
    final ids = _picked.toList();
    await widget.screen._guarded(context, state.deleteProfiles(ids));
    if (mounted) setState(_picked.clear);
  }

  Future<void> _duplicates() async {
    final groups = duplicateProfileGroups(state.profiles);
    await showDialog<void>(
      context: context,
      builder: (dialog) => AlertDialog(
        title: Text(groups.isEmpty ? 'Дубликатов нет' : 'Похожие профили: ${groups.length}'),
        content: SizedBox(
          width: double.maxFinite,
          child: ListView(
            shrinkWrap: true,
            children: [
              const Text(
                'Совпадают параметры подключения, а не только адрес и порт. '
                'Профили разных подписок не объединяются: иначе обновление одной сотрёт другую.',
              ),
              for (final group in groups)
                Padding(
                  padding: const EdgeInsets.only(top: 12),
                  child: Text(group.map((profile) => '${profile.name} (${_subscriptionName(profile.subscriptionId)})').join('\n')),
                ),
            ],
          ),
        ),
        actions: [TextButton(onPressed: () => Navigator.pop(dialog), child: const Text('Закрыть'))],
      ),
    );
  }

  Future<void> _qr(Profile profile) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialog) => AlertDialog(
        title: const Text('QR-код содержит секрет'),
        content: const Text(
          'В коде будут пароль, UUID или ключ этого профиля. '
          'Не показывайте его и не отправляйте тем, кому не доверяете.',
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(dialog, false), child: const Text('Отмена')),
          FilledButton(onPressed: () => Navigator.pop(dialog, true), child: const Text('Показать')),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;
    final link = profileShareLink(profile);
    await showDialog<void>(
      context: context,
      builder: (dialog) => AlertDialog(
        title: Text(profile.name),
        content: SizedBox(width: 260, height: 280, child: _QrPreview(link: link)),
        actions: [TextButton(onPressed: () => Navigator.pop(dialog), child: const Text('Закрыть'))],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final profiles = _visible();
    final groups = _groups(profiles);
    return Column(
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(12, 0, 12, 0),
          child: Column(
            children: [
              TextField(
                controller: _search,
                decoration: const InputDecoration(
                  isDense: true,
                  hintText: 'Поиск по названию',
                  prefixIcon: Icon(PhosphorIconsRegular.magnifyingGlass),
                ),
                onChanged: (_) => setState(() {}),
              ),
              Wrap(
                spacing: 8,
                crossAxisAlignment: WrapCrossAlignment.center,
                children: [
                  DropdownButton<ProfileType?>(
                    value: _protocol,
                    items: [
                      const DropdownMenuItem(value: null, child: Text('Все протоколы')),
                      for (final type in ProfileType.values)
                        DropdownMenuItem(value: type, child: Text(_protocolName(type))),
                    ],
                    onChanged: (value) => setState(() => _protocol = value),
                  ),
                  DropdownButton<_ProfileSort>(
                    value: _sort,
                    items: const [
                      DropdownMenuItem(value: _ProfileSort.name, child: Text('По названию')),
                      DropdownMenuItem(value: _ProfileSort.delay, child: Text('По задержке')),
                      DropdownMenuItem(value: _ProfileSort.check, child: Text('По проверке')),
                    ],
                    onChanged: (value) {
                      if (value == null) return;
                      setState(() => _sort = value);
                    },
                  ),
                  DropdownButton<_ProfileGrouping>(
                    value: _grouping,
                    items: const [
                      DropdownMenuItem(value: _ProfileGrouping.subscription, child: Text('По подпискам')),
                      DropdownMenuItem(value: _ProfileGrouping.custom, child: Text('Свои группы')),
                      DropdownMenuItem(value: _ProfileGrouping.flat, child: Text('Списком')),
                    ],
                    onChanged: (value) {
                      if (value == null) return;
                      setState(() => _grouping = value);
                    },
                  ),
                  TextButton(onPressed: _duplicates, child: const Text('Дубликаты')),
                  TextButton(
                    onPressed: () => setState(() {
                      _bulk = !_bulk;
                      if (!_bulk) _picked.clear();
                    }),
                    child: Text(_bulk ? 'Готово' : 'Выбрать'),
                  ),
                  if (_bulk) ...[
                    TextButton(onPressed: _picked.isEmpty ? null : _deletePicked, child: const Text('Удалить выбранные')),
                    TextButton(
                      onPressed: _picked.isEmpty
                          ? null
                          : () => state.checkProfiles(state.profiles.where((profile) => _picked.contains(profile.id))),
                      child: const Text('Проверить выбранные'),
                    ),
                  ],
                  if (state.checkingServers) ...[
                    Text('Проверка ${state.checksDone} из ${state.checksTotal}', key: const Key('check-progress')),
                    TextButton(onPressed: state.cancelChecks, child: const Text('Отменить проверку')),
                  ],
                ],
              ),
            ],
          ),
        ),
        Expanded(child: profiles.isEmpty ? const Center(child: Text('Ничего не найдено.')) : _list(groups)),
      ],
    );
  }

  Widget _list(Map<String, List<Profile>> groups) {
    final rows = <Object>[
      for (final entry in groups.entries) ...[
        if (entry.key.isNotEmpty) entry,
        ...entry.value,
      ],
    ];
    Widget rowAt(int index) {
      final row = rows[index];
      if (row is MapEntry<String, List<Profile>>) return _header(row.key, row.value);
      return _tile(row as Profile);
    }

    // Short lists stay fully built so existing screens can find every row.
    // Long lists build only the visible rows.
    if (rows.length <= 40) return ListView(children: [for (var i = 0; i < rows.length; i++) rowAt(i)]);
    return ListView.builder(itemCount: rows.length, itemBuilder: (context, index) => rowAt(index));
  }

  Widget _header(String title, List<Profile> members) => Padding(
    padding: const EdgeInsets.fromLTRB(16, 12, 8, 0),
    child: Row(
      children: [
        Expanded(child: Text(title)),
        TextButton(
          onPressed: () => state.checkProfiles(members),
          child: Text(_grouping == _ProfileGrouping.subscription ? 'Проверить подписку' : 'Проверить группу'),
        ),
      ],
    ),
  );

  Widget _tile(Profile profile) {
    final picked = _picked.contains(profile.id);
    return ListTile(
      leading: _bulk
          ? Checkbox(
              value: picked,
              onChanged: (value) => setState(() {
                if (value ?? false) {
                  _picked.add(profile.id);
                } else {
                  _picked.remove(profile.id);
                }
              }),
            )
          : Icon(
              profile.id == state.selected?.id ? PhosphorIconsRegular.radioButton : PhosphorIconsRegular.circle,
              color: profile.id == state.selected?.id ? selectedProfileColor(Theme.of(context).brightness) : null,
            ),
      title: Text(profile.name),
      subtitle: Text(
        [
          '${profile.protocolLabel} • ${profile.displayAddress}',
          checkStateLabel(state.checkState(profile)),
          if (_checkedAt(profile).isNotEmpty) _checkedAt(profile),
          if (profile.delayMs != null) '${profile.delayMs} мс',
          if (profile.detourId != null)
            'через ${state.profiles.where((other) => other.id == profile.detourId).map((other) => other.name).firstOrNull ?? '?'}',
          if (state.isActive && profile.id == state.activeProfile?.id) 'Подключено',
        ].join('\n'),
      ),
      onTap: () {
        if (_bulk) {
          setState(() => picked ? _picked.remove(profile.id) : _picked.add(profile.id));
          return;
        }
        widget.screen._guarded(context, state.select(profile.id));
      },
      trailing: _bulk
          ? null
          : Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                IconButton(
                  tooltip: profile.favorite ? 'Убрать из избранного' : 'В избранное',
                  onPressed: () => widget.screen._guarded(
                    context,
                    state.updateProfile(profile.id, favorite: !profile.favorite),
                  ),
                  icon: Icon(
                    profile.favorite ? PhosphorIconsFill.star : PhosphorIconsRegular.star,
                    color: profile.favorite ? favoriteStarColor(Theme.of(context).brightness) : null,
                  ),
                ),
                PopupMenuButton<String>(
                  icon: const Icon(PhosphorIconsRegular.dotsThreeVertical),
                  onSelected: (value) {
                    if (value == 'edit') _edit(profile);
                    if (value == 'check') state.checkServer(profile.id);
                    if (value == 'copy') widget.screen._guarded(context, state.copyProfile(profile.id));
                    if (value == 'qr') _qr(profile);
                    if (value == 'detour') widget.screen._chooseDetour(context, profile.id);
                    if (value == 'delete') widget.screen._guarded(context, state.deleteProfile(profile.id));
                  },
                  itemBuilder: (_) => const [
                    PopupMenuItem(value: 'edit', child: Text('Изменить')),
                    PopupMenuItem(value: 'check', child: Text('Проверить')),
                    PopupMenuItem(value: 'copy', child: Text('Копировать')),
                    PopupMenuItem(value: 'qr', child: Text('QR-код')),
                    PopupMenuItem(value: 'detour', child: Text('Каскад…')),
                    PopupMenuItem(value: 'delete', child: Text('Удалить')),
                  ],
                ),
              ],
            ),
    );
  }
}

int _checkRank(ProfileCheckState value) => switch (value) {
  ProfileCheckState.available => 0,
  ProfileCheckState.stale => 1,
  ProfileCheckState.unchecked => 2,
  ProfileCheckState.checking => 2,
  ProfileCheckState.offline => 3,
  ProfileCheckState.timeout => 4,
  ProfileCheckState.unavailable => 5,
  ProfileCheckState.badConfig => 6,
  ProfileCheckState.blocked => 7,
};

String _protocolName(ProfileType type) => switch (type) {
  ProfileType.vless => 'VLESS',
  ProfileType.hysteria2 => 'Hysteria2',
  ProfileType.tuic => 'TUIC',
  ProfileType.shadowsocks => 'Shadowsocks',
  ProfileType.trojan => 'Trojan',
  ProfileType.vmess => 'VMess',
};

class _QrPreview extends StatelessWidget {
  const _QrPreview({required this.link});

  final String link;

  @override
  Widget build(BuildContext context) {
    if (link.length > 1500) {
      return const Text('Ссылка слишком длинная для QR-кода.');
    }
    return QrImageView(data: link, size: 240);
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
