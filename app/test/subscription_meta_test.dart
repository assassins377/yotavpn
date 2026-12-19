import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:yotavpn/core/fake_core_service.dart';
import 'package:yotavpn/platform/system_proxy.dart';
import 'package:yotavpn/profiles/link_parser.dart';
import 'package:yotavpn/profiles/profile.dart';
import 'package:yotavpn/profiles/profile_share.dart';
import 'package:yotavpn/profiles/profile_store.dart';
import 'package:yotavpn/profiles/secret_store.dart';
import 'package:yotavpn/profiles/subscription.dart';
import 'package:yotavpn/ui/app_state.dart';
import 'package:yotavpn/ui/subscriptions_screen.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() => SharedPreferences.setMockInitialValues({}));

  test('subscription headers are checked and external links stay closed', () {
    final notice = parseSubscriptionHeaders({
      'Subscription-Userinfo': 'upload=10; download=30; total=100; expire=1893456000',
      'Profile-Update-Interval': '12',
      'Profile-Title': 'Моя\nподписка',
      'Support-URL': 'http://insecure.example/help',
      'Profile-Web-Page-URL': 'https://example.com/account',
    });
    expect(notice.usedBytes, 40);
    expect(notice.remainingBytes, 60);
    expect(notice.expireAt, DateTime.utc(2030, 1, 1));
    expect(notice.updateIntervalHours, 12);
    expect(notice.title, 'Моя подписка');
    expect(notice.supportUrl, isNull);
    expect(notice.webPageUrl, 'https://example.com/account');
    expect(formatTraffic(40), '40 Б');

    final junk = parseSubscriptionHeaders({
      'subscription-userinfo': 'upload=-1; download=nope; total=0; expire=5',
      'profile-update-interval': '0',
      'profile-title': '\n',
      'support-url': 'https://user:pass@example.com/help',
    });
    expect(junk.usedBytes, isNull);
    expect(junk.remainingBytes, isNull);
    expect(junk.expireAt, isNull);
    expect(junk.updateIntervalHours, isNull);
    expect(junk.title, isNull);
    expect(junk.supportUrl, isNull);
  });

  test('an old autoRefresh flag becomes a daily interval and errors back off', () async {
    final legacy = ProfileSubscription.fromJson({
      'id': 'saved',
      'host': 'example.com',
      'autoRefresh': true,
      'lastUpdated': '2020-01-01T00:00:00.000Z',
    });
    expect(legacy.refreshInterval, SubscriptionInterval.daily);
    expect(legacy.autoRefresh, isTrue);
    final again = ProfileSubscription.fromJson(legacy.toJson());
    expect(again.refreshInterval, SubscriptionInterval.daily);

    var calls = 0;
    final state = AppState(
      core: FakeCoreService(delay: Duration.zero),
      store: ProfileStore(secrets: MemorySecretStore()),
      systemProxy: NoopSystemProxy(),
      fetchSubscription: (_) async {
        calls++;
        throw const SubscriptionException('Не удалось загрузить подписку.');
      },
    );
    addTearDown(state.dispose);
    await state.init();
    await state.addSubscription('https://example.com/list');
    expect(calls, 1);
    expect(state.subscriptions.single.consecutiveFailures, 1);
    await state.setSubscriptionInterval(state.subscriptions.single.id, SubscriptionInterval.hourly);
    expect(state.subscriptions.single.retryAfter, const Duration(hours: 2));
    await state.refreshDueSubscriptions();
    expect(calls, 1);

    await state.setSubscriptionInterval(state.subscriptions.single.id, SubscriptionInterval.provider);
    final provider = state.subscriptions.single.copyWith(
      notice: const SubscriptionNotice(updateIntervalHours: 6),
      applyNotice: true,
      consecutiveFailures: 0,
    );
    expect(provider.retryAfter, const Duration(hours: 6));
    expect(provider.copyWith(consecutiveFailures: 1).retryAfter, const Duration(hours: 12));
  });

  test('the same address and port with a different secret are not duplicates', () {
    final a = parseLink('hy2://one@same.example.com:443#A');
    final b = parseLink('hy2://two@same.example.com:443#B');
    final copy = parseLink('hy2://one@same.example.com:443#Other name');
    expect(duplicateProfileGroups([a, b]), isEmpty);
    expect(duplicateProfileGroups([a, copy]), hasLength(1));
  });

  test('a share link round-trips the connection and not a renamed title only', () {
    const links = [
      'hy2://pw@a.example.com:443?obfs=salamander&obfs-password=secret#Hy',
      'vless://11111111-2222-3333-4444-555555555555@vpn.example.com:443?type=tcp&security=reality&pbk=Z84J2IelR9ch3k8VtlVhhs5ycBUlXA7wHBWcBrjqnAw&sid=ab&sni=www.example.org&fp=chrome&flow=xtls-rprx-vision&encryption=none#V',
      'trojan://pw@t.example.com:443?security=tls&type=ws&path=%2Fsocket&host=t.example.org#T',
      'tuic://11111111-2222-3333-4444-555555555555:pw@tuic.example.com:443?sni=tuic.example.com&congestion_control=bbr#U',
      'ss://YWVzLTI1Ni1nY206cHc@s.example.com:8388#S',
      'vmess://11111111-2222-3333-4444-555555555555@vmess.example.com:443?type=tcp&security=tls&sni=vmess.example.com#M',
      'vless://11111111-2222-3333-4444-555555555555@x.example.com:443?type=xhttp&security=tls&sni=x.example.com&path=%2Fxh&mode=packet-up&encryption=none#X',
    ];
    for (final link in links) {
      final profile = parseLink(link);
      final again = parseLink(profileShareLink(profile));
      expect(again.connectionKey, profile.connectionKey, reason: link);
      expect(again.name, profile.name, reason: link);
    }
  });

  testWidgets('the subscription card shows traffic and leaves the page as text', (tester) async {
    final store = ProfileStore(secrets: MemorySecretStore());
    const id = 'src';
    await store.writeSubscriptionUrl(id, 'https://example.com/list');
    await store.saveSubscriptions([
      ProfileSubscription(
        id: id,
        host: 'example.com',
        refreshInterval: SubscriptionInterval.hourly,
        lastUpdated: DateTime.now(),
        lastAttempt: DateTime.now(),
        title: 'Моя подписка',
        uploadBytes: 100,
        downloadBytes: 300,
        totalBytes: 1000,
        supportUrl: 'https://example.com/help',
        webPageUrl: 'https://example.com/account',
      ),
    ]);
    final state = AppState(
      core: FakeCoreService(delay: Duration.zero),
      store: store,
      systemProxy: NoopSystemProxy(),
      fetchSubscription: (_) async => throw StateError('refresh was not due'),
    );
    addTearDown(state.dispose);
    await state.init();
    await tester.pumpWidget(MaterialApp(home: SubscriptionsScreen(state: state)));
    await tester.pumpAndSettle();
    expect(find.text('Моя подписка'), findsOneWidget);
    expect(find.text('Использовано: 400 Б'), findsOneWidget);
    expect(find.text('Лимит: 1000 Б'), findsOneWidget);
    expect(find.text('Осталось: 600 Б'), findsOneWidget);
    expect(find.text('Серверов: 0'), findsOneWidget);
    expect(find.textContaining('https://example.com/help'), findsOneWidget);
    expect(find.textContaining('https://example.com/account'), findsOneWidget);
    expect(state.subscriptions.single.title, 'Моя подписка');
  });
}
