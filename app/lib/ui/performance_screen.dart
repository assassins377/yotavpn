import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../core/core_service.dart';
import '../core/performance_log.dart';
import '../core/runtime_monitor.dart';

class PerformanceScreen extends StatefulWidget {
  const PerformanceScreen({super.key, required this.monitor});
  final RuntimeMonitor monitor;

  @override
  State<PerformanceScreen> createState() => _PerformanceScreenState();
}

class _PerformanceScreenState extends State<PerformanceScreen> {
  @override
  void initState() {
    super.initState();
    widget.monitor.setVisible(true);
  }

  @override
  void dispose() {
    widget.monitor.setVisible(false);
    super.dispose();
  }

  Future<void> _export() async {
    final report = widget.monitor.report();
    final copy = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Отчёт о производительности'),
        content: SingleChildScrollView(child: SelectableText(report)),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: const Text('Закрыть'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, true),
            child: const Text('Скопировать'),
          ),
        ],
      ),
    );
    if (!mounted || copy != true) return;
    var message = 'Отчёт скопирован';
    try {
      await Clipboard.setData(ClipboardData(text: report));
    } catch (_) {
      message = 'Не удалось скопировать отчёт';
    }
    if (mounted) {
      ScaffoldMessenger.of(context)
          .showSnackBar(SnackBar(content: Text(message)));
    }
  }

  @override
  Widget build(BuildContext context) {
    final monitor = widget.monitor;
    return ListenableBuilder(
      listenable: monitor,
      builder: (context, _) {
        final sample = monitor.latest;
        final theme = Theme.of(context).textTheme;
        final startup = monitor.startup;
        final network = sample?.network;
        return ListView(
          padding: const EdgeInsets.all(16),
          children: [
            Text('Запуск приложения', style: theme.titleMedium),
            Text(
              'До первого кадра Flutter: ${startup == null ? "—" : "${startup.inMilliseconds} мс"}',
            ),
            Text('Профили и настройки: ${monitor.initialLoadText}'),
            Text(
              'Оба времени считаются от запуска Dart. Список может загрузиться раньше первого кадра или позже.',
              style: theme.bodySmall,
            ),
            const Divider(height: 32),
            if (sample == null || sample.status != monitor.status)
              const Text('Собираем данные…')
            else ...[
              _UsageBlock(title: 'Приложение', usage: sample.app),
              const SizedBox(height: 12),
              switch (sample.location) {
                CoreLocation.shared => const Text(
                  'Встроенное ядро и приложение работают в одном процессе. Их нагрузка показана вместе.',
                ),
                CoreLocation.daemon => _UsageBlock(
                  title: 'Служба VPN',
                  usage: sample.core,
                ),
                CoreLocation.linuxTun => _UsageBlock(
                  title: 'Процесс Linux TUN',
                  usage: sample.core,
                ),
                CoreLocation.unknown => const Text(
                  'Нет данных о процессе ядра.',
                ),
              },
              if (network != null) ...[
                const SizedBox(height: 12),
                Text(
                  network.tun ? 'TUN' : 'Системный прокси',
                  style: theme.titleMedium,
                ),
                Text(
                  'Пинг: ${network.delayMs == null ? "—" : "${network.delayMs} мс"}',
                ),
                Text(
                  'Приём: ${network.down == null ? "—" : formatRate(network.down!)}',
                ),
                Text(
                  'Передача: ${network.up == null ? "—" : formatRate(network.up!)}',
                ),
              ] else if (sample.status == CoreStatus.stopped)
                const Text('VPN отключён'),
            ],
            const SizedBox(height: 12),
            Text(
              '100% CPU соответствует одному ядру процессора. Для расчёта нужны два замера. Прочерк означает, что данных пока нет.',
              style: theme.bodySmall,
            ),
            const Divider(height: 32),
            Text(
              'Отчёт · ${monitor.sampleCount} из ${RuntimeMonitor.capacity} замеров',
              style: theme.titleMedium,
            ),
            const Text(
              'Замеры хранятся в памяти до выхода. После первых двух замеров данные обновляются каждые 10 секунд, пока VPN работает или открыт этот экран.',
            ),
            const SizedBox(height: 8),
            const Text(
              'Средние и пиковые значения разделены по режимам VPN, процессам и видимости окна. Интервалы, когда окно сворачивали или открывали, показаны отдельно. Адреса, профили и текст логов в отчёт не входят.',
            ),
            const SizedBox(height: 12),
            FilledButton(
              onPressed: sample == null ? null : _export,
              child: const Text('Посмотреть отчёт'),
            ),
          ],
        );
      },
    );
  }
}

class _UsageBlock extends StatelessWidget {
  const _UsageBlock({required this.title, required this.usage});
  final String title;
  final Usage usage;

  @override
  Widget build(BuildContext context) {
    final cpu = usage.cpu;
    final memory = toMiB(usage.bytes);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(title, style: Theme.of(context).textTheme.titleMedium),
        Wrap(
          spacing: 20,
          children: [
            Text('CPU: ${cpu == null ? "—" : "${cpu.toStringAsFixed(1)}%"}'),
            Text('RAM: ${memory == null ? "—" : "$memory МиБ"}'),
          ],
        ),
      ],
    );
  }
}
