import 'dart:async';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:yotavpn/main.dart';
import 'package:yotavpn/platform/android_update.dart';
import 'package:yotavpn/platform/releases.dart';
import 'package:yotavpn/platform/update_controller.dart';
import 'package:yotavpn/profiles/profile_store.dart';
import 'package:yotavpn/profiles/secret_store.dart';
import 'package:yotavpn/ui/update_dialog.dart';

import 'support.dart';

const _apk = 'yotavpn-2.0.0-arm64-v8a.apk';
final _preview = {
  'draft': false,
  'prerelease': true,
  'tag_name': 'v2.0.0',
  'body': '## YotaVPN v2.0.0 Preview\n### Изменения\n**Новый выпуск** [Подробнее](https://example.org)',
  'assets': [
    {
      'name': _apk,
      'browser_download_url': '$releasesUrl/download/v2.0.0/$_apk',
      'size': 100,
      'digest': 'sha256:${"a" * 64}',
    },
  ],
};
final _release = Release.latest([_preview], android: true);

class _Client extends ReleaseClient {
  _Client(this.respond);
  final Future<Release?> Function(UpdateChannel) respond;

  @override
  Future<Release?> check(UpdateChannel channel) => respond(channel);
}

class _ApkClient extends _Client {
  _ApkClient() : super((_) async => _release);

  @override
  Future<File> download(
    Release release,
    void Function(double) progress, {
    Directory? androidCache,
  }) async {
    expect(androidCache!.path, '/cache/updates');
    progress(1);
    return File('${androidCache.path}/$_apk');
  }
}

