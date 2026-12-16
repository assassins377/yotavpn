import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:phosphor_icons/phosphor_icons.dart' show PhosphorIconsRegular;

import '../config/app_settings.dart';
import '../core/core_diagnostics.dart';
import '../core/core_service.dart';
import '../core/profile_check.dart';
import 'app_state.dart';
import 'profile_comparison_dialog.dart';

class DiagnosticsScreen extends StatelessWidget {
  const DiagnosticsScreen({super.key, required this.state});

  final AppState state;

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: state.diagnosticsListenable,
    builder: (context, _) {
      final settings = state.effectiveSettings;
      final mode = settings.mode == ConnectionMode.tun
          ? 'TUN'
          : 'системный прокси';
      final profile = state.effectiveProfile;
      final detour = profile == null ? null : state.effectiveDetourOf(profile);
      final connected = state.status == CoreStatus.running;
      final diagnostics = connected ? state.diagnostics : null;
      return ListView(
        padding: const EdgeInsets.all(16),
        children: [
          Text(
            'Режим: $mode${settings.ruDirect ? ' · РФ напрямую' : ''}',
            key: const Key('mode-label'),
          ),
          if (profile != null)
            Text('${profile.protocolLabel} · ${profile.displayAddress}'),
          if (detour != null) Text('Через ${detour.name}'),
          const SizedBox(height: 16),
          if (diagnostics != null)
            DiagnosticsPanel(
              key: ObjectKey(diagnostics),
              diagnostics: diagnostics,
            )
          else if (state.canCheckProfile)
            _ProfileCheckPanel(key: ObjectKey(state.selected), state: state)
          else
            Text(
              connected
                  ? 'Измерения недоступны для текущего подключения.'
                  : 'Выберите профиль и отключите VPN для проверки сервера.',
            ),
        ],
      );
    },
  );
}

class _ProfileCheckPanel extends StatefulWidget {
  const _ProfileCheckPanel({super.key, required this.state});
  final AppState state;

  @override
  State<_ProfileCheckPanel> createState() => _ProfileCheckPanelState();
}

class _ProfileCheckPanelState extends State<_ProfileCheckPanel> {
  ProfileCheckResult? _result;
  bool _checking = false;
  bool _failed = false;

  Future<void> _check() async {
    if (!widget.state.canCheckProfile || _checking) return;
    setState(() {
      _checking = true;
      _result = null;
      _failed = false;
    });
    try {
      final result = await widget.state.checkSelectedProfile();
      if (mounted) setState(() => _result = result);
    } catch (_) {
      if (mounted) setState(() => _failed = true);
    } finally {
      if (mounted) setState(() => _checking = false);
    }
  }

  Future<void> _copy(ProfileCheckResult result) async {
    var message = 'Отчёт скопирован';
    try {
      await Clipboard.setData(ClipboardData(text: result.report));
    } catch (_) {
      message = 'Не удалось скопировать отчёт';
    }
    if (mounted) {
      ScaffoldMessenger.of(context)
          .showSnackBar(SnackBar(content: Text(message)));
    }
  }

  @override
  Widget build(BuildContext context) => Column(
    crossAxisAlignment: CrossAxisAlignment.start,
    children: [
      Wrap(
        spacing: 8,
        runSpacing: 4,
        children: [
          FilledButton(
            onPressed: _checking ? null : _check,
            child: Text(_checking ? 'Проверяем профиль…' : 'Проверить профиль'),
          ),
          if (widget.state.profiles.length > 1)
            TextButton.icon(
              onPressed: _checking
                  ? null
                  : () {
                      final state = widget.state;
                      showDialog<void>(
                        context: context,
                        builder: (_) => ProfileComparisonDialog(state: state),
                      );
                    },
              icon: const Icon(PhosphorIconsRegular.listChecks),
              label: const Text('Сравнить профили'),
            ),
        ],
      ),
      if (_result case final result?) ...[
        const SizedBox(height: 8),
        Text(result.status.label),
        TextButton(
          onPressed: () => _copy(result),
          child: const Text('Скопировать отчёт'),
        ),
      ],
      if (_failed) const Text('Не удалось проверить профиль.'),
    ],
  );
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
    if (value < 1024 * 1024) {
      return '${(value / 1024).toStringAsFixed(1)} КиБ/с';
    }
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
              onPressed: () =>
                  setState(() => _traffic = widget.diagnostics.traffic()),
              child: const Text('Скорость недоступна · Повторить'),
            );
          }
          final rate = snapshot.data;
          if (rate == null) return const Text('Измеряем скорость…');
          return Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Expanded(
                child: _TrafficRate(
                  label: '↓ Приём',
                  value: _rate(rate.download),
                ),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: _TrafficRate(
                  label: '↑ Передача',
                  value: _rate(rate.upload),
                ),
              ),
            ],
          );
        },
      ),
      const SizedBox(height: 8),
      TextButton.icon(
        onPressed: _checkingDelay ? null : _checkDelay,
        icon: const Icon(PhosphorIconsRegular.timer),
        label: Text(
          _checkingDelay ? 'Проверяем задержку…' : 'Проверить задержку',
        ),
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
        Text(
          label,
          style: theme.textTheme.bodySmall?.copyWith(
            color: theme.colorScheme.onSurfaceVariant,
          ),
        ),
        Text(
          value,
          style: theme.textTheme.titleMedium?.copyWith(
            fontWeight: FontWeight.w600,
          ),
        ),
      ],
    );
  }
}
