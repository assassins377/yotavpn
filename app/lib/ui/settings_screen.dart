import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:phosphor_icons/phosphor_icons.dart' show PhosphorIconsRegular;

import '../config/app_settings.dart';
import '../config/config_generator.dart';
import '../platform/system_proxy.dart';
import '../profiles/profile_store.dart' show ProfileStorageException;
import 'app_state.dart';
import 'running_apps_dialog.dart';

class SettingsScreen extends StatelessWidget {
  const SettingsScreen({
    super.key,
    required this.state,
    this.shortcuts = const [],
  });
  final AppState state;
  final List<Widget> shortcuts;

  static const _windows = MethodChannel('io.yotavpn/windows');

  Future<void> _save(
    BuildContext context,
    AppSettings Function(AppSettings) update,
  ) async {
    try {
      await state.updateSettings(update);
    } on ProfileStorageException catch (error) {
      if (context.mounted) {
        ScaffoldMessenger.of(context)
            .showSnackBar(SnackBar(content: Text(error.message)));
      }
    }
  }

  Future<void> _pickExecutable(
    BuildContext context, {
    bool running = false,
  }) async {
    try {
      final path = await (running
          ? showDialog<String>(
              context: context,
              builder: (context) => RunningAppsDialog(
                selected: state.settings.directAppPaths,
                loadPaths: () async =>
                    await _windows.invokeListMethod<String>(
                      'listRunningExecutables',
                    ) ??
                    [],
              ),
            )
          : _windows.invokeMethod<String>('pickExecutable'));
      if (path == null || !context.mounted) return;
      if (!isWindowsExecutablePath(path)) {
        throw const FormatException('Требуется файл .exe');
      }
      await _save(context, (current) {
        if (current.directAppPaths.any(
          (existing) => existing.toLowerCase() == path.toLowerCase(),
        )) {
          return current;
        }
        return current.copyWith(
          directAppPaths: [...current.directAppPaths, path],
        );
      });
    } catch (_) {
      if (context.mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text(
              'Не удалось добавить приложение. Выберите файл .exe.',
            ),
          ),
        );
      }
    }
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: state.settingsScreenListenable,
    builder: (context, _) {
      final s = state.settings;
      final android = state.isAndroid;
      // Settings are only editable once the stored values are loaded, so a change
      // can never be based on (and overwrite with) default values.
      final locked = state.isLoadingProfiles || state.settingsLoadError != null;
      final busy = state.isActive || locked;
      return ListView(
        children: [
          if (shortcuts.isNotEmpty) ...[...shortcuts, const Divider()],
          SwitchListTile(
            title: const Text('Автопереподключение'),
            subtitle: const Text(
              'Восстановить соединение после обрыва, пока приложение запущено',
            ),
            value: s.autoReconnect,
            onChanged: locked
                ? null
                : (value) => _save(
                    context,
                    (current) => current.copyWith(autoReconnect: value),
                  ),
          ),
          const ListTile(title: Text('Режим подключения')),
          RadioGroup<ConnectionMode>(
            groupValue: s.mode,
            onChanged: (v) {
              if (locked || v == null) return;
              // Android only supports TUN; never switch it to the system proxy.
              if (android && v != ConnectionMode.tun) return;
              _save(context, (c) => c.copyWith(mode: v));
            },
            child: Column(
              children: [
                RadioListTile(
                  value: ConnectionMode.tun,
                  title: const Text('TUN (весь трафик)'),
                  subtitle: Text(
                    android
                        ? 'На Android весь трафик всегда идёт через VPN-туннель (TUN)'
                        : state.isWindows
                        ? 'На Windows нужны права администратора'
                        : 'На Linux нужен компонент TUN и доступ к группе yotavpn',
                  ),
                ),
                if (!android)
                  RadioListTile(
                    value: ConnectionMode.systemProxy,
                    title: const Text('Системный прокси'),
                    subtitle: Text(
                      state.systemProxy is KdeSystemProxy
                          ? 'KDE Plasma · 127.0.0.1:${s.proxyPort} · без прав администратора'
                          : '127.0.0.1:${s.proxyPort}, без прав администратора (Windows/Linux)',
                    ),
                  ),
              ],
            ),
          ),
          if (state.isWindows && s.mode == ConnectionMode.tun) ...[
            ListTile(
              title: const Text('Приложения напрямую'),
              subtitle: const Text(
                'Соединения выбранных программ идут напрямую. Изменения применятся после ручного переподключения.',
              ),
              trailing: IconButton(
                tooltip: 'Добавить .exe',
                onPressed: locked ? null : () => _pickExecutable(context),
                icon: const Icon(PhosphorIconsRegular.plus),
              ),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
              child: Align(
                alignment: Alignment.centerLeft,
                child: OutlinedButton.icon(
                  onPressed: locked
                      ? null
                      : () => _pickExecutable(context, running: true),
                  icon: const Icon(PhosphorIconsRegular.squaresFour),
                  label: const Text('Выбрать запущенное приложение'),
                ),
              ),
            ),
            for (final path in s.directAppPaths)
              ListTile(
                title: Text(path.split(r'\').last),
                subtitle: Text(path),
                trailing: IconButton(
                  tooltip: 'Убрать из исключений',
                  onPressed: locked
                      ? null
                      : () => _save(
                          context,
                          (current) => current.copyWith(
                            directAppPaths: current.directAppPaths
                                .where((value) => value != path)
                                .toList(),
                          ),
                        ),
                  icon: const Icon(PhosphorIconsRegular.minusCircle),
                ),
              ),
          ],
          const Divider(),
          SwitchListTile(
            title: const Text('Российские сайты напрямую'),
            subtitle: const Text('.ru / .su / .рф и geoip:ru мимо прокси'),
            value: s.ruDirect,
            onChanged: busy
                ? null
                : (v) => _save(context, (c) => c.copyWith(ruDirect: v)),
          ),
          ListTile(
            title: const Text('DNS через прокси (DoH)'),
            subtitle: Text(s.dohServer),
          ),
          SwitchListTile(
            key: const Key('ipv6-switch'),
            title: const Text('Поддержка IPv6'),
            subtitle: const Text(
              'Включайте, только если сервер поддерживает IPv6',
            ),
            value: s.enableIpv6,
            onChanged: busy
                ? null
                : (v) => _save(context, (c) => c.copyWith(enableIpv6: v)),
          ),
          SwitchListTile(
            key: const Key('block-quic-switch'),
            title: const Text('Блокировать QUIC (UDP 443)'),
            subtitle: const Text(
              'Переключает YouTube и браузер на TCP — часто ускоряет работу поверх Hysteria2',
            ),
            value: s.blockQuic,
            onChanged: busy
                ? null
                : (v) => _save(context, (c) => c.copyWith(blockQuic: v)),
          ),
          const ListTile(
            title: Text('Hysteria2: скорость канала, Мбит/с'),
            subtitle: Text(
              '0 — авто (BBR); укажите реальную скорость канала для Brutal',
            ),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 0, 16, 12),
            child: Row(
              children: [
                Expanded(
                  child: MbpsField(
                    key: const Key('hy2-up'),
                    label: 'Отдача (up_mbps)',
                    value: s.hy2UpMbps,
                    enabled: !busy,
                    onChanged: (v) =>
                        _save(context, (c) => c.copyWith(hy2UpMbps: v)),
                  ),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: MbpsField(
                    key: const Key('hy2-down'),
                    label: 'Загрузка (down_mbps)',
                    value: s.hy2DownMbps,
                    enabled: !busy,
                    onChanged: (v) =>
                        _save(context, (c) => c.copyWith(hy2DownMbps: v)),
                  ),
                ),
              ],
            ),
          ),
          const Divider(),
          const ListTile(title: Text('Тема оформления')),
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 0, 16, 12),
            child: SegmentedButton<ThemePreference>(
              key: const Key('theme-selector'),
              segments: const [
                ButtonSegment(
                  value: ThemePreference.system,
                  label: Text('Системная'),
                  icon: Icon(PhosphorIconsRegular.monitor),
                ),
                ButtonSegment(
                  value: ThemePreference.light,
                  label: Text('Светлая'),
                  icon: Icon(PhosphorIconsRegular.sun),
                ),
                ButtonSegment(
                  value: ThemePreference.dark,
                  label: Text('Тёмная'),
                  icon: Icon(PhosphorIconsRegular.moon),
                ),
              ],
              selected: {s.theme},
              showSelectedIcon: false,
              onSelectionChanged: locked
                  ? null
                  : (v) => _save(context, (c) => c.copyWith(theme: v.first)),
            ),
          ),
          const Divider(),
          SwitchListTile(
            title: const Text('Подробные логи (debug)'),
            subtitle: const Text(
              'Для поиска проблем; применяется при следующем подключении',
            ),
            value: s.logLevel == 'debug' || s.logLevel == 'trace',
            onChanged: locked
                ? null
                : (v) => _save(
                    context,
                    (c) => c.copyWith(logLevel: v ? 'debug' : 'info'),
                  ),
          ),
          const ListTile(
            title: Text('Ядро'),
            subtitle: Text('sing-box $singBoxVersion'),
          ),
          if (state.isActive)
            const Padding(
              padding: EdgeInsets.all(16),
              child: Text(
                'Изменения применятся после ручного переподключения.',
              ),
            ),
        ],
      );
    },
  );
}

/// Compact numeric input (Mbit/s); empty or invalid text means 0 (auto).
class MbpsField extends StatefulWidget {
  const MbpsField({
    super.key,
    required this.label,
    required this.value,
    required this.onChanged,
    this.enabled = true,
  });
  final String label;
  final int value;
  final bool enabled;
  final ValueChanged<int> onChanged;

  @override
  State<MbpsField> createState() => _MbpsFieldState();
}

class _MbpsFieldState extends State<MbpsField> {
  late final TextEditingController _ctrl = TextEditingController(
    text: widget.value > 0 ? '${widget.value}' : '',
  );

  @override
  void dispose() {
    _ctrl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return TextField(
      controller: _ctrl,
      enabled: widget.enabled,
      keyboardType: TextInputType.number,
      inputFormatters: [
        FilteringTextInputFormatter.digitsOnly,
        LengthLimitingTextInputFormatter(5),
      ],
      decoration: InputDecoration(
        labelText: widget.label,
        hintText: '0',
        isDense: true,
        border: const OutlineInputBorder(),
      ),
      onChanged: (t) => widget.onChanged(int.tryParse(t) ?? 0),
    );
  }
}
