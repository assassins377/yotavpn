import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:phosphor_icons/phosphor_icons.dart' show PhosphorIconsRegular;

import '../config/app_settings.dart';
import '../config/route_catalog.dart';
import '../config/route_conflicts.dart';
import '../config/route_exchange.dart';
import '../config/route_preview.dart';
import '../config/route_rule.dart';
import '../profiles/profile_store.dart' show ProfileStorageException;
import 'android_apps_dialog.dart';
import 'app_state.dart';

enum RouteListFilter { all, vpn, direct, block, disabled }

/// Virtualized rule list. Building thousands of rows stays off the first frame.
class RouteRuleList extends StatelessWidget {
  const RouteRuleList({
    super.key,
    required this.rules,
    this.query = '',
    this.filter = RouteListFilter.all,
    this.onToggle,
    this.onEdit,
    this.onCopy,
    this.onDelete,
    this.onUp,
    this.onDown,
    this.unsupported,
  });

  final List<RouteRule> rules;
  final String query;
  final RouteListFilter filter;
  final ValueChanged<RouteRule>? onToggle;
  final ValueChanged<RouteRule>? onEdit;
  final ValueChanged<RouteRule>? onCopy;
  final ValueChanged<RouteRule>? onDelete;
  final ValueChanged<RouteRule>? onUp;
  final ValueChanged<RouteRule>? onDown;
  final bool Function(RouteCondition condition)? unsupported;

  @override
  Widget build(BuildContext context) {
    final visible = [
      for (final rule in rules)
        if (_visible(rule)) rule,
    ];
    if (visible.isEmpty) {
      return const Center(child: Text('Правил пока нет.'));
    }
    return ListView.builder(
      itemCount: visible.length,
      itemBuilder: (context, index) {
        final rule = visible[index];
        final hidden = unsupported?.call(rule.condition) ?? false;
        return ListTile(
          key: ValueKey(rule.id),
          title: Text(rule.name),
          subtitle: Text(
            '${rule.condition.label} · ${rule.action.label}'
            '${rule.values.isEmpty ? '' : ' · ${rule.values.take(3).join(', ')}'}'
            '${hidden ? ' · на этой платформе не применяется' : ''}',
          ),
          leading: Switch(
            value: rule.enabled,
            onChanged: onToggle == null ? null : (_) => onToggle!(rule),
          ),
          trailing: PopupMenuButton<String>(
            tooltip: 'Действия с правилом',
            onSelected: (action) {
              switch (action) {
                case 'edit':
                  onEdit?.call(rule);
                case 'copy':
                  onCopy?.call(rule);
                case 'delete':
                  onDelete?.call(rule);
                case 'up':
                  onUp?.call(rule);
                case 'down':
                  onDown?.call(rule);
              }
            },
            itemBuilder: (context) => const [
              PopupMenuItem(value: 'edit', child: Text('Изменить')),
              PopupMenuItem(value: 'copy', child: Text('Копировать')),
              PopupMenuItem(value: 'up', child: Text('Выше')),
              PopupMenuItem(value: 'down', child: Text('Ниже')),
              PopupMenuItem(value: 'delete', child: Text('Удалить')),
            ],
          ),
        );
      },
    );
  }

  bool _visible(RouteRule rule) {
    switch (filter) {
      case RouteListFilter.vpn:
        if (rule.action != RouteAction.vpn) return false;
      case RouteListFilter.direct:
        if (rule.action != RouteAction.direct) return false;
      case RouteListFilter.block:
        if (rule.action != RouteAction.block) return false;
      case RouteListFilter.disabled:
        if (rule.enabled) return false;
      case RouteListFilter.all:
        break;
    }
    if (query.isEmpty) return true;
    final haystack = '${rule.name} ${rule.description} ${rule.values.join(' ')}'.toLowerCase();
    return haystack.contains(query);
  }
}

class RouteEditor extends StatefulWidget {
  const RouteEditor({super.key, required this.state, this.loadAndroidApps});

  final AppState state;
  final Future<List<AndroidApp>> Function()? loadAndroidApps;

  @override
  State<RouteEditor> createState() => _RouteEditorState();
}

