import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:phosphor_icons/phosphor_icons.dart' show PhosphorIconsRegular;

import '../config/app_settings.dart';
import '../config/config_generator.dart';
import '../config/route_build.dart';
import '../config/route_rule.dart';
import 'route_editor.dart';
import '../platform/system_proxy.dart';
import '../profiles/profile_store.dart' show ProfileStorageException;
import 'android_apps_dialog.dart';
import 'app_state.dart';
import 'running_apps_dialog.dart';
import 'startup_tile.dart';
import '../platform/desktop_guard.dart';

class SettingsScreen extends StatelessWidget {
  const SettingsScreen({
    super.key,
    required this.state,
    this.shortcuts = const [],
    this.loadAndroidApps,
  });
  final AppState state;
  final List<Widget> shortcuts;

  /// Installed launchable apps. Tests inject this; Android uses the platform channel.
  final Future<List<AndroidApp>> Function()? loadAndroidApps;

  static const _windows = MethodChannel('io.yotavpn/windows');
  static const _android = MethodChannel('io.yotavpn/android');

  Future<void> _guard(BuildContext context) async {
    final android = state.isAndroid;
    final guard = state.desktopGuard;
    final target = state.guardTarget;
    final stop = guard.ownsSession;
    final address = target == null ? null : '${target.host}:${target.port}';
    final open = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Kill Switch'),
        content: SingleChildScrollView(child: SelectableText(android
            ? 'В настройках VPN откройте YotaVPN, включите «Постоянная VPN» и «Блокировать соединения без VPN». '
              'Android может заблокировать исключённые приложения. После перезагрузки подключите профиль вручную. '
              'Для возврата доступа без VPN выключите блокировку там же.'
            : stop
            ? 'Снять фильтр со всего компьютера? Если VPN не работает, приложения смогут выйти в сеть напрямую.'
            : '${address == null ? "Подключите TUN вручную с фиксированным IPv4 и одним портом первого узла." : "Все приложения сохранят прямой доступ к $address по TCP и UDP."} '
              'Экспериментальная блокировка ограничит сеть всего компьютера, включая локальные адреса и DNS. '
              'Не включайте её удалённо. После смены сервера или пересоздания TUN потребуется заново включить фильтр. '
              'Отключение VPN не снимает фильтр. Для снятия вернитесь сюда или завершите приложение. '
              '${state.isWindows ? "При ручном запуске через терминал действуют LOCK и Enter." : "Нужны pkexec, nft и ip. Аварийное снятие от root — nft delete table inet yotavpn_guard_v1. Для отдельной утилиты используйте LOCK и Enter."}')),
        actions: [
          TextButton(onPressed: () => Navigator.pop(context, false), child: const Text('Закрыть')),
          if (android || stop || target != null)
            TextButton(onPressed: () => Navigator.pop(context, true),
              child: Text(android ? 'Открыть настройки VPN' : stop ? 'Снять блокировку' : 'Включить блокировку')),
        ],
      ),
    );
    if (open != true || !context.mounted) return;
    if (!android) {
      if (stop && guard.ownsSession) {
        await guard.stop();
      } else if (!stop && target != null && target == state.guardTarget && !guard.ownsSession) {
        await guard.start(target);
      } else {
        ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('Подключение изменилось. Проверьте настройки снова.')));
      }
      return;
    }
    try {
      if (await _android.invokeMethod<bool>('vpnSettings') == true) return;
    } on PlatformException {
      // Some OEMs restrict direct links to VPN settings.
    } on MissingPluginException {
      // The settings can still be opened manually.
    }
    if (context.mounted) {
      ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('Откройте настройки VPN вручную.')));
    }
  }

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

  Future<List<AndroidApp>> _androidApps() async {
    final injected = loadAndroidApps;
    if (injected != null) return injected();
    final rows =
        await _android.invokeListMethod<dynamic>('listLaunchableApps') ??
        const [];
    return [
      for (final row in rows)
        if (row is Map)
          AndroidApp(
            packageName: row['packageName'] as String? ?? '',
            label: row['label'] as String? ?? '',
          ),
    ];
  }

  Future<void> _pickAndroidApps(BuildContext context) async {
    final chosen = await showDialog<List<String>>(
      context: context,
      builder: (context) => AndroidAppsDialog(
        selected: state.settings.androidPackages,
        loadApps: _androidApps,
      ),
    );
    if (chosen == null || !context.mounted) return;
    await _save(
      context,
      (current) => current.copyWith(androidPackages: chosen),
    );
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
      final directByDefault = s.routeMode == RouteMode.selected ||
          (s.routeMode == RouteMode.custom && s.customDefault == RouteAction.direct);
      final blockedByDefault = s.routeMode == RouteMode.custom && s.customDefault == RouteAction.block;
      final dnsPolicy = directByDefault && dnsFinalUsesLocalResolver(s)
          ? 'По умолчанию используется DNS устройства.'
          : directByDefault
          ? 'Есть правила «Через VPN», поэтому по умолчанию запросы идут через VPN.'
          : blockedByDefault
          ? 'Запросы без подходящего правила блокируются.'
          : 'По умолчанию запросы идут через VPN.';
      return ListView(
        children: [
          if (shortcuts.isNotEmpty) ...[...shortcuts, const Divider()],
          if (state.isActive)
            const ListTile(
              leading: Icon(PhosphorIconsRegular.info),
              title: Text('Изменение настроек сети'),
              subtitle: Text(
                'Чтобы изменить недоступные параметры сети, отключите VPN. '
                'Новый режим и правила вступят в силу при следующем подключении.',
              ),
            ),
          SwitchListTile(
            title: const Text('Автопереподключение'),
            subtitle: const Text(
              'Восстановить VPN после обрыва, пока приложение работает. После ручного отключения VPN останется выключенным.',
            ),
            value: s.autoReconnect,
            onChanged: locked
                ? null
                : (value) => _save(
                    context,
                    (current) => current.copyWith(autoReconnect: value),
                  ),
          ),
          ListTile(
            title: const Text('Одновременные проверки'),
            subtitle: const Text(
              'Сколько серверов проверять за раз. Выберите 1 для слабой сети или 5, чтобы быстрее проверить большой список.',
            ),
            trailing: DropdownButton<int>(
              value: s.probeParallelism == 1 || s.probeParallelism == 3 || s.probeParallelism == 5 ? s.probeParallelism : 3,
              items: const [
                DropdownMenuItem(value: 1, child: Text('1')),
                DropdownMenuItem(value: 3, child: Text('3')),
                DropdownMenuItem(value: 5, child: Text('5')),
              ],
              onChanged: locked
                  ? null
                  : (value) {
                      if (value == null) return;
                      _save(context, (current) => current.copyWith(probeParallelism: value));
                    },
            ),
          ),
          const ListTile(
            title: Text('Режим подключения'),
            subtitle: Text('Режим определяет, какие соединения попадут в YotaVPN.'),
          ),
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
                        ? 'Android направляет трафик в VPN. Ниже можно ограничить его отдельными приложениями.'
                        : state.isWindows
                        ? 'Подходит для игр и программ, которые не используют прокси. В Windows нужен доступ к службе VPN или права администратора.'
                        : 'Подходит для игр и программ, которые не используют прокси. В Linux нужен установленный компонент TUN.',
                  ),
                ),
                if (!android)
                  RadioListTile(
                    value: ConnectionMode.systemProxy,
                    title: const Text('Системный прокси'),
                    subtitle: Text(
                      'Работает без прав администратора. Программы, которые игнорируют настройки прокси, выходят в сеть напрямую.\n'
                      '${state.systemProxy is KdeSystemProxy ? "KDE Plasma · " : ""}127.0.0.1:${s.proxyPort}',
                    ),
                  ),
              ],
            ),
          ),
          if (state.isWindows && s.mode == ConnectionMode.tun) ...[
            ListTile(
              title: const Text('Приложения напрямую'),
              subtitle: const Text(
                'Добавьте .exe, если программа не работает через VPN. Она будет подключаться напрямую, даже если для сайта задано правило VPN.',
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
          if (android) ...[
            const ListTile(
              title: Text('Приложения в туннеле'),
              subtitle: Text('Приложения вне туннеля используют обычное соединение. Android может заблокировать его при включённом Kill Switch.'),
            ),
            RadioGroup<AndroidSplit>(
              groupValue: s.androidSplit,
              onChanged: (value) {
                if (locked || value == null) return;
                _save(
                  context,
                  (current) => current.copyWith(androidSplit: value),
                );
              },
              child: Column(
                children: [
                  for (final split in AndroidSplit.values)
                    RadioListTile<AndroidSplit>(
                      value: split,
                      title: Text(split.label),
                      subtitle: Text(switch (split) {
                        AndroidSplit.all => 'Передавать трафик всех приложений в VPN.',
                        AndroidSplit.onlySelected => 'Например, использовать VPN только для браузера.',
                        AndroidSplit.exceptSelected => 'Например, оставить приложение банка вне VPN.',
                      }),
                    ),
                ],
              ),
            ),
            if (s.androidSplit != AndroidSplit.all) ...[
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
                child: Align(
                  alignment: Alignment.centerLeft,
                  child: OutlinedButton.icon(
                    onPressed: locked ? null : () => _pickAndroidApps(context),
                    icon: const Icon(PhosphorIconsRegular.squaresFour),
                    label: const Text('Выбрать приложения'),
                  ),
                ),
              ),
              if (s.androidPackages.isEmpty)
                const ListTile(
                  title: Text('Список пуст'),
                  subtitle: Text(
                    'Пока список пуст, в туннель попадает весь трафик.',
                  ),
                ),
              for (final package in s.androidPackages)
                ListTile(
                  title: Text(package),
                  trailing: IconButton(
                    tooltip: 'Убрать приложение',
                    onPressed: locked
                        ? null
                        : () => _save(
                            context,
                            (current) => current.copyWith(
                              androidPackages: current.androidPackages
                                  .where((value) => value != package)
                                  .toList(),
                            ),
                          ),
                    icon: const Icon(PhosphorIconsRegular.minusCircle),
                  ),
                ),
            ],
          ],
          const Divider(),
          ListenableBuilder(
            listenable: state.desktopGuard,
            builder: (context, _) => ListTile(
              title: const Text('Kill Switch'),
              subtitle: Text(
                android
                    ? 'Запрещает доступ к сети без VPN. Включается в настройках Android.'
                    : state.desktopGuard.phase == GuardPhase.off
                    ? 'Ограничивает прямой доступ в сеть при обрыве VPN. Для включения выберите сервер вручную и подключитесь в режиме TUN.'
                    : state.desktopGuard.label,
              ),
              onTap: state.desktopGuard.phase == GuardPhase.stopping ? null : () => _guard(context),
            ),
          ),
          SwitchListTile(
            title: const Text('Российские сайты напрямую'),
            subtitle: Text(
              s.routeMode == RouteMode.all
                  ? 'Чтобы открывать российские сайты без VPN, выберите «VPN с исключениями» ниже.'
                  : 'Открывать сайты .ru, .su, .рф и сайты из российских списков без VPN. При прямом подключении сайт видит ваш обычный IP.',
            ),
            value: s.ruDirect,
            onChanged: busy
                ? null
                : (v) => _save(context, (c) => c.copyWith(ruDirect: v)),
          ),
          const ListTile(
            title: Text('Маршрут трафика'),
            subtitle: Text('Выберите, какие сайты открывать через VPN. Исключения для приложений и локальной сети действуют отдельно.'),
          ),
          RadioGroup<RouteMode>(
            groupValue: displayedRouteMode(
              mode: s.routeMode,
              ruDirect: s.ruDirect,
              hasDirectApps: s.directAppPaths.isNotEmpty,
              androidExcept: s.androidSplit == AndroidSplit.exceptSelected && s.androidPackages.isNotEmpty,
            ),
            onChanged: (value) {
              if (locked || value == null) return;
              _save(context, (current) => current.copyWith(routeMode: value));
            },
            child: Column(
              children: [
                for (final mode in const [RouteMode.all, RouteMode.selected, RouteMode.exclusions, RouteMode.custom])
                  RadioListTile<RouteMode>(
                    value: mode,
                    title: Text(mode.label),
                    subtitle: Text(switch (mode) {
                      RouteMode.all => 'Использовать VPN без ваших правил и списков сайтов.',
                      RouteMode.selected => 'VPN только для нужных сайтов. Добавьте их в «Правила маршрутизации» с действием «Через VPN».',
                      RouteMode.exclusions => 'Использовать VPN по умолчанию. Для отдельных сайтов можно выбрать прямой доступ или блокировку.',
                      RouteMode.custom => 'Задайте правила и выберите, что делать с остальными соединениями.',
                      RouteMode.legacy => mode.label,
                    }),
                  ),
              ],
            ),
          ),
          if (directByDefault) const ListTile(title: Text(directDefaultWarning)),
          if (blockedByDefault) const ListTile(title: Text(blockDefaultWarning)),
          if (s.routeMode == RouteMode.all && (s.ruDirect || s.rules.isNotEmpty || s.categories.isNotEmpty))
            const ListTile(
              title: Text('Чтобы снова применять сохранённые правила, выберите другой маршрут.'),
            ),
          if (s.routeMode == RouteMode.custom)
            ListTile(
              title: const Text('Остальной трафик'),
              subtitle: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  const Text('Что делать, если ни одно правило не подошло.'),
                  DropdownButton<RouteAction>(
                    isExpanded: true,
                    value: s.customDefault,
                    items: [
                      for (final action in RouteAction.values) DropdownMenuItem(value: action, child: Text(action.label)),
                    ],
                    onChanged: locked
                        ? null
                        : (value) {
                            if (value == null) return;
                            _save(context, (current) => current.copyWith(customDefault: value));
                          },
                  ),
                ],
              ),
            ),
          ListTile(
            title: const Text('Правила маршрутизации'),
            subtitle: const Text('Укажите сайт или IP-адрес и выберите действие. Здесь же можно проверить, какое правило сработает.'),
            trailing: const Icon(PhosphorIconsRegular.caretRight),
            onTap: locked
                ? null
                : () {
                    Navigator.of(context).push(
                      MaterialPageRoute<void>(
                        builder: (context) => Scaffold(
                          appBar: AppBar(title: const Text('Правила маршрутизации')),
                          body: RouteEditor(state: state, loadAndroidApps: _androidApps),
                        ),
                      ),
                    );
                  },
          ),
          ListTile(
            title: const Text('DNS через прокси (DoH)'),
            subtitle: Text(
              'DNS находит IP-адрес сайта по его имени. $dnsPolicy\n'
              'DNS-сервер для запросов через VPN — ${s.dohServer}. Соединение с ним защищено HTTPS.',
            ),
          ),
          SwitchListTile(
            key: const Key('ipv6-switch'),
            title: const Text('Поддержка IPv6'),
            subtitle: const Text(
              'Включите для сайтов, доступных только по IPv6. Сервер VPN должен поддерживать IPv6.',
            ),
            value: s.enableIpv6,
            onChanged: busy
                ? null
                : (v) => _save(context, (c) => c.copyWith(enableIpv6: v)),
          ),
          SwitchListTile(
            key: const Key('block-quic-switch'),
            title: const Text('Блокировать QUIC'),
            subtitle: const Text(
              'Попробуйте, если видео тормозит. Браузер может перейти на TCP. Если сайт перестал открываться, выключите эту опцию.',
            ),
            value: s.blockQuic,
            onChanged: busy
                ? null
                : (v) => _save(context, (c) => c.copyWith(blockQuic: v)),
          ),
          SwitchListTile(
            key: const Key('block-encrypted-dns-switch'),
            title: const Text('Блокировать шифрованный DNS'),
            subtitle: const Text(
              'Запрещает DNS-over-TLS (порт 853) и DNS-over-HTTPS к известным публичным DNS-серверам '
              '(порт 443). Тогда браузеры и Android обычно переходят на обычный DNS, который YotaVPN '
              'перехватывает. Если сайт перестал открываться, выключите эту опцию.',
            ),
            value: s.blockEncryptedDns,
            onChanged: busy
                ? null
                : (v) => _save(context, (c) => c.copyWith(blockEncryptedDns: v)),
          ),
          const ListTile(
            title: Text('Скорость Hysteria2, Мбит/с'),
            subtitle: Text(
              'Оставьте 0 для автоматической настройки или укажите скорость отправки и скачивания без VPN. Значения из профиля имеют приоритет.',
            ),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 0, 16, 12),
            child: Row(
              children: [
                Expanded(
                  child: MbpsField(
                    key: const Key('hy2-up'),
                    label: 'Отдача',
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
                    label: 'Загрузка',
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
          const ListTile(
            title: Text('Тема оформления'),
            subtitle: Text('«Системная» повторяет тему устройства. Оформление меняется сразу.'),
          ),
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
              'Включите перед повторным подключением, чтобы найти причину ошибки. В журнале могут быть адреса сайтов.',
            ),
            value: s.logLevel == 'debug' || s.logLevel == 'trace',
            onChanged: locked
                ? null
                : (v) => _save(
                    context,
                    (c) => c.copyWith(logLevel: v ? 'debug' : 'info'),
                  ),
          ),
          if (!android) const StartupTile(),
          const ListTile(
            title: Text('Ядро'),
            subtitle: Text('sing-box $singBoxVersion обрабатывает сетевые соединения. Версия пригодится при обращении за помощью.'),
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
