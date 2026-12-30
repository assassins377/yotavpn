import 'dart:math' as math;
import 'dart:ui' show AppExitType;

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:phosphor_icons/phosphor_icons.dart' show PhosphorIconsRegular;

import '../config/app_settings.dart';
import '../core/performance_log.dart';
import '../core/traffic_account.dart';
import '../core/core_service.dart';
import '../core/desktop_core_service.dart';
import '../core/masked_server_ip.dart';
import '../profiles/profile.dart';
import '../platform/desktop_guard.dart';
import 'app_state.dart';
import 'app_theme.dart';

String statusLabel(CoreStatus status) => switch (status) {
  CoreStatus.stopped => 'Отключено',
  CoreStatus.starting => 'Подключение…',
  CoreStatus.running => 'Подключено',
  CoreStatus.stopping => 'Отключение…',
  CoreStatus.error => 'Ошибка',
};

class HomeScreen extends StatelessWidget {
  const HomeScreen({
    super.key,
    required this.state,
    required this.onOpenProfiles,
  });

  final AppState state;
  final VoidCallback onOpenProfiles;

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: state.homeListenable,
    builder: (context, _) => LayoutBuilder(
      builder: (context, constraints) {
        const verticalPadding = 12.0;
        final wide = constraints.maxWidth >= 600;
        final ringSize = wide
            ? 184.0
            : math
                  .min(constraints.maxWidth * .46, constraints.maxHeight * .32)
                  .clamp(156.0, 176.0);
        return SingleChildScrollView(
          padding: const EdgeInsets.symmetric(
            horizontal: 18,
            vertical: verticalPadding,
          ),
          child: ConstrainedBox(
            constraints: BoxConstraints(
              minHeight: math.max(
                0,
                constraints.maxHeight - 2 * verticalPadding,
              ),
            ),
            child: Center(
              child: ConstrainedBox(
                constraints: BoxConstraints(maxWidth: wide ? 400 : 368),
                child: _ConnectionControls(
                  state: state,
                  ringSize: ringSize,
                  onOpenProfiles: onOpenProfiles,
                ),
              ),
            ),
          ),
        );
      },
    ),
  );
}

class _ConnectionControls extends StatelessWidget {
  const _ConnectionControls({
    required this.state,
    required this.ringSize,
    required this.onOpenProfiles,
  });

  final AppState state;
  final double ringSize;
  final VoidCallback onOpenProfiles;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final statusColors = StatusColors.of(context);
    final status = state.status;
    final reconnecting = state.reconnecting;
    final profile = state.effectiveProfile;
    final active = state.activeProfile;
    final running = status == CoreStatus.running && !reconnecting;
    final unconfirmed = running && state.smartConnectionUnconfirmed;
    final busy = status == CoreStatus.starting || status == CoreStatus.stopping;
    final diagnostics = running ? state.diagnostics : null;
    final action = reconnecting
        ? 'Отменить'
        : switch (status) {
            CoreStatus.running => 'Отключить',
            CoreStatus.starting => 'Подключаем…',
            CoreStatus.stopping => 'Отключаем…',
            CoreStatus.stopped || CoreStatus.error => 'Подключить',
          };
    final statusColor = switch (status) {
      _ when reconnecting || unconfirmed => statusColors.connecting,
      CoreStatus.running => statusColors.connected,
      CoreStatus.starting || CoreStatus.stopping => statusColors.connecting,
      CoreStatus.error => statusColors.error,
      CoreStatus.stopped => scheme.onSurfaceVariant,
    };

