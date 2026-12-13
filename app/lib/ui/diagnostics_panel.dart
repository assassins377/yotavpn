import 'package:material_ui/material_ui.dart';

import '../core/core_diagnostics.dart';

class DiagnosticsPanel extends StatefulWidget {
  const DiagnosticsPanel({super.key, required this.diagnostics});
  final CoreDiagnostics diagnostics;

  @override
  State<DiagnosticsPanel> createState() => _DiagnosticsPanelState();
}

class _DiagnosticsPanelState extends State<DiagnosticsPanel> {
  late Stream<TrafficSample> _traffic = widget.diagnostics.traffic();
  String? _delay;
  bool _checkingDelay = false;

  static String _rate(int value) {
    if (value < 1024) return '$value Б/с';
    if (value < 1024 * 1024) return '${(value / 1024).toStringAsFixed(1)} КиБ/с';
    return '${(value / (1024 * 1024)).toStringAsFixed(1)} МиБ/с';
  }

  Future<void> _checkDelay() async {
    setState(() {
      _checkingDelay = true;
      _delay = null;
    });
    String result;
    try {
      result = '${await widget.diagnostics.measureDelay()} мс';
    } catch (_) {
      result = 'Контрольный адрес недоступен';
    }
    if (!mounted) return;
    setState(() {
      _delay = result;
      _checkingDelay = false;
    });
  }

  @override
  Widget build(BuildContext context) => Column(
    crossAxisAlignment: CrossAxisAlignment.start,
    children: [
      Text('Диагностика', style: Theme.of(context).textTheme.titleSmall),
      const SizedBox(height: 12),
      StreamBuilder<TrafficSample>(
        stream: _traffic,
        builder: (_, snapshot) {
          if (snapshot.hasError) {
            return TextButton(
              onPressed: () => setState(() => _traffic = widget.diagnostics.traffic()),
              child: const Text('Скорость недоступна · Повторить'),
            );
          }
          final rate = snapshot.data;
          if (rate == null) return const Text('Измеряем скорость…');
          return Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Expanded(
                child: _TrafficRate(label: '↓ Приём', value: _rate(rate.download)),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: _TrafficRate(label: '↑ Передача', value: _rate(rate.upload)),
              ),
            ],
          );
        },
      ),
      const SizedBox(height: 8),
      TextButton.icon(
        onPressed: _checkingDelay ? null : _checkDelay,
        icon: const Icon(Icons.timer_outlined),
        label: Text(_checkingDelay ? 'Проверяем задержку…' : 'Проверить задержку'),
      ),
      if (_delay case final delay?) Text(delay),
    ],
  );
}

class _TrafficRate extends StatelessWidget {
  const _TrafficRate({required this.label, required this.value});

  final String label;
  final String value;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(label, style: theme.textTheme.bodySmall?.copyWith(color: theme.colorScheme.onSurfaceVariant)),
        Text(value, style: theme.textTheme.titleMedium?.copyWith(fontWeight: FontWeight.w600)),
      ],
    );
  }
}
