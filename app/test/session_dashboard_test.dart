import 'dart:async';
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:yotavpn/core/core_diagnostics.dart';
import 'package:yotavpn/core/session_history.dart';
import 'package:yotavpn/core/traffic_account.dart';
import 'package:yotavpn/profiles/profile.dart';
import 'package:yotavpn/ui/session_dashboard.dart';

class _Feed extends CoreDiagnostics {
  _Feed() : super(port: 1, secret: 'fake');
  final data = StreamController<TrafficSample>(sync: true);
  @override
  Stream<TrafficSample> traffic() => data.stream;
}

void main() {
  setUp(() => SharedPreferences.setMockInitialValues({}));
  final start = DateTime(2026, 1, 1, 12);
  void session(SessionHistory h, int i) {
    h.begin(start, ProfileType.vless, true);
    h.begin(start, ProfileType.trojan, false);
    h.finish(start.add(Duration(seconds: i)), 100, 200);
    h.finish(start, null, null);
  }

  test(
    'bounded history is memory only until enabled, no duplicate finishes',
    () async {
      final h = SessionHistory();
      await h.load();
      for (var i = 1; i <= 55; i++) {
        session(h, i);
      }
      await h.flushed;
      expect(h.entries.length, 50);
      expect(h.entries.first.seconds, 55);
      expect(h.entries.last.seconds, 6);
      expect(h.entries.first.protocol, ProfileType.vless);
      final prefs = await SharedPreferences.getInstance();
      expect(prefs.containsKey(SessionHistory.key), isFalse);
      await h.setPersist(true);
      final raw = jsonDecode(prefs.getString(SessionHistory.key)!) as List;
      expect(raw.first, [
        start.millisecondsSinceEpoch,
        55,
        'vless',
        true,
        100,
        200,
      ]);
      final restored = SessionHistory();
      await restored.load();
      expect(restored.entries.length, 50);
      expect(restored.persist, isTrue);
      await restored.setPersist(false);
      expect(prefs.containsKey(SessionHistory.key), isFalse);
      expect(restored.entries.length, 50);
      await restored.clear();
      expect(restored.entries, isEmpty);
    },
  );

  test(
    'history does not overwrite damaged data without explicit clearing',
    () async {
      SharedPreferences.setMockInitialValues({SessionHistory.key: '[[false]]'});
      final h = SessionHistory();
      await h.load();
      session(h, 1);
      await h.flushed;
      expect(h.error, isNotNull);
      final prefs = await SharedPreferences.getInstance();
      expect(prefs.getString(SessionHistory.key), '[[false]]');
      await h.clear();
      expect(prefs.containsKey(SessionHistory.key), isFalse);
      expect(h.error, isNull);
    },
  );

  test(
    'clock regression, missing diagnostics, clear and write ordering',
    () async {
      final h = SessionHistory();
      await h.setPersist(true);
      session(h, 5);
      final clearing = h.clear();
      await clearing;
      h.begin(start, ProfileType.tuic, false);
      h.finish(start.subtract(const Duration(minutes: 1)), null, null);
      await h.flushed;
      final loaded = SessionHistory();
      await loaded.load();
      expect(loaded.entries.single.seconds, 0);
      expect(loaded.entries.single.down, isNull);
    },
  );

  testWidgets('chart waits, draws bounded samples, marks gaps and resets', (
    tester,
  ) async {
    final account = TrafficAccount();
    final feed = _Feed();
    account.follow(feed);
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(body: SpeedChart(account: account)),
      ),
    );
    expect(find.text('Ожидание данных'), findsOneWidget);
    for (var i = 0; i < 70; i++) {
      feed.data.add((upload: i, download: i * 1000));
    }
    await tester.pump();
    expect(account.recent.length, 60);
    expect(account.recent.first!.upload, 10);
    expect(find.text('Пик · 552 Кбит/с'), findsOneWidget);
    unawaited(feed.data.close());
    await tester.pump();
    expect(account.recent.last, isNull);
    expect(account.measured, isTrue);
    account.follow(null);
    await tester.pump();
    expect(account.recent, isEmpty);
    expect(account.measured, isFalse);
    account.dispose();
  });

  testWidgets(
    'clearing completed entries needs confirmation and keeps the live session',
    (tester) async {
      final h = SessionHistory();
      await h.load();
      session(h, 5);
      h.begin(start, ProfileType.tuic, false);
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(body: SessionList(history: h)),
        ),
      );
      expect(find.text('VLESS · TUN'), findsOneWidget);
      for (final choice in ['Отмена', 'Очистить']) {
        await tester.tap(find.text('Очистить историю'));
        await tester.pumpAndSettle();
        expect(h.entries.length, 1);
        await tester.tap(find.text(choice));
        await tester.pumpAndSettle();
      }
      expect(h.entries, isEmpty);
      h.finish(start, null, null);
      expect(h.entries.single.protocol, ProfileType.tuic);
      await tester.pumpAndSettle();
    },
  );
}
