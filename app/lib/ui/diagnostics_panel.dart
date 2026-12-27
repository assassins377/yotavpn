import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:phosphor_icons/phosphor_icons.dart' show PhosphorIconsRegular;

import '../config/app_settings.dart';
import '../core/core_diagnostics.dart';
import '../core/performance_log.dart';
import '../core/traffic_account.dart';
import '../core/core_service.dart';
import '../core/daemon_core_service.dart';
import '../core/desktop_core_service.dart';
import '../core/profile_check.dart';
import '../core/network_report.dart';
import 'app_state.dart';
import 'session_dashboard.dart';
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
          if (connected || (state.isWindows && state.core is DesktopCoreService))
            _CoreVersion(key: ValueKey((state.core, connected)), core: state.core),
          if (state.isWindows && state.core is DesktopCoreService)
            const Text('Встроенное ядро Windows. Для TUN нужны права администратора.'),
          if (state.core case DaemonCoreService(:final daemonVersion?) when state.isWindows)
            Text('Версия демона Windows: $daemonVersion'),
          const SizedBox(height: 16),
          if (diagnostics != null)
            _TunnelCheck(key: ValueKey(diagnostics), core: diagnostics, port: settings.mode == ConnectionMode.systemProxy ? settings.proxyPort : null),
          if (diagnostics != null)
            DiagnosticsPanel(
              key: ObjectKey(diagnostics),
              account: state.traffic,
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

class _CoreVersion extends StatefulWidget {
  const _CoreVersion({super.key, required this.core});
  final CoreService core;

  @override
  State<_CoreVersion> createState() => _CoreVersionState();
}

class _CoreVersionState extends State<_CoreVersion> {
  late final Future<String> version = widget.core.version();

  @override
  Widget build(BuildContext context) => FutureBuilder<String>(
    future: version,
    builder: (_, snapshot) {
      final label = snapshot.data;
      if (label == null || label.isEmpty || label == '?') return const SizedBox.shrink();
      return Text('Ядро: $label');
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
  String _network = '';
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
      final network = networkStep();
      final result = await widget.state.checkSelectedProfile();
      _network = await network;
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
      await Clipboard.setData(ClipboardData(text: '$_network\n${result.report}'));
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
        Text('$_network\n${result.steps}'),
        Text(result.status.label),
        if (result.hint case final hint?) Text(hint),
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
  const DiagnosticsPanel({
    super.key,
    required this.account,
    required this.diagnostics,
  });

  final TrafficAccount account;
  final CoreDiagnostics diagnostics;

  @override
  State<DiagnosticsPanel> createState() => _DiagnosticsPanelState();
}

class _DiagnosticsPanelState extends State<DiagnosticsPanel> {
  String? _delay;
  bool _checkingDelay = false;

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
      ListenableBuilder(
        listenable: widget.account,
        builder: (_, _) {
          final account = widget.account;
          return Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Expanded(
                child: _TrafficRate(
                  label: 'Принято',
                  value: formatBytes(account.downloadTotal),
                  detail: account.downloadRate == null
                      ? '—'
                      : formatRate(account.downloadRate!),
                ),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: _TrafficRate(
                  label: 'Отдано',
                  value: formatBytes(account.uploadTotal),
                  detail: account.uploadRate == null
                      ? '—'
                      : formatRate(account.uploadRate!),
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
      const SizedBox(height: 12),
      SpeedChart(account: widget.account),
    ],
  );
}

class _TrafficRate extends StatelessWidget {
  const _TrafficRate({
    required this.label,
    required this.value,
    required this.detail,
  });

  final String label;
  final String value;
  final String detail;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final muted = theme.textTheme.bodySmall?.copyWith(
      color: theme.colorScheme.onSurfaceVariant,
    );
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(label, style: muted),
        Text(
          value,
          style: theme.textTheme.titleMedium?.copyWith(
            fontWeight: FontWeight.w600,
          ),
        ),
        Text(detail, style: muted),
      ],
    );
  }
}

class _TunnelCheck extends StatefulWidget {
  const _TunnelCheck({super.key, required this.core, required this.port});
  final CoreDiagnostics core;
  final int? port;

  @override
  State<_TunnelCheck> createState() => _TunnelCheckState();
}

class _TunnelCheckState extends State<_TunnelCheck> {
  String? report;
  String? address;
  bool busy = false;

  Future<void> run(bool ip) async {
    if (busy) return;
    setState(() {
      busy = true;
      if (ip) {
        address = null;
      } else {
        report = null;
      }
    });
    try {
      if (ip) {
        address = await proxyAddress(widget.port!);
      } else {
        report = await tunnelReport(widget.core);
      }
    } catch (_) {
      if (ip) {
        address = 'Не удалось получить IP через прокси.';
      } else {
        report = 'Проверка подключения недоступна.';
      }
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  Future<void> copy() async {
    var message = 'Отчёт скопирован';
    try {
      await Clipboard.setData(ClipboardData(text: report!));
    } catch (_) {
      message = 'Не удалось скопировать отчёт';
    }
    if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(message)));
  }

  @override
  Widget build(BuildContext context) => Column(
    crossAxisAlignment: CrossAxisAlignment.start,
    children: [
      FilledButton(onPressed: busy ? null : () => run(false), child: const Text('Проверить подключение')),
      if (busy) const LinearProgressIndicator(),
      if (report case final text?) ...[
        Text(text),
        TextButton(onPressed: copy, child: const Text('Скопировать отчёт')),
      ],
      if (widget.port != null) ...[
        TextButton(onPressed: busy ? null : () => run(true), child: const Text('Показать внешний IP через ipify.org')),
        if (address case final ip?) Text(ip),
        const Text('Адрес зависит от правил маршрутизации и не включается в отчёт.'),
      ],
      const SizedBox(height: 12),
    ],
  );
}
