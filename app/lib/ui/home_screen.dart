import 'dart:math' as math;
import 'dart:ui' show AppExitType;

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:phosphor_icons/phosphor_icons.dart' show PhosphorIconsRegular;

import '../config/app_settings.dart';
import '../core/core_diagnostics.dart';
import '../core/core_service.dart';
import '../core/masked_server_ip.dart';
import '../profiles/profile.dart';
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
        const verticalPadding = 20.0;
        final wide = constraints.maxWidth >= 600;
        final ringSize = wide
            ? 184.0
            : (constraints.maxWidth * .54).clamp(132.0, 192.0);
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
      _ when reconnecting => statusColors.connecting,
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
                      reconnecting ? 'Переподключение…' : statusLabel(status),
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
          key: ObjectKey(diagnostics),
          diagnostics: diagnostics,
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
        if (state.lastError case final error?) ...[
          const SizedBox(height: 10),
          Text(
            error,
            style: theme.textTheme.bodySmall?.copyWith(color: scheme.error),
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
    final ink = connected ? const Color(0xFFFFFFFF) : scheme.onSurfaceVariant;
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
                        colors: [Color(0xFFE97F52), Color(0xFFBA4A28)],
                      )
                    : null,
                boxShadow: connected
                    ? [
                        BoxShadow(
                          color: connectionAccent.withValues(alpha: .27),
                          blurRadius: 24,
                          offset: const Offset(0, 7),
                        ),
                      ]
                    : null,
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
    final radius = size.shortestSide / 2 - 1;
    final line = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1.5
      ..strokeCap = StrokeCap.round
      ..color = track;
    canvas.drawCircle(center, radius, line);
    if (active) {
      line.color = connectionAccent;
      canvas.drawArc(
        Rect.fromCircle(center: center, radius: radius),
        -math.pi / 2,
        math.pi * 1.5,
        false,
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
              color: connectionAccent.withValues(alpha: .10),
              borderRadius: BorderRadius.circular(9),
            ),
            child: const SizedBox.square(
              dimension: 32,
              child: Icon(
                PhosphorIconsRegular.hardDrives,
                size: 17,
                color: connectionAccent,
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

class _TrafficSummary extends StatefulWidget {
  const _TrafficSummary({
    super.key,
    required this.diagnostics,
    required this.delay,
  });

  final CoreDiagnostics? diagnostics;
  final int? delay;

  @override
  State<_TrafficSummary> createState() => _TrafficSummaryState();
}

class _TrafficSummaryState extends State<_TrafficSummary> {
  Stream<TrafficSample>? _traffic;
  var _retrying = false;

  @override
  void initState() {
    super.initState();
    _traffic = widget.diagnostics?.traffic();
  }

  @override
  void didUpdateWidget(covariant _TrafficSummary oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.diagnostics != widget.diagnostics) {
      _retrying = false;
      _traffic = widget.diagnostics?.traffic();
    }
  }

  void _retryTraffic() {
    if (_retrying || !mounted || widget.diagnostics == null) return;
    _retrying = true;
    Future<void>.delayed(const Duration(seconds: 2), () {
      if (!mounted) return;
      setState(() {
        _retrying = false;
        _traffic = widget.diagnostics?.traffic();
      });
    });
  }

  String _rate(int? bytesPerSecond) {
    if (bytesPerSecond == null) return '—';
    final megabits = bytesPerSecond * 8 / 1000000;
    return '${megabits.toStringAsFixed(1).replaceAll('.', ',')} Мбит/с';
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return StreamBuilder<TrafficSample>(
      stream: _traffic,
      builder: (context, snapshot) {
        if (snapshot.hasError) {
          WidgetsBinding.instance.addPostFrameCallback((_) => _retryTraffic());
        }
        final sample = snapshot.data;
        final delay = widget.delay;
        return DecoratedBox(
          decoration: BoxDecoration(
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
                      label: 'Приём',
                      value: _rate(sample?.download),
                    ),
                  ),
                  const VerticalDivider(width: 12, thickness: 1),
                  Expanded(
                    child: _Metric(
                      label: 'Отдача',
                      value: _rate(sample?.upload),
                    ),
                  ),
                  const VerticalDivider(width: 12, thickness: 1),
                  Expanded(
                    child: _Metric(
                      key: const Key('ping-metric'),
                      label: 'Пинг',
                      value: delay == null ? '—' : '$delay мс',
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
}

class _Metric extends StatelessWidget {
  const _Metric({super.key, required this.label, required this.value});

  final String label;
  final String value;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        Text(
          label,
          style: theme.textTheme.labelSmall?.copyWith(
            color: theme.colorScheme.onSurfaceVariant,
          ),
        ),
        Text(
          value,
          style: theme.textTheme.bodyMedium?.copyWith(
            fontWeight: FontWeight.w700,
          ),
        ),
      ],
    );
  }
}
