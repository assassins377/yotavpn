import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:yotavpn/platform/releases.dart';
import 'package:yotavpn/ui/update_dialog.dart';

void main() {
  const bytes = [77, 90, 1, 2];
  final name = 'yotavpn-2.0.10-windows-x64-setup.exe';
  final url = '$releasesUrl/download/v2.0.10/$name';
  Map<String, Object> item({String? source, String? digest, int size = 4}) => {
    'tag_name': 'v2.0.10',
    'draft': false,
    'prerelease': true,
    'assets': [
      {
        'name': name,
        'browser_download_url': source ?? url,
        'size': size,
        'digest': digest ?? 'sha256:${sha256.convert(bytes)}',
      },
    ],
  };
  test('release version follows pubspec', () {
    expect(
      File('pubspec.yaml').readAsStringSync(),
      contains('\nversion: $appVersion+'),
    );
  });
  test(
    'numeric comparison ignores drafts and invalid tags, includes previews',
    () {
      final release = Release.latest([
        {'tag_name': 'v9.0.0', 'draft': true},
        {'tag_name': 'v2.0.9', 'draft': false},
        item(),
        {'tag_name': 'v3.0.0/etc', 'draft': false},
        {'tag_name': 'v2.0.2', 'draft': false},
      ]);
      expect(release.newer, isTrue);
      expect(release.installer.toString(), url);
      expect(
        Release.latest([
          {'draft': false, 'tag_name': 'v$appVersion'},
        ]).newer,
        isFalse,
      );
      expect(() => Release.latest([]), throwsFormatException);
    },
  );
  test(
    'a foreign asset, invalid digest or excessive size disables download',
    () {
      for (final data in [
        item(source: 'https://invalid.example/$name'),
        item(digest: 'sha256:1'),
        item(size: 200000000),
      ]) {
        expect(Release.latest([data]).hash, isNull);
      }
    },
  );
  test('only verified files reach the final name', () async {
    final dir = await Directory.systemTemp.createTemp('release-test');
    addTearDown(() => dir.delete(recursive: true));
    final release = Release.latest([item()]);
    for (final bad in [
      [1, 2],
      [77, 90, 1, 3],
      [77, 90, 1, 2, 3],
    ]) {
      await expectLater(
        release.save(Stream.value(bad), dir, (_) {}),
        throwsFormatException,
      );
      expect(await dir.list().isEmpty, isTrue);
    }
    await expectLater(
      release.save(
        Stream<List<int>>.fromIterable([bytes])
            .map((_) => throw const SocketException('cancel')),
        dir,
        (_) {},
      ),
      throwsA(isA<SocketException>()),
    );
    expect(await dir.list().isEmpty, isTrue);
    final file = await release.save(
      Stream.fromIterable([bytes.take(2).toList(), bytes.skip(2).toList()]),
      dir,
      (_) {},
    );
    expect(await file.readAsBytes(), bytes);
    await expectLater(
      release.save(Stream.value(bytes), dir, (_) {}),
      throwsFormatException,
    );
    expect(await file.readAsBytes(), bytes);
  });
  testWidgets('checking requires a click', (tester) async {
    await tester.pumpWidget(
      const MaterialApp(home: Scaffold(body: UpdateDialog())),
    );
    expect(find.text('Проверить'), findsOneWidget);
    expect(find.byType(LinearProgressIndicator), findsNothing);
  });
}