class _RouteEditorState extends State<RouteEditor> {
  final _query = TextEditingController();
  var _filter = RouteListFilter.all;

  @override
  void dispose() {
    _query.dispose();
    super.dispose();
  }

  AppSettings get _settings => widget.state.settings;

  bool get _android => widget.state.isAndroid;
  bool get _windowsTun => widget.state.isWindows && _settings.mode == ConnectionMode.tun;
  bool get _linuxTun => !widget.state.isAndroid && !widget.state.isWindows && _settings.mode == ConnectionMode.tun;

  List<RouteCondition> get _conditions => editableConditions(
    android: _android,
    windowsTun: _windowsTun,
    linuxTun: _linuxTun,
  );

  bool _unsupported(RouteCondition condition) => !_conditions.contains(condition);

  Future<void> _save(AppSettings Function(AppSettings current) update) async {
    try {
      await widget.state.updateSettings(update);
    } on ProfileStorageException catch (error) {
      _note(error.message);
    }
  }

  void _note(String text) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(text)));
  }

  List<RouteRule> get _ordered {
    final rules = [..._settings.rules]..sort((a, b) {
      final byPriority = a.priority.compareTo(b.priority);
      return byPriority != 0 ? byPriority : a.id.compareTo(b.id);
    });
    return rules;
  }

  Future<void> _addOrEdit({RouteRule? existing}) async {
    final draft = await showDialog<RouteRule>(
      context: context,
      builder: (context) => _RuleDialog(
        existing: existing,
        conditions: _conditions,
        loadAndroidApps: widget.loadAndroidApps,
        windows: widget.state.isWindows,
      ),
    );
    if (draft == null) return;
    final wasLegacy = _settings.routeMode == RouteMode.legacy && _settings.rules.isEmpty && existing == null;
    await _save((current) {
      final rules = [
        for (final rule in current.rules)
          if (rule.id != draft.id) rule,
        draft,
      ];
      return current.copyWith(
        rules: rules,
        routeMode: wasLegacy ? RouteMode.exclusions : current.routeMode,
      );
    });
    if (wasLegacy) {
      _note('Режим переключён на «VPN с исключениями». Остальной трафик по-прежнему идёт через VPN.');
    }
  }

  Future<void> _delete(RouteRule rule) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Удалить правило?'),
        content: Text('«${rule.name}» будет удалено из списка. Это не меняет уже запущенный туннель.'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(context, false), child: const Text('Отмена')),
          TextButton(onPressed: () => Navigator.pop(context, true), child: const Text('Удалить')),
        ],
      ),
    );
    if (confirmed != true) return;
    await _save((current) => current.copyWith(rules: [for (final item in current.rules) if (item.id != rule.id) item]));
  }

  Future<void> _copy(RouteRule rule) async {
    var name = 'Копия: ${rule.name}';
    if (name.length > 80) name = name.substring(0, 80);
    final copy = RouteRule(
      id: newRouteRuleId(),
      name: name,
      enabled: rule.enabled,
      condition: rule.condition,
      values: rule.values,
      action: rule.action,
      priority: rule.priority + 1,
      description: rule.description,
    );
    await _save((current) => current.copyWith(rules: [...current.rules, copy]));
  }

  Future<void> _move(RouteRule rule, int delta) async {
    final ordered = [..._ordered];
    final index = ordered.indexWhere((item) => item.id == rule.id);
    final next = index + delta;
    if (index < 0 || next < 0 || next >= ordered.length) return;
    final moved = ordered.removeAt(index);
    ordered.insert(next, moved);
    await _save(
      (current) => current.copyWith(
        rules: [for (var i = 0; i < ordered.length; i++) ordered[i].copyWith(priority: (i + 1) * 10)],
      ),
    );
  }

  Future<void> _bulk() async {
    final text = await showDialog<String>(
      context: context,
      builder: (context) => const _TextDialog(
        title: 'Домены списком',
        hint: 'По одному домену в строке. Строка *.example.com берётся как домен и его поддомены.',
      ),
    );
    if (text == null) return;
    final accepted = <String>[];
    final rejected = <String>[];
    for (final raw in text.split(RegExp(r'\r?\n'))) {
      var line = raw.trim();
      if (line.isEmpty) continue;
      if (line.startsWith('*.')) line = line.substring(2);
      try {
        accepted.add(normalizeConditionValue(RouteCondition.domainSuffix, line));
      } on FormatException {
        rejected.add(raw.trim());
      }
    }
    if (accepted.isEmpty) {
      _note(rejected.isEmpty ? 'Строки не распознаны.' : 'Не принято: ${rejected.join(', ')}');
      return;
    }
    final chunks = <List<String>>[];
    for (var i = 0; i < accepted.length; i += 200) {
      final end = i + 200 > accepted.length ? accepted.length : i + 200;
      chunks.add(accepted.sublist(i, end));
    }
    final start = _ordered.isEmpty ? 10 : _ordered.last.priority + 10;
    final created = <RouteRule>[];
    for (var i = 0; i < chunks.length; i++) {
      created.add(
        RouteRule(
          id: newRouteRuleId(),
          name: chunks.length == 1 ? 'Домены списком' : 'Домены списком ${i + 1}',
          enabled: true,
          condition: RouteCondition.domainSuffix,
          values: chunks[i],
          action: RouteAction.direct,
          priority: start + i * 10,
        ),
      );
    }
    final wasLegacy = _settings.routeMode == RouteMode.legacy;
    await _save(
      (current) => current.copyWith(
        rules: [...current.rules, ...created],
        routeMode: wasLegacy ? RouteMode.exclusions : current.routeMode,
      ),
    );
    _note(
      rejected.isEmpty
          ? 'Добавлено доменов: ${accepted.length}.'
          : 'Добавлено доменов: ${accepted.length}. Не принято: ${rejected.join(', ')}',
    );
  }

  Future<void> _preview() async {
    await showDialog<void>(
      context: context,
      builder: (context) => _PreviewDialog(settings: _settings, android: _android, tun: _settings.mode == ConnectionMode.tun || _android),
    );
  }

  Future<void> _conflicts() async {
    final notes = [
      ...findSystemShadows(_settings, android: _android, windowsTun: _windowsTun),
      ...findRouteConflicts(_settings.rules),
    ];
    await showDialog<void>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Проверка правил'),
        content: SizedBox(
          width: 420,
          child: ListView(
            shrinkWrap: true,
            children: [for (final note in notes) ListTile(title: Text(note.message))],
          ),
        ),
        actions: [TextButton(onPressed: () => Navigator.pop(context), child: const Text('Закрыть'))],
      ),
    );
  }

  Future<void> _categories() async {
    await showDialog<void>(
      context: context,
      builder: (context) => _CategoryDialog(state: widget.state, onSave: _save),
    );
  }

  Future<void> _refresh() async {
    _note(await widget.state.refreshRuleSets());
  }

  Future<void> _export() async {
    final text = exportRoutes(
      mode: _settings.routeMode,
      customDefault: _settings.customDefault,
      rules: _settings.rules,
      categories: _settings.categories,
      ruDirect: _settings.ruDirect,
    );
    await Clipboard.setData(ClipboardData(text: text));
    _note('Правила скопированы. В тексте нет паролей, ключей и ссылок на серверы.');
  }

  Future<void> _import() async {
    final raw = await showDialog<String>(
      context: context,
      builder: (context) => const _TextDialog(
        title: 'Импорт правил',
        hint: 'Вставьте JSON правил YotaVPN. Команды и пути к файлам не выполняются.',
      ),
    );
    if (raw == null || !mounted) return;
    final RouteDocument document;
    try {
      document = parseRouteDocument(raw);
    } on RouteExchangeException catch (error) {
      _note(error.message);
      return;
    }
    final choice = await showDialog<String>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Как импортировать?'),
        content: Text(describeRouteDocument(document)),
        actions: [
          TextButton(onPressed: () => Navigator.pop(context), child: const Text('Отмена')),
          TextButton(onPressed: () => Navigator.pop(context, 'merge'), child: const Text('Объединить')),
          TextButton(onPressed: () => Navigator.pop(context, 'replace'), child: const Text('Заменить')),
        ],
      ),
    );
    if (choice == null) return;
    try {
      await _save((current) => choice == 'replace' ? _replace(current, document) : _merge(current, document));
      _note(choice == 'replace' ? 'Правила заменены.' : 'Правила объединены.');
    } on RouteExchangeException catch (error) {
      _note(error.message);
    }
  }

  AppSettings _replace(AppSettings current, RouteDocument document) => current.copyWith(
    routeMode: document.mode,
    customDefault: document.customDefault,
    rules: document.rules,
    categories: document.categories,
    ruDirect: document.ruDirect,
  );

  AppSettings _merge(AppSettings current, RouteDocument document) {
    final ids = current.rules.map((rule) => rule.id).toSet();
    final added = <RouteRule>[];
    for (final rule in document.rules) {
      if (ids.add(rule.id)) {
        added.add(rule);
        continue;
      }
      added.add(
        RouteRule(
          id: newRouteRuleId(),
          name: rule.name,
          enabled: rule.enabled,
          condition: rule.condition,
          values: rule.values,
          action: rule.action,
          priority: rule.priority,
          description: rule.description,
        ),
      );
    }
    if (current.rules.length + added.length > routeRuleLimit) {
      throw RouteExchangeException('После объединения правил будет больше 5000. Настройки не изменены.');
    }
    final categories = [...current.categories];
    for (final choice in document.categories) {
      final index = categories.indexWhere((item) => item.id == choice.id);
      if (index < 0) {
        categories.add(choice);
      } else {
        categories[index] = choice;
      }
    }
    final mode = current.routeMode == RouteMode.legacy && added.isNotEmpty ? RouteMode.exclusions : current.routeMode;
    return current.copyWith(
      routeMode: mode,
      rules: [...current.rules, ...added],
      categories: categories,
      ruDirect: current.ruDirect || document.ruDirect,
    );
  }

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: widget.state.settingsScreenListenable,
      builder: (context, _) {
        final settings = _settings;
        final shown = displayedRouteMode(
          mode: settings.routeMode,
          ruDirect: settings.ruDirect,
          hasDirectApps: settings.directAppPaths.isNotEmpty,
          androidExcept: settings.androidSplit == AndroidSplit.exceptSelected && settings.androidPackages.isNotEmpty,
        );
        final directDefault = shown == RouteMode.selected ||
            (shown == RouteMode.custom && settings.customDefault == RouteAction.direct);
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            if (widget.state.reconnectNeeded)
              const ListTile(
                leading: Icon(PhosphorIconsRegular.arrowsClockwise),
                title: Text('Изменения применятся после ручного переподключения. Туннель сам не перезапускается.'),
              ),
            if (settings.routeMode == RouteMode.all)
              const ListTile(
                title: Text('Сейчас включён режим «весь трафик через VPN». Правила сохраняются, но в конфиг не попадают.'),
              ),
            if (directDefault) const ListTile(title: Text(directDefaultWarning)),
            if (shown == RouteMode.custom && settings.customDefault == RouteAction.block)
              const ListTile(title: Text(blockDefaultWarning)),
            if (findSystemShadows(settings, android: _android, windowsTun: _windowsTun).isNotEmpty)
              const ListTile(
                leading: Icon(PhosphorIconsRegular.warningCircle),
                title: Text('Часть правил перекрыта системными. Откройте «Проверка правил», чтобы увидеть, какие именно.'),
              ),
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 8, 16, 0),
              child: Text(routePlatformNote(android: _android, tun: settings.mode == ConnectionMode.tun || _android, windows: widget.state.isWindows)),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 8, 16, 0),
              child: TextField(
                controller: _query,
                decoration: const InputDecoration(
                  prefixIcon: Icon(PhosphorIconsRegular.magnifyingGlass),
                  labelText: 'Поиск по названию или значению',
                ),
                onChanged: (_) => setState(() {}),
              ),
            ),
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 16),
              child: DropdownButton<RouteListFilter>(
                value: _filter,
                isExpanded: true,
                items: const [
                  DropdownMenuItem(value: RouteListFilter.all, child: Text('Все правила')),
                  DropdownMenuItem(value: RouteListFilter.vpn, child: Text('Через VPN')),
                  DropdownMenuItem(value: RouteListFilter.direct, child: Text('Напрямую')),
                  DropdownMenuItem(value: RouteListFilter.block, child: Text('Блокировать')),
                  DropdownMenuItem(value: RouteListFilter.disabled, child: Text('Выключенные')),
                ],
                onChanged: (value) {
                  if (value == null) return;
                  setState(() => _filter = value);
                },
              ),
            ),
            Expanded(
              child: RouteRuleList(
                rules: _ordered,
                query: _query.text.trim().toLowerCase(),
                filter: _filter,
                unsupported: _unsupported,
                onToggle: (rule) => _save((current) => current.copyWith(rules: [
                  for (final item in current.rules) if (item.id == rule.id) item.copyWith(enabled: !item.enabled) else item,
                ])),
                onEdit: (rule) => _addOrEdit(existing: rule),
                onCopy: _copy,
                onDelete: _delete,
                onUp: (rule) => _move(rule, -1),
                onDown: (rule) => _move(rule, 1),
              ),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(12, 8, 12, 12),
              child: Wrap(
                spacing: 8,
                runSpacing: 8,
                children: [
                  OutlinedButton.icon(
                    onPressed: () => _addOrEdit(),
                    icon: const Icon(PhosphorIconsRegular.plus),
                    label: const Text('Правило'),
                  ),
                  OutlinedButton(onPressed: _bulk, child: const Text('Домены списком')),
                  OutlinedButton(onPressed: _categories, child: const Text('Категории')),
                  OutlinedButton(onPressed: _conflicts, child: const Text('Конфликты')),
                  OutlinedButton(onPressed: _preview, child: const Text('Проверить маршрут')),
                  OutlinedButton(onPressed: _refresh, child: const Text('Обновить списки')),
                  OutlinedButton(onPressed: _export, child: const Text('Экспорт')),
                  OutlinedButton(onPressed: _import, child: const Text('Импорт')),
                ],
              ),
            ),
          ],
        );
      },
    );
  }
}

