import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:phosphor_icons/phosphor_icons.dart' show PhosphorIconsRegular;

import '../core/core_diagnostics.dart';
import '../core/routed_connection.dart';

class RoutesScreen extends StatefulWidget {
  const RoutesScreen({super.key, required this.diagnostics, this.editor});

  final CoreDiagnostics? diagnostics;

  /// Advanced rule editor. Null keeps the observation screen used by existing tests.
  final Widget? editor;

  @override
  State<RoutesScreen> createState() => _RoutesScreenState();
}

class _RoutesScreenState extends State<RoutesScreen> {
  static const _maxObserved = 200;
  Timer? _nextPoll;
  var _observed = <RoutedConnection>[];
  var _activeIds = <String>{};
  var _filter = '';
  var _loading = true;
  var _unavailable = false;

  @override
  void initState() {
    super.initState();
    final diagnostics = widget.diagnostics;
    if (diagnostics != null) unawaited(_poll(diagnostics));
  }

  Future<void> _poll(CoreDiagnostics diagnostics) async {
    try {
      final connections = await diagnostics.connections();
      if (!mounted) return;
      final activeIds = connections.map((connection) => connection.id).toSet();
      final observed = [
        ...connections,
        ..._observed.where((connection) => !activeIds.contains(connection.id)),
      ]..sort((a, b) => (b.startedAt?.millisecondsSinceEpoch ?? 0).compareTo(a.startedAt?.millisecondsSinceEpoch ?? 0));
      setState(() {
        _activeIds = activeIds;
        _observed = observed.take(_maxObserved).toList();
        _loading = false;
        _unavailable = false;
      });
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _loading = false;
        _unavailable = true;
      });
    }
    _nextPoll = Timer(const Duration(seconds: 1), () => unawaited(_poll(diagnostics)));
  }

  @override
  void dispose() {
    _nextPoll?.cancel();
    super.dispose();
  }

  String _outboundLabel(String tag) => switch (tag) {
    'direct' => 'Напрямую',
    'proxy' => 'Через VPN',
    '' => 'Маршрут неизвестен',
    _ => tag,
  };

  String _ruleLabel(String rule) => switch (rule) {
    'final' => 'Маршрут по умолчанию',
    _ when rule.startsWith('process_path_regex=') => 'Исключение приложения',
    '' => 'Правило неизвестно',
    _ => rule,
  };

  @override
  Widget build(BuildContext context) {
    final editor = widget.editor;
    if (editor != null && widget.diagnostics != null) {
      return DefaultTabController(
        length: 2,
        child: Column(
          children: [
            const TabBar(
              tabs: [
                Tab(text: 'Соединения'),
                Tab(text: 'Правила'),
              ],
            ),
            Expanded(child: TabBarView(children: [_diagnosticsBody(), editor])),
          ],
        ),
      );
    }
    if (editor != null) return editor;
    return _diagnosticsBody();
  }

  Widget _diagnosticsBody() {
    if (widget.diagnostics == null) {
      return const Center(child: Text('Подключитесь в режиме Windows TUN, чтобы увидеть маршруты.'));
    }
    final visible = _observed.where((connection) {
      return connection.process.toLowerCase().contains(_filter) ||
          connection.destination.toLowerCase().contains(_filter);
    }).toList();

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 12, 16, 8),
          child: TextField(
            decoration: const InputDecoration(
              prefixIcon: Icon(PhosphorIconsRegular.magnifyingGlass),
              labelText: 'Поиск по приложению или адресу',
            ),
            onChanged: (value) => setState(() => _filter = value.trim().toLowerCase()),
          ),
        ),
        const Padding(
          padding: EdgeInsets.symmetric(horizontal: 16, vertical: 8),
          child: Text(
            'Последние соединения, замеченные на этом экране. Короткие соединения и DNS могут не отображаться.',
          ),
        ),
        if (_unavailable)
          const ListTile(
            leading: Icon(PhosphorIconsRegular.arrowsClockwise),
            title: Text('Маршруты не обновляются. Повторяем запрос…'),
          ),
        if (_loading)
          const LinearProgressIndicator()
        else if (visible.isEmpty && !_unavailable)
          Expanded(child: Center(child: Text(_observed.isEmpty ? 'Ожидаем сетевые соединения…' : 'Совпадений нет.')))
        else
          Expanded(
            child: ListView.builder(
              itemCount: visible.length,
              findChildIndexCallback: (key) {
                if (key is! ValueKey<String>) return null;
                final index = visible.indexWhere((connection) => connection.id == key.value);
                return index < 0 ? null : index;
              },
              itemBuilder: (context, index) {
                final connection = visible[index];
                final route = _outboundLabel(connection.outbound);
                final process = connection.processName.isEmpty ? 'Процесс неизвестен' : connection.processName;
                final destination = connection.destination.isEmpty ? 'Адрес неизвестен' : connection.destination;
                return ExpansionTile(
                  key: ValueKey(connection.id),
                  title: Text(process),
                  subtitle: Text('${connection.network} · $route · $destination'),
                  trailing: Builder(
                    builder: (context) {
                      final controller = ExpansibleController.of(context);
                      return ListenableBuilder(
                        listenable: controller,
                        child: const Icon(PhosphorIconsRegular.caretDown),
                        builder: (_, icon) => AnimatedRotation(
                          turns: controller.isExpanded ? .5 : 0,
                          duration: const Duration(milliseconds: 200),
                          child: icon,
                        ),
                      );
                    },
                  ),
                  childrenPadding: const EdgeInsets.fromLTRB(16, 0, 16, 12),
                  expandedCrossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    if (connection.process.isNotEmpty) SelectableText(connection.process),
                    Text(_ruleLabel(connection.rule)),
                    if (!_unavailable) Text(_activeIds.contains(connection.id) ? 'Активно' : 'Завершено'),
                  ],
                );
              },
            ),
          ),
      ],
    );
  }
}
