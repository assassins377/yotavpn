import 'dart:math' as math;
import 'dart:ui' show AppExitType;

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:phosphor_icons/phosphor_icons.dart' show PhosphorIconsRegular;

import '../config/app_settings.dart';
import '../core/core_service.dart';
import '../core/masked_server_ip.dart';
import 'app_state.dart';
import 'app_theme.dart';

String statusLabel(CoreStatus s) => switch (s) {
  CoreStatus.stopped => 'Отключено',
  CoreStatus.starting => 'Подключение…',
  CoreStatus.running => 'Подключено',
  CoreStatus.stopping => 'Отключение…',
  CoreStatus.error => 'Ошибка',
};

class HomeScreen extends StatelessWidget {
  const HomeScreen({super.key, required this.state, required this.onOpenProfiles});

  final AppState state;
  final VoidCallback onOpenProfiles;

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, constraints) {
      final wide = !state.isAndroid && constraints.maxWidth >= 600;
      final top = wide ? 16.0 : (constraints.maxHeight * .19).clamp(24.0, 112.0);
      final bottom = wide ? 44.0 : 28.0;
      return SingleChildScrollView(
        padding: EdgeInsets.fromLTRB(18, top, 18, bottom),
        child: ConstrainedBox(
          constraints: BoxConstraints(minHeight: math.max(0, constraints.maxHeight - top - bottom)),
          child: Align(
            alignment: wide ? Alignment.center : Alignment.topCenter,
            child: ConstrainedBox(
              constraints: BoxConstraints(maxWidth: wide ? 300 : 274),
              child: _ConnectionControls(state: state, wide: wide, onOpenProfiles: onOpenProfiles),
            ),
          ),
        ),
      );
    },
  );
}

class _ConnectionControls extends StatelessWidget {
  const _ConnectionControls({required this.state, required this.wide, required this.onOpenProfiles});

  final AppState state;
  final bool wide;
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
    final running = status == CoreStatus.running;
    final busy = status == CoreStatus.starting || status == CoreStatus.stopping;
    final minSize = Size(0, wide ? 42 : 44);
    final shape = RoundedRectangleBorder(borderRadius: BorderRadius.circular(9));
    final indicator = switch (status) {
      CoreStatus.running => statusColors.connected,
      CoreStatus.starting || CoreStatus.stopping => statusColors.connecting,
      CoreStatus.error => statusColors.error,
      CoreStatus.stopped => scheme.outline,
    };

