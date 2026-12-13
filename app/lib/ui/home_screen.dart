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
    final details = Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _ProfileCard(state: state, onOpenProfiles: onOpenProfiles),
        if (state.status == CoreStatus.running && diagnostics != null) ...[
          const SizedBox(height: 16),
          Card(
            margin: EdgeInsets.zero,
            child: Padding(
              padding: const EdgeInsets.all(18),
              child: DiagnosticsPanel(key: ObjectKey(diagnostics), diagnostics: diagnostics),
            ),
          ),
        ],
      ],
    );
    final connection = _ConnectionCard(state: state);
    return LayoutBuilder(
      builder: (context, constraints) {
        final wide = constraints.maxWidth >= 720;
        return SingleChildScrollView(
          padding: EdgeInsets.all(wide ? 28 : 16),
          child: wide
              ? Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Expanded(flex: 6, child: connection),
                    const SizedBox(width: 20),
                    Expanded(flex: 5, child: details),
                  ],
                )
              : Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [connection, const SizedBox(height: 16), details],
                ),
        );
      },
    );
  }
}

class _ConnectionCard extends StatelessWidget {
  const _ConnectionCard({required this.state});

  final AppState state;

  @override
  Widget build(BuildContext context) {
    final status = state.status;
    final running = status == CoreStatus.running;
    final busy = status == CoreStatus.starting || status == CoreStatus.stopping;
    final tone = switch (status) {
      CoreStatus.running => StatusColors.dark.connected,
      CoreStatus.starting || CoreStatus.stopping => StatusColors.dark.connecting,
      CoreStatus.error => StatusColors.dark.error,
      CoreStatus.stopped => const Color(0xFFC9DCFF),
    };
    final action = switch (status) {
      CoreStatus.running => 'Отключить VPN',
      CoreStatus.starting => 'Подключаем VPN…',
      CoreStatus.stopping => 'Отключаем VPN…',
      CoreStatus.stopped || CoreStatus.error => 'Подключить VPN',
    };
    final heading = Theme.of(context).textTheme.headlineMedium
        ?.copyWith(color: Colors.white, fontWeight: FontWeight.w700);

    return ClipRRect(
      borderRadius: BorderRadius.circular(26),
      child: DecoratedBox(
        decoration: BoxDecoration(
          gradient: RadialGradient(
            center: const Alignment(1, -1),
            radius: 1.35,
            colors: [running ? const Color(0xFF245775) : const Color(0xFF22599D), const Color(0xFF111F3A)],
          ),
        ),
        child: Stack(
          children: [
            Positioned(
              top: -136,
              right: -104,
              child: IgnorePointer(
                child: Container(
                  width: 298,
                  height: 298,
                  decoration: BoxDecoration(
                    shape: BoxShape.circle,
                    border: Border.all(color: const Color(0x26B6D2FF), width: 28),
                  ),
                ),
              ),
            ),
            Padding(
              padding: const EdgeInsets.all(22),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Align(
                    alignment: Alignment.centerLeft,
                    child: DecoratedBox(
                      decoration: BoxDecoration(
                        color: const Color(0x1FFFFFFF),
                        border: Border.all(color: const Color(0x33FFFFFF)),
                        borderRadius: BorderRadius.circular(18),
                      ),
                      child: Padding(
                        padding: const EdgeInsets.all(13),
                        child: Icon(
                          running ? Icons.verified_user_outlined : Icons.shield_outlined,
                          color: tone,
                          size: 28,
                        ),
                      ),
                    ),
                  ),
                  const SizedBox(height: 16),
                  Semantics(liveRegion: true, child: Text(statusLabel(status), style: heading)),
                  const SizedBox(height: 20),
                  FilledButton.icon(
                    key: const Key('connect-button'),
                    onPressed: busy || state.restartingElevated ? null : state.toggle,
                    style: FilledButton.styleFrom(
                      minimumSize: const Size(0, 52),
                      backgroundColor: const Color(0xFFE9F1FF),
                      foregroundColor: const Color(0xFF153764),
                      disabledBackgroundColor: const Color(0x33FFFFFF),
                      disabledForegroundColor: Colors.white,
                    ),
                    icon: busy
                        ? const SizedBox.square(
                            dimension: 18,
                            child: CircularProgressIndicator(strokeWidth: 2, color: Colors.white),
                          )
                        : const Icon(Icons.power_settings_new, size: 20),
                    label: Text(action, textAlign: TextAlign.center),
                  ),
                  if (state.lastError case final error?) ...[
                    const SizedBox(height: 12),
                    Text(error, style: TextStyle(color: StatusColors.dark.error)),
                  ],
                  if (state.needsWindowsElevation && state.settings.mode == ConnectionMode.tun) ...[
                    const SizedBox(height: 8),
                    TextButton(
                      style: TextButton.styleFrom(
                        foregroundColor: Colors.white,
                        disabledForegroundColor: const Color(0xB3FFFFFF),
                      ),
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
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _ProfileCard extends StatelessWidget {
  const _ProfileCard({required this.state, required this.onOpenProfiles});

  final AppState state;
  final VoidCallback onOpenProfiles;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final profile = state.effectiveProfile;
    final detour = profile == null ? null : state.effectiveDetourOf(profile);

    return Card(
      margin: EdgeInsets.zero,
      clipBehavior: Clip.antiAlias,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(18, 16, 18, 0),
            child: Text('Профиль подключения', style: theme.textTheme.titleSmall),
          ),
          ListTile(
            contentPadding: const EdgeInsets.symmetric(horizontal: 18, vertical: 5),
            leading: Container(
              padding: const EdgeInsets.all(10),
              decoration: BoxDecoration(color: scheme.primaryContainer, borderRadius: BorderRadius.circular(12)),
              child: Icon(Icons.dns_outlined, color: scheme.onPrimaryContainer, size: 20),
            ),
            title: Text(profile?.name ?? 'Профиль не выбран', maxLines: 2, overflow: TextOverflow.ellipsis),
            subtitle: Text(
              profile == null
                  ? 'Добавьте ссылку на сервер'
                  : [
                      '${profile.protocolLabel} · ${profile.displayAddress}',
                      if (detour != null) 'через ${detour.name}',
                    ].join(' · '),
            ),
            trailing: const Icon(Icons.chevron_right),
            onTap: onOpenProfiles,
          ),
          const Divider(height: 1),
          Padding(
            padding: const EdgeInsets.fromLTRB(18, 12, 18, 14),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  'Режим: ${modeLabel(state.effectiveSettings.mode)}'
                  '${state.effectiveSettings.ruDirect ? ' · РФ напрямую' : ''}',
                  key: const Key('mode-label'),
                  style: theme.textTheme.bodyMedium?.copyWith(color: scheme.onSurfaceVariant),
                ),
                if (state.reconnectNote case final note?) ...[
                  const SizedBox(height: 6),
                  Text(
                    note,
                    key: const Key('reconnect-note'),
                    style: theme.textTheme.bodySmall?.copyWith(color: scheme.tertiary),
                  ),
                ],
              ],
            ),
          ),
        ],
      ),
    );
  }
}
