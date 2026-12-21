import 'dart:io';

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../platform/releases.dart';

class UpdateDialog extends StatefulWidget {
  const UpdateDialog({super.key});
  @override
  State<UpdateDialog> createState() => _UpdateDialogState();
}

class _UpdateDialogState extends State<UpdateDialog> {
  ReleaseClient? _client;
  Release? _release;
  File? _setup;
  String? _error;
  double? _progress;
  bool get busy => _client != null;

  @override
  void dispose() {
    _client?.close();
    super.dispose();
  }

  Future<void> _run({bool download = false}) async {
    if (busy) return;
    final client = ReleaseClient();
    setState(() {
      _client = client;
      _error = null;
      _progress = download ? 0 : null;
    });
    try {
      if (download) {
        _setup = await client.download(_release!, (n) {
          if (mounted && n - (_progress ?? 0) >= 0.01) {
            setState(() => _progress = n);
          }
        });
      } else {
        _release = await client.check().timeout(const Duration(seconds: 35));
      }
    } catch (_) {
      _error = download
          ? 'Не удалось скачать или проверить файл. Установка отменена.'
          : 'Не удалось проверить обновления. Попробуйте позже.';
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
      if (mounted) setState(() => _error = _setup?.path ?? releasesUrl);
    }
  }

  @override
  Widget build(BuildContext context) {
    final release = _release;
    final available = release?.newer == true;
    final canDownload =
        available && Platform.isWindows && release?.hash != null;
    return AlertDialog(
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
            const SizedBox(height: 12),
            Text(
              busy
                  ? (_progress == null
                        ? 'Проверяем GitHub…'
                        : 'Загрузка · ${(_progress! * 100).floor()}%')
                  : _setup != null
                  ? 'SHA-256 совпадает. Закройте YotaVPN и запустите скачанный установщик. При выходе защита Kill Switch из окна отключится.'
                  : release == null
                  ? 'Проверка по запросу, включая предварительные версии. Автоматической установки нет.'
                  : available
                  ? 'Доступна версия ${release.version}.'
                  : 'Новых версий нет.',
            ),
            if (busy) ...[
              const SizedBox(height: 12),
              LinearProgressIndicator(value: _progress),
            ],
            if (_setup != null) ...[
              const SizedBox(height: 8),
              SelectableText(_setup!.path),
            ],
            if (!busy && canDownload && _setup == null)
              const Text(
                'Установщик создаст или обновит установленную копию. Переносимый ZIP обновляется отдельно.',
              ),
            if (_error != null)
              SelectableText(
                _error!,
                style: TextStyle(color: Theme.of(context).colorScheme.error),
              ),
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: Text(busy ? 'Отмена' : 'Закрыть'),
        ),
        if (!busy)
          TextButton(
            onPressed: _open,
            child: Text(_setup == null ? 'Все выпуски' : 'Показать в папке'),
          ),
        if (!busy && release == null)
          FilledButton(onPressed: () => _run(), child: const Text('Проверить')),
        if (!busy && canDownload && _setup == null)
          FilledButton(
            onPressed: () => _run(download: true),
            child: Text('Скачать · ${(release!.size! / 1048576).ceil()} МБ'),
          ),
      ],
    );
  }
}
