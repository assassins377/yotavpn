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
    final scheme = Theme.of(context).colorScheme;
    // While connected this is the profile the connection was STARTED with.
    final p = state.effectiveProfile;
    final detour = p == null ? null : state.effectiveDetourOf(p);
    final running = state.status == CoreStatus.running;
    final diagnostics = state.diagnostics;
    final busy = state.status == CoreStatus.starting || state.status == CoreStatus.stopping;
    final st = StatusColors.of(context);
    final (color, onColor) = running
        ? (st.connected, st.onConnected)
        : state.status == CoreStatus.error
        ? (st.error, st.onError)
        : busy
        ? (st.connecting, st.onConnecting)
        : (st.idle, st.onIdle);
    return Center(
      child: SingleChildScrollView(
        padding: const EdgeInsets.all(24),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            SizedBox(
              width: 180,
              height: 180,
              child: FilledButton(
                key: const Key('connect-button'),
                style: FilledButton.styleFrom(
                  shape: const CircleBorder(),
                  backgroundColor: color,
                  foregroundColor: onColor,
                  disabledBackgroundColor: color,
                  disabledForegroundColor: onColor,
                  elevation: 2,
                ),
                onPressed: busy || state.restartingElevated ? null : state.toggle,
                child: busy
                    ? const CircularProgressIndicator()
                    : Icon(Icons.power_settings_new, size: 72, color: onColor),
              ),
            ),
            const SizedBox(height: 24),
            Text(
              statusLabel(state.status),
              style: Theme.of(context).textTheme.headlineSmall?.copyWith(
                color: running
                    ? st.connected
                    : state.status == CoreStatus.error
                    ? scheme.error
                    : busy
                    ? st.connecting
                    : scheme.onSurface,
                fontWeight: FontWeight.w600,
              ),
            ),
            if (state.lastError != null) ...[
              const SizedBox(height: 8),
              Text(
                state.lastError!,
                style: TextStyle(color: scheme.error),
                textAlign: TextAlign.center,
              ),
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
                child: const Text('Перезапустить от имени администратора'),
              ),
            const SizedBox(height: 24),
            Card(
              child: ListTile(
                leading: const Icon(Icons.dns),
                title: Text(p?.name ?? 'Профиль не выбран'),
                subtitle: Text(
                  p == null
                      ? 'Добавьте ссылку vless:// или hy2://'
                      : [
                          '${p.protocolLabel} • ${p.displayAddress}',
                          if (detour != null) 'через ${detour.name}',
                        ].join(' • '),
                ),
                trailing: const Icon(Icons.chevron_right),
                onTap: onOpenProfiles,
              ),
            ),
            const SizedBox(height: 8),
            // While connected this shows what the connection was STARTED with, not
            // the (possibly already changed) setting.
            Text(
              'Режим: ${modeLabel(state.effectiveSettings.mode)}'
              '${state.effectiveSettings.ruDirect ? ' • РФ напрямую' : ''}',
              key: const Key('mode-label'),
              style: Theme.of(context).textTheme.bodySmall,
            ),
            if (state.reconnectNote != null)
              Padding(
                padding: const EdgeInsets.only(top: 4),
                child: Text(
                  state.reconnectNote!,
                  key: const Key('reconnect-note'),
                  style: Theme.of(context).textTheme.bodySmall?.copyWith(color: scheme.tertiary),
                  textAlign: TextAlign.center,
                ),
              ),
            if (running && diagnostics != null) DiagnosticsPanel(key: ObjectKey(diagnostics), diagnostics: diagnostics),
          ],
        ),
      ),
    );
  }
}
