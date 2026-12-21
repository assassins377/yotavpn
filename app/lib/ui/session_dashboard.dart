import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';
import 'package:phosphor_icons/phosphor_icons.dart' show PhosphorIconsRegular;

import '../core/core_diagnostics.dart';
import '../core/performance_log.dart';
import '../core/session_history.dart';
import '../core/traffic_account.dart';

class SpeedChart extends StatelessWidget {
  const SpeedChart({super.key, required this.account});
  final TrafficAccount account;

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: account,
    builder: (context, _) {
      final theme = Theme.of(context);
      final dark = theme.brightness == Brightness.dark;
      final down = Color(dark ? 0xff8ebaff : 0xff2158c9);
      final up = Color(dark ? 0xff50debf : 0xff007660);
      final points = account.recent;
      final peak = points.fold<int>(
        0,
        (value, p) =>
            p == null ? value : math.max(value, math.max(p.download, p.upload)),
      );
      return Card(
        margin: EdgeInsets.zero,
        child: Padding(
          padding: const EdgeInsets.all(14),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Wrap(
                alignment: WrapAlignment.spaceBetween,
                spacing: 10,
                runSpacing: 4,
                children: [
                  Text('Скорость', style: theme.textTheme.titleSmall),
                  Text(
                    points.isEmpty
                        ? 'Ожидание данных'
                        : 'Пик · ${formatRate(peak)}',
                    style: theme.textTheme.labelMedium,
                  ),
                ],
              ),
              const SizedBox(height: 12),
              Semantics(
                label:
                    'Последние 60 замеров. Пиковая скорость ${formatRate(peak)}',
                child: RepaintBoundary(
                  child: SizedBox(
                    height: 100,
                    child: CustomPaint(
                      painter: _SpeedPainter(
                        points,
                        peak,
                        down,
                        up,
                        theme.colorScheme.outlineVariant,
                      ),
                    ),
                  ),
                ),
              ),
              const SizedBox(height: 8),
              Wrap(
                spacing: 16,
                runSpacing: 4,
                children: [
                  Text(
                    '↓ Приём',
                    style: theme.textTheme.labelMedium?.copyWith(color: down),
                  ),
                  Text(
                    '↑ Отправка',
                    style: theme.textTheme.labelMedium?.copyWith(color: up),
                  ),
                  Text(
                    'До 60 замеров',
                    style: theme.textTheme.labelSmall?.copyWith(
                      color: theme.colorScheme.onSurfaceVariant,
                    ),
                  ),
                ],
              ),
            ],
          ),
        ),
      );
    },
  );
}

class _SpeedPainter extends CustomPainter {
  const _SpeedPainter(this.points, this.peak, this.down, this.up, this.grid);
  final List<TrafficSample?> points;
  final int peak;
  final Color down, up, grid;
  @override
  void paint(Canvas canvas, Size size) {
    final hairline = Paint()
      ..color = grid
      ..strokeWidth = 1;
    final bottom = size.height - 3;
    for (var i = 0; i < 5; i++) {
      final y = 3 + (bottom - 3) * i / 4;
      canvas.drawLine(Offset(0, y), Offset(size.width, y), hairline);
    }
    void series(Color color, bool receive) {
      final line = Paint()
        ..color = color
        ..strokeWidth = receive ? 2.5 : 1.75
        ..strokeCap = StrokeCap.round
        ..strokeJoin = StrokeJoin.round
        ..style = PaintingStyle.stroke;
      final path = Path();
      Offset? last;
      for (var i = 0; i < points.length; i++) {
        final p = points[i];
        if (p == null) {
          last = null;
          continue;
        }
        final x =
            3 +
            (size.width - 6) *
                (1 - (points.length - 1 - i) / (TrafficAccount.capacity - 1));
        final y =
            bottom -
            (bottom - 3) *
                (receive ? p.download : p.upload) /
                math.max(peak, 1);
        if (last == null) {
          path.moveTo(x, y);
          canvas.drawCircle(Offset(x, y), 1.6, Paint()..color = color);
        } else {
          path.lineTo(x, y);
        }
        last = Offset(x, y);
      }
      canvas.drawPath(path, line);
      if (last != null) canvas.drawCircle(last, 2.8, Paint()..color = color);
    }

    series(down, true);
    series(up, false);
  }