    return Column(
      key: const Key('connection-panel'),
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Semantics(
          header: true,
          liveRegion: true,
          child: Wrap(
            spacing: 9,
            runSpacing: 4,
            crossAxisAlignment: WrapCrossAlignment.center,
            alignment: WrapAlignment.center,
            children: [
              DecoratedBox(
                decoration: BoxDecoration(
                  color: reconnecting ? statusColors.connecting : indicator,
                  shape: BoxShape.circle,
                ),
                child: const SizedBox.square(dimension: 9),
              ),
              Text(
                reconnecting ? 'Переподключение…' : statusLabel(status),
                textAlign: TextAlign.center,
                style: theme.textTheme.headlineMedium?.copyWith(
                  fontSize: wide ? 31 : 28,
                  fontWeight: FontWeight.w700,
                  letterSpacing: -1,
                  height: 1.17,
                ),
              ),
            ],
          ),
        ),
        if (running && !reconnecting && active != null) ...[
          const SizedBox(height: 8),
          _ConnectionDetails(
            key: ValueKey((active.server, state.diagnostics)),
            server: active.server,
            delayMs: state.connectionDelayMs,
            resolveName: state.diagnostics != null,
          ),
        ],
        SizedBox(height: wide ? 21 : 18),
        OutlinedButton(
          key: const Key('profile-button'),
          onPressed: onOpenProfiles,
          style: OutlinedButton.styleFrom(
            minimumSize: minSize,
            tapTargetSize: MaterialTapTargetSize.shrinkWrap,
            padding: const EdgeInsets.symmetric(horizontal: 11, vertical: 8),
            shape: shape,
            side: BorderSide(color: scheme.outlineVariant),
            foregroundColor: scheme.onSurface,
          ),
          child: Row(
            children: [
              Icon(PhosphorIconsRegular.hardDrives, size: 17, color: scheme.onSurfaceVariant),
              const SizedBox(width: 9),
              Expanded(
                child: Text(
                  profile == null ? 'Профиль не выбран' : maskServerInLabel(profile.name, profile.server),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
              ),
              if (profile != null) ...[
                const SizedBox(width: 6),
                ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: 86),
                  child: Text(
                    profile.protocolLabel,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: theme.textTheme.labelSmall?.copyWith(color: scheme.onSurfaceVariant),
                  ),
                ),
              ],
              const SizedBox(width: 6),
              Icon(PhosphorIconsRegular.caretRight, size: 16, color: scheme.onSurfaceVariant),
            ],
          ),
        ),
        const SizedBox(height: 8),
        FilledButton(
          key: const Key('connect-button'),
          onPressed: (busy && !reconnecting) || state.restartingElevated ? null : state.toggle,
          style: FilledButton.styleFrom(
            minimumSize: minSize,
            tapTargetSize: MaterialTapTargetSize.shrinkWrap,
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
            shape: shape,
            side: running ? BorderSide(color: scheme.outlineVariant) : null,
            backgroundColor: running ? scheme.surface : scheme.primary,
            foregroundColor: running ? scheme.onSurface : scheme.onPrimary,
          ),
          child: Text(
            reconnecting
                ? 'Отменить'
                : switch (status) {
                    CoreStatus.running => 'Отключить',
                    CoreStatus.starting => 'Подключаем…',
                    CoreStatus.stopping => 'Отключаем…',
                    CoreStatus.stopped || CoreStatus.error => 'Подключить',
                  },
            textAlign: TextAlign.center,
          ),
        ),
        if (state.reconnectNote case final note?) ...[
          const SizedBox(height: 8),
          Text(
            note,
            key: const Key('reconnect-note'),
            style: theme.textTheme.bodySmall?.copyWith(color: scheme.onSurfaceVariant),
          ),
        ],
        if (state.lastError case final error? when !reconnecting) ...[
          const SizedBox(height: 10),
          Text(error, style: theme.textTheme.bodySmall?.copyWith(color: scheme.error)),
        ],
        if (state.needsWindowsElevation && state.settings.mode == ConnectionMode.tun)
          TextButton(
            onPressed: state.restartingElevated
                ? null
                : () async {
                    if (await state.restartAsAdministrator()) {
                      await ServicesBinding.instance.exitApplication(AppExitType.cancelable);
                    }
                  },
            child: const Text('Перезапустить от имени администратора', textAlign: TextAlign.center),
          ),
      ],
    );
  }
}

class _ConnectionDetails extends StatefulWidget {
  const _ConnectionDetails({super.key, required this.server, required this.delayMs, required this.resolveName});

  final String server;
  final int? delayMs;
  final bool resolveName;

  @override
  State<_ConnectionDetails> createState() => _ConnectionDetailsState();
}

class _ConnectionDetailsState extends State<_ConnectionDetails> {
  late final Future<String?> _ip = maskedServerIp(widget.server, resolveName: widget.resolveName);

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final color = theme.colorScheme.onSurfaceVariant;
    final style = theme.textTheme.bodySmall?.copyWith(color: color);
    final delay = widget.delayMs;

    Widget metric(IconData icon, String label) => Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Icon(icon, size: 15, color: color),
        const SizedBox(width: 4),
        Flexible(child: Text(label, style: style)),
      ],
    );

    return Wrap(
      alignment: WrapAlignment.center,
      spacing: 12,
      runSpacing: 4,
      children: [
        metric(PhosphorIconsRegular.gauge, delay == null ? 'Пинг —' : 'Пинг $delay мс'),
        FutureBuilder<String?>(
          future: _ip,
          builder: (context, snapshot) => metric(PhosphorIconsRegular.globeSimple, 'IP ${snapshot.data ?? '***'}'),
        ),
      ],
    );
  }
}