String routePlatformNote({required bool android, required bool tun, required bool windows}) {
  if (android) {
    return 'На Android приложения выбираются списком VpnService. Блокировка одного пакета недоступна.';
  }
  if (!tun) {
    return 'Системный прокси не выбирает программы и не обещает DNS у приложений, которые идут мимо него.';
  }
  if (windows) {
    return 'Программа Windows задаётся полным путём к .exe. Пробелы и буквы вне латиницы допустимы.';
  }
  return 'На Linux программа задаётся абсолютным путём. Правило работает в режиме TUN.';
}

class _TextDialog extends StatefulWidget {
  const _TextDialog({required this.title, required this.hint});

  final String title;
  final String hint;

  @override
  State<_TextDialog> createState() => _TextDialogState();
}

class _TextDialogState extends State<_TextDialog> {
  final _controller = TextEditingController();

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: Text(widget.title),
      content: TextField(controller: _controller, maxLines: 8, decoration: InputDecoration(hintText: widget.hint)),
      actions: [
        TextButton(onPressed: () => Navigator.pop(context), child: const Text('Отмена')),
        TextButton(onPressed: () => Navigator.pop(context, _controller.text), child: const Text('Продолжить')),
      ],
    );
  }
}

class _RuleDialog extends StatefulWidget {
  const _RuleDialog({
    required this.conditions,
    required this.windows,
    this.existing,
    this.loadAndroidApps,
  });

