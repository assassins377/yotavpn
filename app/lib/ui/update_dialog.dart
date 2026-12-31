import 'dart:async';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../platform/android_update.dart';
import '../platform/releases.dart';
import '../platform/update_controller.dart';

class UpdateDialog extends StatefulWidget {
  const UpdateDialog({super.key, this.controller});
  final UpdateController? controller;
  @override
  State<UpdateDialog> createState() => _UpdateDialogState();
}

class _UpdateDialogState extends State<UpdateDialog> {
  late final _updates = widget.controller ?? UpdateController();
  ReleaseClient? _client;
  File? _setup;
  Release? _downloaded;
  String? _message;
  double? _progress;
  bool _installing = false;
  bool get busy => _client != null || _installing || _updates.busy;

  @override
  void initState() {
    super.initState();
    unawaited(_updates.load());
  }

  @override
  void dispose() {
    _client?.close();
    if (widget.controller == null) _updates.dispose();
    super.dispose();
  }

  void _forgetDownload() {
    _setup = null;
    _downloaded = null;
    _message = null;
  }

  Future<void> _download(Release release) async {
    if (busy) return;
    final client = _updates.createClient();
    setState(() {
      _client = client;
      _message = null;
      _progress = 0;
    });
    try {
      final cache = release.android ? await androidUpdateCache() : null;
      if (!mounted) return;
      final file = await client.download(release, (n) {
        if (mounted && n - (_progress ?? 0) >= 0.01) {
          setState(() => _progress = n);
        }
      }, androidCache: cache);
      if (release.android) {
        try {
          await verifyAndroidUpdate(release, file);
        } catch (_) {
          if (await file.exists()) await file.delete();
          rethrow;
        }
      }
      _downloaded = release;
      _setup = file;
    } catch (_) {
      _message = 'Не удалось скачать или проверить файл. Установка отменена.';
    } finally {
      client.close();
      if (mounted) {
        setState(() {
          _client = null;
          _progress = null;
        });
      }
    }
  }

  Future<void> _install() async {
    if (busy) return;
    setState(() {
      _installing = true;
      _message = null;
    });
    try {
      final launched = await verifyAndroidUpdate(
        _downloaded!,
        _setup!,
        install: true,
      );
      if (!launched) {
        _message = 'Разрешите установку из YotaVPN, вернитесь сюда и снова нажмите «Установить».';
      }
    } catch (_) {
      _forgetDownload();
      _message = 'Проверка APK или запуск установщика не удались. Скачайте файл заново.';
    } finally {
      if (mounted) setState(() => _installing = false);
    }
  }

  Future<void> _open() async {
    try {
      if (Platform.isWindows) {
        final root = Platform.environment['SystemRoot']!;
        final file = _setup;
        await Process.start(
          '$root\\explorer.exe',
          file == null ? [releasesUrl] : ['/select,', file.path],
          mode: ProcessStartMode.detached,
        );
      } else if (Platform.isLinux) {
        await Process.start('/usr/bin/xdg-open', [
          releasesUrl,
        ], mode: ProcessStartMode.detached);
      } else if (await const MethodChannel('io.yotavpn/android')
              .invokeMethod<bool>('openReleases') !=
          true) {
        throw StateError('browser');
      }
    } catch (_) {
      if (mounted) setState(() => _message = _setup?.path ?? releasesUrl);
    }
  }