void main() {
  setUp(() => SharedPreferences.setMockInitialValues({}));

  test(
    'stable excludes previews, Android selects the exact APK, plain notes only',
    () {
      final feed = [
        _preview,
        {'tag_name': 'v1.0.0', 'draft': false, 'prerelease': false},
        {'tag_name': 'v3.0.0', 'draft': true, 'prerelease': false},
      ];
      expect(
        Release.latest(feed, channel: UpdateChannel.stable).version,
        '1.0.0',
      );
      expect(Release.latest(feed).hash, isNull);
      expect(_release.hash, 'a' * 64);
      expect(_release.notes, 'Изменения\nНовый выпуск Подробнее');
      final foreign = {
        ..._preview,
        'assets': [
          {
            'name': _apk,
            'size': 100,
            'digest': 'sha256:${"a" * 64}',
            'browser_download_url': 'https://example.net/$_apk',
          },
        ],
      };
      expect(Release.latest([foreign], android: true).hash, isNull);
    },
  );

  testWidgets(
    'one daily attempt across restart, foregrounding and clock changes',
    (tester) async {
      var now = DateTime.utc(2027);
      var calls = 0;
      final alerts = <String>[];
      UpdateController create() => UpdateController(
        clock: () => now,
        client: () => _Client((channel) async {
          calls++;
          return _release;
        }),
      )..onAvailable = alerts.add;
      final first = create();
      await first.resume();
      expect(calls, 1);
      expect(alerts, ['2.0.0']);
      first.dispose();
      final second = create();
      await second.resume();
      expect(second.availableVersion, '2.0.0');
      expect(second.release, isNull);
      now = now.add(const Duration(hours: 23));
      await second.resume();
      expect(calls, 1);
      now = now.add(const Duration(hours: 1));
      await tester.pump(const Duration(hours: 1));
      expect(calls, 2);
      expect(alerts, hasLength(1));
      second.pause();
      now = now.add(const Duration(days: 2));
      await tester.pump(const Duration(days: 2));
      expect(calls, 2);
      await second.resume();
      expect(calls, 3);
      now = now.subtract(const Duration(hours: 1));
      await second.resume();
      expect(calls, 4);
      second.dispose();
    },
  );

  test('disabled checks persist, manual checks work and channel changes clear old results', () async {
    final requested = <UpdateChannel>[];
    UpdateController create() => UpdateController(
      client: () => _Client((channel) async {
        requested.add(channel);
        return channel == UpdateChannel.stable ? null : _release;
      }),
    );
    final first = create();
    await first.load();
    await first.configure(enabled: false);
    await first.resume();
    expect(requested, isEmpty);
    await first.check();
    expect(first.availableVersion, '2.0.0');
    await first.configure(selected: UpdateChannel.stable);
    expect(first.release, isNull);
    expect(first.availableVersion, isNull);
    first.dispose();
    final next = create();
    await next.resume();
    expect(next.automatic, isFalse);
    expect(next.channel, UpdateChannel.stable);
    await next.check();
    expect(requested, [UpdateChannel.preview, UpdateChannel.stable]);
    expect(next.checked, isTrue);
    expect(next.release, isNull);
    next.dispose();
  });

  test(
    'overlapping checks share one request and late completion is harmless',
    () async {
      final reply = Completer<Release?>();
      var calls = 0;
      final controller = UpdateController(
        client: () => _Client((_) {
          calls++;
          return reply.future;
        }),
      );
      await controller.load();
      final pending = controller.check();
      await Future<void>.delayed(Duration.zero);
      await controller.resume();
      await controller.check();
      expect(calls, 1);
      controller.dispose();
      reply.complete(_release);
      await pending;
    },
  );

  test(
    'a failed check can be retried manually without an automatic retry loop',
    () async {
      var calls = 0;
      final controller = UpdateController(
        client: () => _Client((_) async {
          if (++calls == 1) throw const SocketException('offline');
          return _release;
        }),
      );
      await controller.resume();
      expect(controller.error, isNotNull);
      await controller.resume();
      expect(calls, 1);
      await controller.check();
      expect(controller.error, isNull);
      expect(controller.availableVersion, '2.0.0');
      controller.dispose();
    },
  );

  testWidgets(
    'notification opens notes and compact controls switch to stable',
    (tester) async {
      tester.view.physicalSize = const Size(340, 600);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final state = newState(ProfileStore(secrets: MemorySecretStore()));
      addTearDown(state.dispose);
      await state.load();
      final controller = UpdateController(
        client: () => _Client(
          (channel) async => channel == UpdateChannel.preview ? _release : null,
        ),
      );
      await tester.pumpWidget(YotaApp(state: state, updates: controller));
      await controller.resume();
      await tester.pumpAndSettle();
      expect(find.text('Доступна YotaVPN 2.0.0'), findsOneWidget);
      expect(find.byTooltip('Доступна версия 2.0.0'), findsOneWidget);
      await tester.tap(find.text('Подробнее'));
      await tester.pumpAndSettle();
      expect(find.byType(UpdateDialog), findsOneWidget);
      await tester.tap(find.text('Что нового в 2.0.0'));
      await tester.pumpAndSettle();
      expect(find.textContaining('Новый выпуск'), findsOneWidget);
      await tester.ensureVisible(find.text('Stable'));
      await tester.tap(find.text('Stable'));
      await tester.pumpAndSettle();
      expect(find.text('Стабильных выпусков пока нет.'), findsOneWidget);
      expect(controller.availableVersion, isNull);
      controller.dispose();
    },
  );

  testWidgets(
    'only an explicit install asks Android to launch, permission is not success',
    (tester) async {
      const channel = MethodChannel('io.yotavpn/android');
      final calls = <String>[];
      final messenger = tester.binding.defaultBinaryMessenger;
      messenger.setMockMethodCallHandler(channel, (request) async {
        calls.add(request.method);
        if (request.method == 'updateCache') return '/cache/updates';
        expect(request.arguments['hash'], _release.hash);
        expect(request.arguments['version'], '2.0.0');
        if (request.method == 'verifyUpdate') return 'verified';
        return calls.length == 3 ? 'permission' : 'opened';
      });
      addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
      final apk = File('${(await androidUpdateCache()).path}/$_apk');
      expect(await verifyAndroidUpdate(_release, apk), isTrue);
      expect(calls, ['updateCache', 'verifyUpdate']);
      expect(await verifyAndroidUpdate(_release, apk, install: true), isFalse);
      expect(await verifyAndroidUpdate(_release, apk, install: true), isTrue);
      expect(calls, [
        'updateCache',
        'verifyUpdate',
        'installUpdate',
        'installUpdate',
      ]);
    },
  );

  testWidgets('checking an APK never starts the installer until a second tap', (
    tester,
  ) async {
    const channel = MethodChannel('io.yotavpn/android');
    final calls = <String>[];
    final messenger = tester.binding.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(channel, (call) async {
      calls.add(call.method);
      if (call.method == 'updateCache') return '/cache/updates';
      if (call.method == 'verifyUpdate') return 'verified';
      return 'permission';
    });
    addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
    final controller = UpdateController(client: _ApkClient.new);
    addTearDown(controller.dispose);
    await controller.check();
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(body: UpdateDialog(controller: controller)),
      ),
    );
    expect(calls, isEmpty);
    await tester.tap(find.textContaining('Скачать ·'));
    await tester.pumpAndSettle();
    expect(calls, ['updateCache', 'verifyUpdate']);
    expect(find.textContaining('сертификат совпадают'), findsOneWidget);
    await tester.tap(find.text('Установить'));
    await tester.pumpAndSettle();
    expect(calls, ['updateCache', 'verifyUpdate', 'installUpdate']);
    expect(find.textContaining('Разрешите установку'), findsOneWidget);
  });

  test(
    'unreadable preferences prevent automatic requests and remain untouched',
    () async {
      SharedPreferences.setMockInitialValues({'appUpdates.v1': 'incomplete'});
      var calls = 0;
      final controller = UpdateController(
        client: () => _Client((_) async {
          calls++;
          return _release;
        }),
      );
      await controller.resume();
      expect(calls, 0);
      expect(controller.automatic, isFalse);
      await controller.check();
      expect(calls, 1);
      expect(
        (await SharedPreferences.getInstance()).getString('appUpdates.v1'),
        'incomplete',
      );
      controller.dispose();
    },
  );
}