  final RouteRule? existing;
  final List<RouteCondition> conditions;
  final bool windows;
  final Future<List<AndroidApp>> Function()? loadAndroidApps;

  @override
  State<_RuleDialog> createState() => _RuleDialogState();
}

class _RuleDialogState extends State<_RuleDialog> {
  late final TextEditingController _name;
  late final TextEditingController _values;
  late final TextEditingController _description;
  late RouteCondition _condition;
  late RouteAction _action;
  String? _error;

  @override
  void initState() {
    super.initState();
    final existing = widget.existing;
    _name = TextEditingController(text: existing?.name ?? '');
    _values = TextEditingController(text: existing?.values.join('\n') ?? '');
    _description = TextEditingController(text: existing?.description ?? '');
    _condition = existing?.condition ?? widget.conditions.first;
    if (!widget.conditions.contains(_condition)) _condition = widget.conditions.first;
    _action = existing?.action ?? RouteAction.vpn;
  }

  @override
  void dispose() {
    _name.dispose();
    _values.dispose();
    _description.dispose();
    super.dispose();
  }

  Future<void> _pickApps() async {
    final load = widget.loadAndroidApps;
    if (load == null) return;
    final chosen = await showDialog<List<String>>(
      context: context,
      builder: (context) => AndroidAppsDialog(
        selected: _values.text.split(RegExp(r'\r?\n')).where((line) => line.trim().isNotEmpty).toList(),
        loadApps: load,
      ),
    );
    if (chosen == null) return;
    setState(() => _values.text = chosen.join('\n'));
  }

