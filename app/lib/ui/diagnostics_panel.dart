import 'package:material_ui/material_ui.dart';

import '../config/app_settings.dart';
import '../core/core_diagnostics.dart';
import '../core/core_service.dart';
import 'app_state.dart';

class DiagnosticsScreen extends StatelessWidget {
  const DiagnosticsScreen({super.key, required this.state});

  final AppState state;

  @override
  Widget build(BuildContext context) {
    final settings = state.effectiveSettings;
    final mode = settings.mode == ConnectionMode.tun ? 'TUN' : 'системный прокси';
    final profile = state.effectiveProfile;
    final detour = profile == null ? null : state.effectiveDetourOf(profile);
    final connected = state.status == CoreStatus.running;
    final diagnostics = connected ? state.diagnostics : null;
    return ListView(
      padding: const EdgeInsets.all(16),
      children: [
        Text('Режим: $mode${settings.ruDirect ? ' · РФ напрямую' : ''}', key: const Key('mode-label')),
        if (profile != null) Text('${profile.protocolLabel} · ${profile.displayAddress}'),
        if (detour != null) Text('Через ${detour.name}'),
        const SizedBox(height: 16),
        if (diagnostics != null)
          DiagnosticsPanel(key: ObjectKey(diagnostics), diagnostics: diagnostics)
        else
          Text(
            connected
                ? 'Измерения недоступны для текущего подключения.'
                : 'Подключите VPN, чтобы измерить скорость и задержку.',
          ),
      ],
    );
  }
}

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
