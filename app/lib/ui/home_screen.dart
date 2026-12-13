import 'dart:ui' show AppExitType;

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../config/app_settings.dart';
import '../core/core_service.dart';
import 'app_state.dart';
import 'app_theme.dart';
import 'diagnostics_panel.dart';

String statusLabel(CoreStatus s) => switch (s) {
  CoreStatus.stopped => 'Отключено',
  CoreStatus.starting => 'Подключение…',
  CoreStatus.running => 'Подключено',
  CoreStatus.stopping => 'Отключение…',
  CoreStatus.error => 'Ошибка',
};

String modeLabel(ConnectionMode m) => m == ConnectionMode.tun ? 'TUN' : 'системный прокси';

class HomeScreen extends StatelessWidget {
  const HomeScreen({super.key, required this.state, required this.onOpenProfiles});

  final AppState state;
  final VoidCallback onOpenProfiles;

  @override
  Widget build(BuildContext context) {
    final diagnostics = state.diagnostics;
    return LayoutBuilder(
      builder: (context, constraints) {
        final spacious = constraints.maxWidth >= 600;
        return SingleChildScrollView(
          padding: EdgeInsets.fromLTRB(18, spacious ? (constraints.maxHeight * .21).clamp(32.0, 148.0) : 34, 18, 28),
          child: Align(
            alignment: Alignment.topCenter,
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 560),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  _StatusHeading(status: state.status, spacious: spacious),
                  const SizedBox(height: 24),
                  _ConnectionPanel(state: state, onOpenProfiles: onOpenProfiles),
                  if (state.status == CoreStatus.running && diagnostics != null) ...[
                    const SizedBox(height: 14),
                    Card(
                      margin: EdgeInsets.zero,
                      child: Padding(
                        padding: const EdgeInsets.all(18),
                        child: DiagnosticsPanel(key: ObjectKey(diagnostics), diagnostics: diagnostics),
                      ),
                    ),
                  ],
                ],
              ),
            ),
          ),
        );
      },
    );
  }
}

class _StatusHeading extends StatelessWidget {
  const _StatusHeading({required this.status, required this.spacious});

  final CoreStatus status;
  final bool spacious;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = StatusColors.of(context);
    final (symbol, color) = switch (status) {
      CoreStatus.running => (Icons.verified_user_outlined, colors.connected),
      CoreStatus.starting || CoreStatus.stopping => (Icons.sync, colors.connecting),
      CoreStatus.error => (Icons.error_outline, colors.error),
      CoreStatus.stopped => (Icons.shield_outlined, theme.colorScheme.primary),
    };
    return Semantics(
      header: true,
      liveRegion: true,
      child: Wrap(
        alignment: WrapAlignment.center,
        crossAxisAlignment: WrapCrossAlignment.center,
        spacing: 13,
        runSpacing: 8,
        children: [
          Icon(symbol, color: color, size: spacious ? 30 : 26),
          Text(
            statusLabel(status),
            textAlign: TextAlign.center,
            style: theme.textTheme.headlineLarge?.copyWith(
              fontFamily: displayFont,
              fontSize: spacious ? 42 : 34,
              color: theme.colorScheme.onSurface,
              fontWeight: FontWeight.w400,
              letterSpacing: -.7,
              height: 1.16,
            ),
          ),
        ],
      ),
    );
  }
}

class _ConnectionPanel extends StatelessWidget {
  const _ConnectionPanel({required this.state, required this.onOpenProfiles});

  final AppState state;
  final VoidCallback onOpenProfiles;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final profile = state.effectiveProfile;
    final detour = profile == null ? null : state.effectiveDetourOf(profile);
    final mode = Text(
      'Режим: ${modeLabel(state.effectiveSettings.mode)}'
      '${state.effectiveSettings.ruDirect ? ' · РФ напрямую' : ''}',
      key: const Key('mode-label'),
      style: theme.textTheme.bodyMedium?.copyWith(color: scheme.onSurfaceVariant),
    );
    final running = state.status == CoreStatus.running;
    final busy = state.status == CoreStatus.starting || state.status == CoreStatus.stopping;
    final action = FilledButton.icon(
      key: const Key('connect-button'),
      onPressed: busy || state.restartingElevated ? null : state.toggle,
      style: FilledButton.styleFrom(
        minimumSize: const Size(0, 48),
        padding: const EdgeInsets.symmetric(horizontal: 17, vertical: 12),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(11)),
        backgroundColor: running ? scheme.surfaceContainerHigh : null,
        foregroundColor: running ? scheme.onSurface : null,
      ),
      icon: busy
          ? SizedBox.square(dimension: 17, child: CircularProgressIndicator(strokeWidth: 2, color: scheme.primary))
          : const Icon(Icons.power_settings_new, size: 18),
      label: Text(switch (state.status) {
        CoreStatus.running => 'Отключить VPN',
        CoreStatus.starting => 'Подключаем VPN…',
        CoreStatus.stopping => 'Отключаем VPN…',
        CoreStatus.stopped || CoreStatus.error => 'Подключить VPN',
      }, textAlign: TextAlign.center),
    );
    return DecoratedBox(
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(18),
        boxShadow: theme.brightness == Brightness.light
            ? const [BoxShadow(color: Color(0x0E33251D), blurRadius: 24, offset: Offset(0, 5))]
            : const [],
      ),
      child: Card(
        key: const Key('connection-panel'),
        margin: EdgeInsets.zero,
        clipBehavior: Clip.antiAlias,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            ListTile(
              contentPadding: const EdgeInsets.fromLTRB(17, 11, 13, 11),
              leading: DecoratedBox(
                decoration: BoxDecoration(color: scheme.surfaceContainer, borderRadius: BorderRadius.circular(10)),
                child: Padding(
                  padding: const EdgeInsets.all(10),
                  child: Icon(Icons.dns_outlined, color: scheme.onSurfaceVariant, size: 20),
                ),
              ),
              title: Text(profile?.name ?? 'Профиль не выбран', maxLines: 2, overflow: TextOverflow.ellipsis),
              subtitle: Text(
                profile == null
                    ? 'Добавьте ссылку на сервер'
                    : [
                        '${profile.protocolLabel} · ${profile.displayAddress}',
                        if (detour != null) 'через ${detour.name}',
                      ].join(' · '),
                maxLines: 3,
                overflow: TextOverflow.ellipsis,
              ),
              trailing: Icon(Icons.chevron_right, color: scheme.onSurfaceVariant),
              onTap: onOpenProfiles,
            ),
            const Divider(height: 1),
            Padding(
              padding: const EdgeInsets.fromLTRB(17, 12, 17, 12),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  LayoutBuilder(
                    builder: (context, constraints) {
                      if (constraints.maxWidth >= 425 && MediaQuery.textScalerOf(context).scale(14) <= 18) {
                        return Row(
                          children: [
                            Expanded(child: mode),
                            const SizedBox(width: 12),
                            action,
                          ],
                        );
                      }
                      return Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [mode, const SizedBox(height: 10), action],
                      );
                    },
                  ),
                  if (state.reconnectNote case final note?) ...[
                    const SizedBox(height: 8),
                    Text(
                      note,
                      key: const Key('reconnect-note'),
                      style: theme.textTheme.bodySmall?.copyWith(color: scheme.tertiary),
                    ),
                  ],
                  if (state.lastError case final error?) ...[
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
              ),
            ),
          ],
        ),
      ),
    );
  }
}