  void _submit() {
    final lines = _values.text.split(RegExp(r'\r?\n')).map((line) => line.trim()).where((line) => line.isNotEmpty).toList();
    try {
      final rule = RouteRule.parse({
        'id': widget.existing?.id ?? newRouteRuleId(),
        'name': _name.text,
        'enabled': widget.existing?.enabled ?? true,
        'condition': _condition.name,
        'values': _condition.needsValue ? lines : <String>[],
        'action': _action.name,
        'priority': widget.existing?.priority ?? 10,
        if (_description.text.trim().isNotEmpty) 'description': _description.text.trim(),
      });
      if (_condition == RouteCondition.androidPackage && _action == RouteAction.block) {
        setState(() => _error = 'Блокировка одного приложения Android недоступна.');
        return;
      }
      Navigator.pop(context, rule);
    } on FormatException catch (error) {
      setState(() => _error = error.message);
    }
  }

  @override
  Widget build(BuildContext context) {
    final actions = _condition == RouteCondition.androidPackage
        ? const [RouteAction.vpn, RouteAction.direct]
        : RouteAction.values;
    final action = actions.contains(_action) ? _action : actions.first;
    return AlertDialog(
      title: Text(widget.existing == null ? 'Новое правило' : 'Правило'),
      content: SizedBox(
        width: 420,
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              TextField(controller: _name, decoration: const InputDecoration(labelText: 'Название')),
              DropdownButton<RouteCondition>(
                value: _condition,
                isExpanded: true,
                items: [for (final condition in widget.conditions) DropdownMenuItem(value: condition, child: Text(condition.label))],
                onChanged: (value) {
                  if (value == null) return;
                  setState(() => _condition = value);
                },
              ),
              if (_condition.needsValue)
                TextField(
                  controller: _values,
                  maxLines: 4,
                  decoration: InputDecoration(
                    labelText: _condition == RouteCondition.ruleSet ? 'Идентификатор списка, по одному' : 'Значения, по одному в строке',
                  ),
                ),
              if (_condition == RouteCondition.androidPackage)
                Align(
                  alignment: Alignment.centerLeft,
                  child: TextButton(onPressed: _pickApps, child: const Text('Выбрать из установленных')),
                ),
              if (_condition == RouteCondition.windowsProcess && widget.windows)
                const Align(
                  alignment: Alignment.centerLeft,
                  child: Text('Полный путь, например C:\\Program Files\\App\\App.exe'),
                ),
              DropdownButton<RouteAction>(
                value: action,
                isExpanded: true,
                items: [for (final item in actions) DropdownMenuItem(value: item, child: Text(item.label))],
                onChanged: (value) {
                  if (value == null) return;
                  setState(() => _action = value);
                },
              ),
              TextField(controller: _description, decoration: const InputDecoration(labelText: 'Описание, необязательно')),
              if (_error != null) Text(_error!),
            ],
          ),
        ),
      ),
      actions: [
        TextButton(onPressed: () => Navigator.pop(context), child: const Text('Отмена')),
        TextButton(onPressed: _submit, child: const Text('Сохранить')),
      ],
    );
  }
}

