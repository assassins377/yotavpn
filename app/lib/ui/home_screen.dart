import 'package:material_ui/material_ui.dart';

import '../core/core_service.dart';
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
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final p = state.selected;
    final running = state.status == CoreStatus.running;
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
                onPressed: busy ? null : state.toggle,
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
            const SizedBox(height: 24),
            Card(
              child: ListTile(
                leading: const Icon(Icons.dns),
                title: Text(p?.name ?? 'Профиль не выбран'),
                subtitle: Text(
                  p == null ? 'Добавьте ссылку vless:// или hy2://' : '${p.protocolLabel} • ${p.displayAddress}',
                ),
                trailing: const Icon(Icons.chevron_right),
                onTap: onOpenProfiles,
              ),
            ),
            const SizedBox(height: 8),
            Text(
              'Режим: ${state.settings.mode.name == 'tun' ? 'TUN' : 'системный прокси'}'
              '${state.settings.ruDirect ? ' • РФ напрямую' : ''}',
              style: Theme.of(context).textTheme.bodySmall,
            ),
            // TODO: up/down speed via Clash API (127.0.0.1:9090/traffic).
          ],
        ),
      ),
    );
  }
}