    return Column(
      key: const Key('connection-panel'),
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Center(
          child: _PowerButton(
            size: ringSize,
            connected: running,
            checking: busy || reconnecting,
            action: action,
            onPressed: (busy && !reconnecting) || state.restartingElevated
                ? null
                : state.toggle,
          ),
        ),
        const SizedBox(height: 12),
        Center(
          child: Semantics(
            liveRegion: true,
            child: DecoratedBox(
              decoration: BoxDecoration(
                color: Color.alphaBlend(
                  statusColor.withValues(alpha: .10),
                  scheme.surface,
                ),
                borderRadius: BorderRadius.circular(24),
              ),
              child: Padding(
                padding: const EdgeInsets.symmetric(
                  horizontal: 12,
                  vertical: 5,
                ),
                child: Wrap(
                  spacing: 6,
                  runSpacing: 3,
                  alignment: WrapAlignment.center,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: [
                    DecoratedBox(
                      decoration: BoxDecoration(
                        color: statusColor,
                        shape: BoxShape.circle,
                      ),
                      child: const SizedBox.square(dimension: 6),
                    ),
                    Text(
                      state.checkingServers &&
                              !reconnecting &&
                              !running &&
                              !busy
                          ? 'Проверка'
                          : reconnecting
                          ? 'Переподключение…'
                          : unconfirmed
                          ? 'Связь не подтверждена'
                          : statusLabel(status),
                      textAlign: TextAlign.center,
                      style: theme.textTheme.labelMedium?.copyWith(
                        color: statusColor,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
        if (running && active != null) ...[
          const SizedBox(height: 6),
          _ServerIp(
            key: ValueKey((active.server, diagnostics)),
            server: active.server,
            resolveName: diagnostics != null,
          ),
        ],
        const SizedBox(height: 16),
        _ProfileButton(profile: profile, onPressed: onOpenProfiles),
        const SizedBox(height: 10),
        _TrafficSummary(
          account: state.traffic,
          active: running && diagnostics != null,
          delay: running ? state.connectionDelayMs : null,
        ),
        if (state.reconnectNote case final note?) ...[
          const SizedBox(height: 8),
          Text(
            note,
            key: const Key('reconnect-note'),
            style: theme.textTheme.bodySmall?.copyWith(
              color: scheme.onSurfaceVariant,
            ),
          ),
        ],
        if (running && state.linuxDnsWarning != null) ...[
          const SizedBox(height: 10),
          DecoratedBox(
            key: const Key('linux-dns-warning'),
            decoration: BoxDecoration(
              color: scheme.tertiaryContainer,
              borderRadius: BorderRadius.circular(12),
            ),
            child: Padding(
              padding: const EdgeInsets.all(12),
              child: Text(
                '⚠ ${state.linuxDnsWarning}',
                style: theme.textTheme.bodySmall?.copyWith(
                  color: scheme.onTertiaryContainer,
                ),
              ),
            ),
          ),
        ],
        if (state.lastError case final error?) ...[
          const SizedBox(height: 10),
          DecoratedBox(
            decoration: BoxDecoration(
              color: scheme.errorContainer,
              borderRadius: BorderRadius.circular(12),
            ),
            child: Padding(
              padding: const EdgeInsets.all(12),
              child: SelectableText(
                error,
                style: theme.textTheme.bodySmall?.copyWith(
                  color: scheme.onErrorContainer,
                ),
              ),
            ),
          ),
        ],
        if (state.isWindows && state.core is DesktopCoreService && !running)
          Text(
            'Используется встроенное ядро. Служба Windows не нужна.',
            textAlign: TextAlign.center,
            style: theme.textTheme.bodySmall,
          ),
        if (!state.isAndroid)
          ListenableBuilder(
            listenable: state.desktopGuard,
            builder: (_, _) {
              final guard = state.desktopGuard;
              if (guard.phase == GuardPhase.off) return const SizedBox.shrink();
              final mismatch =
                  guard.ownsSession && guard.target != state.guardTarget;
              return Text(
                'Kill Switch · ${guard.label}${mismatch ? " · Проверьте узел и TUN в настройках" : ""}',
                textAlign: TextAlign.center,
                style: theme.textTheme.bodySmall,
              );
            },
          ),
        _SmartConnectPanel(state: state),
        if (!running && profile?.delayMs != null) ...[
          const SizedBox(height: 6),
          Text(
            'Задержка ${profile!.delayMs} мс',
            textAlign: TextAlign.center,
            style: theme.textTheme.bodySmall?.copyWith(
              color: scheme.onSurfaceVariant,
            ),
          ),
        ],
        if (state.failoverReason case final reason?) ...[
          const SizedBox(height: 8),
          Text(
            reason,
            key: const Key('failover-reason'),
            style: theme.textTheme.bodySmall,
          ),
        ],
        if (state.checkingServers) ...[
          const SizedBox(height: 8),
          Text(
            'Проверка серверов: ${state.checksDone} из ${state.checksTotal}',
            key: const Key('check-progress'),
            textAlign: TextAlign.center,
          ),
          TextButton(
            onPressed: state.cancelChecks,
            child: const Text('Отменить проверку'),
          ),
        ],
        if (state.checkLimitation case final limitation?)
          Text(
            limitation,
            style: theme.textTheme.bodySmall?.copyWith(
              color: scheme.onSurfaceVariant,
            ),
          ),
        if (state.statsSaveError case final statsError?)
          Text(
            statsError,
            style: theme.textTheme.bodySmall?.copyWith(color: scheme.error),
          ),
        if (state.settings.smartMode != SmartConnectMode.manual) ...[
          const SizedBox(height: 8),
          Text(
            'Без включённого Kill Switch при обрыве трафик может на мгновение идти мимо VPN. '
            'Приложение не переводит его на прямое соединение.',
            style: theme.textTheme.bodySmall?.copyWith(
              color: scheme.onSurfaceVariant,
            ),
          ),
        ],
        if (state.needsWindowsElevation &&
            state.settings.mode == ConnectionMode.tun)
          TextButton(
            onPressed: state.restartingElevated
                ? null
                : () async {
                    if (await state.restartAsAdministrator()) {
                      await ServicesBinding.instance.exitApplication(
                        AppExitType.cancelable,
                      );
                    }
                  },
            child: const Text(
              'Перезапустить от имени администратора',
              textAlign: TextAlign.center,
            ),
          ),
      ],
    );
  }
}

class _SmartConnectPanel extends StatelessWidget {
  const _SmartConnectPanel({required this.state});

  final AppState state;

  @override
  Widget build(BuildContext context) {
    final mode = state.settings.smartMode;
    final theme = Theme.of(context);
    final groups = {
      for (final profile in state.profiles)
        if (profile.customGroup.isNotEmpty) profile.customGroup,
    };
    final explanation = state.smartExplanation;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        const SizedBox(height: 8),
        DecoratedBox(
          decoration: BoxDecoration(
            color: theme.colorScheme.surfaceContainerLowest,
            border: Border.all(color: theme.colorScheme.outlineVariant),
            borderRadius: BorderRadius.circular(14),
          ),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 12),
            child: Row(
              children: [
                Icon(
                  PhosphorIconsRegular.slidersHorizontal,
                  size: 18,
                  color: theme.colorScheme.primary,
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: DropdownButton<SmartConnectMode>(
                    isExpanded: true,
                    underline: const SizedBox.shrink(),
                    icon: const Icon(PhosphorIconsRegular.caretDown, size: 16),
                    style: theme.textTheme.bodyMedium,
                    selectedItemBuilder: (_) => [
                      for (final item in SmartConnectMode.values)
                        Align(
                          alignment: Alignment.centerLeft,
                          child: Text(
                            'Сервер: ${item.label}',
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                          ),
                        ),
                    ],
                    value: mode,
                    items: [
                      for (final item in SmartConnectMode.values)
                        DropdownMenuItem(
                          value: item,
                          child: Text('Сервер: ${item.label}'),
                        ),
                    ],
                    onChanged: (value) {
                      if (value == null) return;
                      state.updateSettings((current) {
                        var next = current.copyWith(smartMode: value);
                        if (value == SmartConnectMode.subscription &&
                            next.smartSubscriptionId == null &&
                            state.subscriptions.isNotEmpty) {
                          next = next.copyWith(
                            smartSubscriptionId: state.subscriptions.first.id,
                          );
                        }
                        if (value == SmartConnectMode.group &&
                            next.smartGroup.isEmpty &&
                            groups.isNotEmpty) {
                          next = next.copyWith(smartGroup: groups.first);
                        }
                        return next;
                      });
                    },
                  ),
                ),
              ],
            ),
          ),
        ),
        if (mode != SmartConnectMode.manual)
          SwitchListTile(
            contentPadding: EdgeInsets.zero,
            title: const Text('XHTTP в автовыборе'),
            subtitle: const Text(
              'Сначала проверьте профиль XHTTP вручную. Включите эту опцию, чтобы YotaVPN мог выбирать его автоматически.',
            ),
            value: state.settings.allowExperimentalCandidates,
            onChanged: (value) {
              state.updateSettings(
                (current) =>
                    current.copyWith(allowExperimentalCandidates: value),
              );
            },
          ),
        if (mode == SmartConnectMode.subscription)
          DropdownButton<String>(
            isExpanded: true,
            value:
                state.subscriptions.any(
                  (source) => source.id == state.settings.smartSubscriptionId,
                )
                ? state.settings.smartSubscriptionId
                : null,
            hint: const Text('Подписка для автовыбора'),
            items: [
              for (final source in state.subscriptions)
                DropdownMenuItem(
                  value: source.id,
                  child: Text(
                    source.displayName,
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
            ],
            onChanged: state.subscriptions.isEmpty
                ? null
                : (id) {
                    if (id == null) return;
                    state.updateSettings(
                      (current) => current.copyWith(smartSubscriptionId: id),
                    );
                  },
          ),
        if (mode == SmartConnectMode.group)
          DropdownButton<String>(
            isExpanded: true,
            value: groups.contains(state.settings.smartGroup)
                ? state.settings.smartGroup
                : null,
            hint: const Text('Группа для автовыбора'),
            items: [
              for (final name in groups)
                DropdownMenuItem(
                  value: name,
                  child: Text(name, overflow: TextOverflow.ellipsis),
                ),
            ],
            onChanged: groups.isEmpty
                ? null
                : (name) {
                    if (name == null) return;
                    state.updateSettings(
                      (current) => current.copyWith(smartGroup: name),
                    );
                  },
          ),
        if (explanation != null && mode != SmartConnectMode.manual)
          Text(
            explanation,
            style: theme.textTheme.bodySmall?.copyWith(
              color: theme.colorScheme.onSurfaceVariant,
            ),
          ),
      ],
    );
  }
}

class _PowerButton extends StatelessWidget {
  const _PowerButton({
    required this.size,
    required this.connected,
    required this.checking,
    required this.action,
    required this.onPressed,
  });

  final double size;
  final bool connected;
  final bool checking;
  final String action;
  final VoidCallback? onPressed;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    const ink = Colors.white;
    return SizedBox.square(
      dimension: size,
      child: Stack(
        fit: StackFit.expand,
        children: [
          if (checking)
            const ExcludeSemantics(
              child: CircularProgressIndicator(
                strokeWidth: 2,
                color: connectionAccent,
              ),
            )
          else
            CustomPaint(
              painter: _PowerRing(
                track: scheme.outlineVariant,
                active: connected,
              ),
            ),
          Center(
            child: DecoratedBox(
              decoration: BoxDecoration(
                shape: BoxShape.circle,
                color: scheme.surfaceContainerLow,
                gradient: connected
                    ? const LinearGradient(
                        begin: Alignment.topLeft,
                        end: Alignment.bottomRight,
                        colors: [Color(0xFF09856B), Color(0xFF006456)],
                      )
                    : const LinearGradient(
                        begin: Alignment.topLeft,
                        end: Alignment.bottomRight,
                        colors: [Color(0xFF417AFF), Color(0xFF1942AF)],
                      ),
                boxShadow: [
                  BoxShadow(
                    color:
                        (connected ? const Color(0xFF008C77) : connectionAccent)
                            .withValues(alpha: .27),
                    blurRadius: 24,
                    offset: const Offset(0, 7),
                  ),
                ],
              ),
              child: SizedBox.square(
                dimension: size * .73,
                child: Tooltip(
                  message: action,
                  child: FilledButton(
                    key: const Key('connect-button'),
                    onPressed: onPressed,
                    style: FilledButton.styleFrom(
                      backgroundColor: Colors.transparent,
                      disabledBackgroundColor: Colors.transparent,
                      foregroundColor: ink,
                      disabledForegroundColor: ink,
                      shape: const CircleBorder(),
                      padding: EdgeInsets.zero,
                      elevation: 0,
                    ),
                    child: Icon(PhosphorIconsRegular.power, size: size * .22),
                  ),
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _PowerRing extends CustomPainter {
  const _PowerRing({required this.track, required this.active});

  final Color track;
  final bool active;

  @override
  void paint(Canvas canvas, Size size) {
    final center = size.center(Offset.zero);
    final radius = size.shortestSide / 2 - 3;
    final accent = active ? const Color(0xFF09977C) : connectionAccent;
    final line = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = 2
      ..strokeCap = StrokeCap.round
      ..color = track;
    canvas.drawCircle(center, radius - 7, line);
    for (var i = 0; i < 48; i++) {
      final direction = Offset.fromDirection(math.pi * i / 24);
      line.color = accent.withValues(alpha: i % 4 == 0 ? .9 : .32);
      canvas.drawLine(
        center + direction * radius,
        center + direction * (radius - (i % 4 == 0 ? 5 : 2)),
        line,
      );
    }
  }

  @override
  bool shouldRepaint(_PowerRing oldDelegate) =>
      track != oldDelegate.track || active != oldDelegate.active;
}

class _ProfileButton extends StatelessWidget {
  const _ProfileButton({required this.profile, required this.onPressed});

  final Profile? profile;
  final VoidCallback onPressed;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final profile = this.profile;
    return OutlinedButton(
      key: const Key('profile-button'),
      onPressed: onPressed,
      style: OutlinedButton.styleFrom(
        minimumSize: const Size(0, 50),
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
        foregroundColor: scheme.onSurface,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
        side: BorderSide(color: scheme.outlineVariant),
      ),
      child: Row(
        children: [
          DecoratedBox(
            decoration: BoxDecoration(
              color: scheme.primary.withValues(alpha: .10),
              borderRadius: BorderRadius.circular(9),
            ),
            child: SizedBox.square(
              dimension: 32,
              child: Icon(
                PhosphorIconsRegular.hardDrives,
                size: 17,
                color: scheme.primary,
              ),
            ),
          ),
          const SizedBox(width: 9),
          Expanded(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  profile == null
                      ? 'Выбрать профиль'
                      : maskServerInLabel(profile.name, profile.server),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
                if (profile != null)
                  Text(
                    profile.protocolLabel,
                    style: theme.textTheme.labelSmall?.copyWith(
                      color: scheme.onSurfaceVariant,
                    ),
                  ),
              ],
            ),
          ),
          const SizedBox(width: 6),
          Icon(
            PhosphorIconsRegular.caretDown,
            size: 16,
            color: scheme.onSurfaceVariant,
          ),
        ],
      ),
    );
  }
}

class _ServerIp extends StatefulWidget {
  const _ServerIp({super.key, required this.server, required this.resolveName});

  final String server;
  final bool resolveName;

  @override
  State<_ServerIp> createState() => _ServerIpState();
}

class _ServerIpState extends State<_ServerIp> {
  late final _ip = maskedServerIp(
    widget.server,
    resolveName: widget.resolveName,
  );

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final color = theme.colorScheme.onSurfaceVariant;
    return FutureBuilder<String?>(
      future: _ip,
      builder: (context, snapshot) => Wrap(
        spacing: 5,
        runSpacing: 3,
        alignment: WrapAlignment.center,
        crossAxisAlignment: WrapCrossAlignment.center,
        children: [
          Icon(PhosphorIconsRegular.globeSimple, size: 15, color: color),
          Text(
            'IP ${snapshot.data ?? '***'}',
            style: theme.textTheme.bodySmall?.copyWith(color: color),
          ),
        ],
      ),
    );
  }
}

class _TrafficSummary extends StatelessWidget {
  const _TrafficSummary({
    required this.account,
    required this.active,
    required this.delay,
  });

  final TrafficAccount account;
  final bool active;
  final int? delay;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return ListenableBuilder(
      listenable: account,
      builder: (context, _) {
        final down = active ? formatBytes(account.downloadTotal) : '—';
        final up = active ? formatBytes(account.uploadTotal) : '—';
        final downRate = active ? _rate(account.downloadRate) : '—';
        final upRate = active ? _rate(account.uploadRate) : '—';
        return DecoratedBox(
          decoration: BoxDecoration(
            color: scheme.surfaceContainerLowest,
            border: Border.all(color: scheme.outlineVariant),
            borderRadius: BorderRadius.circular(14),
          ),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 9),
            child: IntrinsicHeight(
              child: Row(
                children: [
                  Expanded(
                    child: _Metric(
                      label: 'Принято',
                      value: down,
                      detail: downRate,
                    ),
                  ),
                  const VerticalDivider(width: 12, thickness: 1),
                  Expanded(
                    child: _Metric(label: 'Отдано', value: up, detail: upRate),
                  ),
                  const VerticalDivider(width: 12, thickness: 1),
                  Expanded(
                    child: _Metric(
                      key: const Key('ping-metric'),
                      label: 'Пинг',
                      value: delay == null ? '—' : '$delay мс',
                      detail: ' ',
                    ),
                  ),
                ],
              ),
            ),
          ),
        );
      },
    );
  }

  String _rate(int? bytesPerSecond) =>
      bytesPerSecond == null ? '—' : formatRate(bytesPerSecond);
}

class _Metric extends StatelessWidget {
  const _Metric({
    super.key,
    required this.label,
    required this.value,
    this.detail,
  });

  final String label;
  final String value;
  final String? detail;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final muted = theme.textTheme.labelSmall?.copyWith(
      color: theme.colorScheme.onSurfaceVariant,
    );
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        Row(
          children: [
            Icon(
              label == 'Принято'
                  ? PhosphorIconsRegular.arrowDownLeft
                  : label == 'Отдано'
                  ? PhosphorIconsRegular.arrowUpRight
                  : PhosphorIconsRegular.waveform,
              size: 14,
              color: theme.colorScheme.primary,
            ),
            const SizedBox(width: 4),
            Flexible(child: Text(label, style: muted)),
          ],
        ),
        Text(
          value,
          style: theme.textTheme.bodyMedium?.copyWith(
            fontWeight: FontWeight.w700,
          ),
        ),
        if (detail != null) Text(detail!, style: muted),
      ],
    );
  }
}