class _PreviewDialog extends StatefulWidget {
  const _PreviewDialog({required this.settings, required this.android, required this.tun});

  final AppSettings settings;
  final bool android;
  final bool tun;

  @override
  State<_PreviewDialog> createState() => _PreviewDialogState();
}

class _PreviewDialogState extends State<_PreviewDialog> {
  final _query = TextEditingController();

  @override
  void dispose() {
    _query.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final preview = previewRoute(
      _query.text,
      mode: widget.settings.routeMode,
      customDefault: widget.settings.customDefault,
      enableIpv6: widget.settings.enableIpv6,
      android: widget.android,
      tun: widget.tun,
      rules: widget.settings.rules,
      ruDirect: widget.settings.ruDirect,
    );
    return AlertDialog(
      title: const Text('Проверить маршрут'),
      content: SizedBox(
        width: 420,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            TextField(
              controller: _query,
              decoration: const InputDecoration(labelText: 'Домен или IP-адрес'),
              onChanged: (_) => setState(() {}),
            ),
            const SizedBox(height: 12),
            Text('Действие: ${preview.action.label}'),
            Text('Правило: ${preview.ruleLabel}'),
            Text('Почему: ${preview.reason}'),
            Text('Приоритет: ${preview.priority?.toString() ?? 'не задан'}'),
            Text('Режим: ${preview.mode.label}'),
            Text(preview.limitation ?? 'Результат статический, ядро его не подтверждало.'),
            const Text('Внешний запрос не выполняется.'),
          ],
        ),
      ),
      actions: [TextButton(onPressed: () => Navigator.pop(context), child: const Text('Закрыть'))],
    );
  }
}