  @override
  bool shouldRepaint(_SpeedPainter old) =>
      old.points != points ||
      old.down != down ||
      old.up != up ||
      old.grid != grid;
}

class SessionList extends StatelessWidget {
  const SessionList({super.key, required this.history});
  final SessionHistory history;

  Future<void> _confirm(BuildContext context, {bool clear = false}) async {
    final yes = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(clear ? 'Очистить историю?' : 'Отключить сохранение?'),
        content: Text(
          clear
              ? 'Завершённые сеансы будут удалены. Текущее подключение продолжится.'
              : 'Записи на устройстве будут удалены. В памяти они останутся до выхода или очистки.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('Отмена'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: Text(clear ? 'Очистить' : 'Отключить'),
          ),
        ],
      ),
    );
    if (yes == true) {
      if (clear) {
        await history.clear();
      } else {
        await history.setPersist(false);
      }
    }
  }

  String _date(DateTime date) {
    String pad(int n) => n.toString().padLeft(2, '0');
    return '${pad(date.day)}.${pad(date.month)}.${date.year}  ·  ${pad(date.hour)}:${pad(date.minute)}';
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: history,
    builder: (context, _) {
      final entries = history.entries;
      final theme = Theme.of(context);
      return ListView(
        padding: const EdgeInsets.fromLTRB(16, 12, 16, 24),
        children: [
          SwitchListTile(
            contentPadding: EdgeInsets.zero,
            title: const Text('Сохранять на устройстве'),
            subtitle: const Text(
              'До 50 завершённых сеансов, включая видимые сейчас. Без адресов и названий серверов.',
            ),
            value: history.persist,
            onChanged: (value) async {
              if (value) {
                await history.setPersist(true);
              } else if (context.mounted) {
                await _confirm(context);
              }
            },
          ),
          if (history.error != null)
            Text(
              history.error!,
              style: TextStyle(color: theme.colorScheme.error),
            ),
          const Divider(),
          if (entries.isEmpty)
            const Padding(
              padding: EdgeInsets.symmetric(vertical: 28),
              child: Text(
                'Здесь появятся завершённые подключения.',
                textAlign: TextAlign.center,
              ),
            ),
          if (entries.isNotEmpty || history.error != null)
            Align(
              alignment: Alignment.centerRight,
              child: TextButton.icon(
                onPressed: () => _confirm(context, clear: true),
                icon: const Icon(PhosphorIconsRegular.trash, size: 16),
                label: const Text('Очистить историю'),
              ),
            ),
          for (final entry in entries)
            Card(
              margin: const EdgeInsets.only(bottom: 10),
              child: Padding(
                padding: const EdgeInsets.all(14),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Wrap(
                      spacing: 14,
                      runSpacing: 4,
                      alignment: WrapAlignment.spaceBetween,
                      children: [
                        Text(
                          _date(entry.start),
                          style: theme.textTheme.titleSmall,
                        ),
                        Text(
                          formatElapsed(Duration(seconds: entry.seconds)),
                          style: theme.textTheme.labelLarge,
                        ),
                      ],
                    ),
                    const SizedBox(height: 6),
                    Text(
                      '${entry.protocol.name.toUpperCase()} · ${entry.tun ? "TUN" : "Прокси"}',
                      style: theme.textTheme.bodySmall,
                    ),
                    const SizedBox(height: 10),
                    if (entry.down == null)
                      const Text('Без измерений трафика')
                    else
                      Wrap(
                        spacing: 18,
                        children: [
                          Text('↓ ${formatBytes(entry.down!)}'),
                          Text('↑ ${formatBytes(entry.up!)}'),
                        ],
                      ),
                  ],
                ),
              ),
            ),
        ],
      );
    },
  );
}