  String _status(Release? release) {
    if (_progress != null) return 'Загрузка · ${(_progress! * 100).floor()}%';
    if (_installing) return 'Проверяем APK…';
    if (_updates.checking) return 'Проверяем GitHub…';
    if (_setup != null) {
      return release!.android
          ? 'SHA-256 и сертификат совпадают. Android попросит подтвердить установку. Во время обновления VPN может отключиться.'
          : 'SHA-256 совпадает. Закройте YotaVPN и запустите скачанный установщик. При выходе защита Kill Switch из окна отключится.';
    }
    if (release != null && release.newer) {
      return 'Доступна версия ${release.version}${release.preview ? " Preview" : ""}.';
    }
    if (_updates.checked) {
      return release == null
          ? 'Стабильных выпусков пока нет.'
          : 'Новых версий нет.';
    }
    final version = _updates.availableVersion;
    return version == null
        ? 'Нажмите «Проверить», чтобы узнать о новых версиях.'
        : 'Есть версия $version. Нажмите «Проверить», чтобы получить сведения.';
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: _updates,
    builder: (context, _) {
      final release = _downloaded ?? _updates.release;
      final android = release?.android == true;
      final canDownload =
          release?.newer == true &&
          (Platform.isWindows || android) &&
          release?.hash != null;
      final stable = _updates.channel == UpdateChannel.stable;
      final error = _message ?? _updates.error;
      return AlertDialog(
        insetPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 20),
        title: const Text('Обновления'),
        content: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                'YotaVPN $appVersion Preview',
                style: Theme.of(context).textTheme.titleMedium,
              ),
              const SizedBox(height: 8),
              Text(_status(release)),
              if (busy) ...[
                const SizedBox(height: 12),
                LinearProgressIndicator(value: _progress),
              ],
              if (error != null) ...[
                const SizedBox(height: 8),
                SelectableText(
                  error,
                  style: TextStyle(color: Theme.of(context).colorScheme.error),
                ),
              ],
              if (_setup != null && Platform.isWindows)
                SelectableText(_setup!.path),
              if (canDownload && Platform.isWindows && _setup == null)
                const Text(
                  'Установщик обновляет установленную копию. Переносимый ZIP обновляется отдельно.',
                ),
              if (release != null && release.notes.isNotEmpty)
                ExpansionTile(
                  key: ValueKey(release.version),
                  tilePadding: EdgeInsets.zero,
                  title: Text('Что нового в ${release.version}'),
                  children: [SelectableText(release.notes)],
                ),
              const Divider(height: 24),
              Wrap(
                spacing: 8,
                children: [
                  for (final channel in UpdateChannel.values)
                    ChoiceChip(
                      label: Text(
                        channel == UpdateChannel.stable ? 'Stable' : 'Preview',
                      ),
                      selected: _updates.channel == channel,
                      onSelected: busy || !_updates.ready
                          ? null
                          : (selected) {
                              if (!selected) return;
                              setState(_forgetDownload);
                              unawaited(_updates.configure(selected: channel));
                            },
                    ),
                ],
              ),
              Text(
                stable
                    ? 'Только стабильные выпуски.'
                    : 'Стабильные и предварительные выпуски.',
                style: Theme.of(context).textTheme.bodySmall,
              ),
              SwitchListTile(
                contentPadding: EdgeInsets.zero,
                title: const Text('Проверять раз в сутки'),
                subtitle: const Text(
                  'Пока приложение открыто. Запрос к GitHub. Загрузка и установка только вручную.',
                ),
                value: _updates.automatic,
                onChanged: busy || !_updates.ready
                    ? null
                    : (value) => _updates.configure(enabled: value),
              ),
              if (!busy && canDownload && _setup == null)
                TextButton(
                  onPressed: () {
                    setState(_forgetDownload);
                    unawaited(_updates.check());
                  },
                  child: const Text('Проверить снова'),
                ),
              if (!busy && (_setup == null || Platform.isWindows))
                TextButton(
                  onPressed: _open,
                  child: Text(
                    _setup == null ? 'Все выпуски' : 'Показать в папке',
                  ),
                ),
            ],
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: Text(_client != null ? 'Отмена' : 'Закрыть'),
          ),
          if (!busy && _setup == null && !canDownload)
            FilledButton(
              onPressed: () {
                setState(_forgetDownload);
                unawaited(_updates.check());
              },
              child: const Text('Проверить'),
            ),
          if (!busy && canDownload && _setup == null)
            FilledButton(
              onPressed: () => _download(release),
              child: Text('Скачать · ${(release!.size! / 1048576).ceil()} МБ'),
            ),
          if (!busy && _setup != null && android)
            FilledButton(onPressed: _install, child: const Text('Установить')),
        ],
      );
    },
  );
}