class _CategoryDialog extends StatelessWidget {
  const _CategoryDialog({required this.state, required this.onSave});

  final AppState state;
  final Future<void> Function(AppSettings Function(AppSettings current) update) onSave;

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: const Text('Категории'),
      content: SizedBox(
        width: 460,
        height: 420,
        child: ListenableBuilder(
          listenable: state.settingsScreenListenable,
          builder: (context, _) {
            final choices = {for (final choice in state.settings.categories) choice.id: choice};
            return ListView(
              shrinkWrap: true,
              children: [
                const Text(categoryOverlapNote),
                for (final category in routeCatalog)
                  if (category.id != ruleSetRu)
                    _CategoryTile(
                      category: category,
                      choice: choices[category.id],
                      updatedAt: _updated(category),
                      onChanged: (choice) {
                        final next = [
                          for (final item in state.settings.categories)
                            if (item.id != category.id) item,
                          choice,
                        ];
                        onSave((current) => current.copyWith(categories: next));
                      },
                    ),
              ],
            );
          },
        ),
      ),
      actions: [TextButton(onPressed: () => Navigator.pop(context), child: const Text('Закрыть'))],
    );
  }

  DateTime? _updated(RouteCategory category) {
    DateTime? latest;
    for (final source in category.sets) {
      final time = state.ruleSetUpdatedAt[source.tag];
      if (time == null) continue;
      if (latest == null || time.isAfter(latest)) latest = time;
    }
    return latest;
  }
}

class _CategoryTile extends StatelessWidget {
  const _CategoryTile({
    required this.category,
    required this.choice,
    required this.updatedAt,
    required this.onChanged,
  });

  final RouteCategory category;
  final CategoryChoice? choice;
  final DateTime? updatedAt;
  final ValueChanged<CategoryChoice> onChanged;

  @override
  Widget build(BuildContext context) {
    final enabled = choice?.enabled ?? false;
    final action = choice?.action ?? RouteAction.vpn;
    final when = updatedAt == null
        ? 'Время обновления появится после загрузки. Пока файла нет, маршрут на «напрямую» не подменяется.'
        : 'Обновлено: ${updatedAt!.toLocal()}';
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        SwitchListTile(
          contentPadding: EdgeInsets.zero,
          title: Text(category.title),
          subtitle: Text('${category.description}\n${category.sourceLabel}\n$when'),
          value: enabled,
          onChanged: (value) => onChanged(CategoryChoice(id: category.id, enabled: value, action: action)),
        ),
        DropdownButton<RouteAction>(
          value: action,
          items: [for (final item in RouteAction.values) DropdownMenuItem(value: item, child: Text(item.label))],
          onChanged: enabled
              ? (value) {
                  if (value == null) return;
                  onChanged(CategoryChoice(id: category.id, enabled: true, action: value));
                }
              : null,
        ),
      ],
    );
  }
}
