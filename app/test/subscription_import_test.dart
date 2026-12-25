import 'dart:async';
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:yotavpn/core/core_service.dart';
import 'package:yotavpn/core/fake_core_service.dart';
import 'package:yotavpn/platform/system_proxy.dart';
import 'package:yotavpn/profiles/link_parser.dart';
import 'package:yotavpn/profiles/profile.dart';
import 'package:yotavpn/profiles/profile_store.dart';
import 'package:yotavpn/profiles/secret_store.dart';
import 'package:yotavpn/profiles/subscription.dart';
import 'package:yotavpn/ui/app_state.dart';

class _FailingStore extends ProfileStore {
  _FailingStore({required super.secrets});

  bool failSave = false;

  @override
  Future<void> saveProfiles(List<Profile> profiles) async {
    if (failSave) {
      throw const ProfileStorageException('Не удалось сохранить данные приложения.');
    }
    await super.saveProfiles(profiles);
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const secret = 'super-secret-password';
  const first = 'hy2://$secret@first.example.com:443#First';
  const second = 'hy2://$secret@second.example.com:443#Second';
  const manual = 'hy2://$secret@local.example.com:443#Local';
  const url = 'https://updates.example.com/list';

  setUp(() => SharedPreferences.setMockInitialValues({}));

  Future<AppState> open({
    required String Function() body,
    bool Function()? failFetch,
    ProfileStore? store,
    FakeCoreService? core,
  }) async {
    final state = AppState(
      core: core ?? FakeCoreService(delay: Duration.zero),
      store: store ?? ProfileStore(secrets: MemorySecretStore()),
      systemProxy: NoopSystemProxy(),
      fetchSubscription: (_) async {
        if (failFetch?.call() ?? false) {
          throw const SubscriptionException('Не удалось загрузить подписку.');
        }
        return SubscriptionDocument(body());
      },
    );
    addTearDown(state.dispose);
    await state.init();
    await state.importText(manual);
    await state.addSubscription(url);
    return state;
  }

  String subId(AppState state) => state.subscriptions.single.id;

  test('a plain and a base64 body of 1000 profiles both import', () async {
    final lines = [for (var i = 0; i < 1000; i++) 'hy2://$secret@s$i.example.com:443#S$i'];
    var text = lines.join('\n');
    final state = await open(body: () => text);
    expect(state.profiles.where((profile) => profile.subscriptionId != null), hasLength(1000));
    expect(state.subscriptionErrors, isEmpty);
    expect(state.lastSubscriptionImport(subId(state))!.summary, isNot(contains(secret)));

    text = base64.encode(utf8.encode(lines.join('\n')));
    final again = await state.refreshSubscription(subId(state));
    expect(again!.updated, 1000);
    expect(again.added, 0);
    expect(state.profiles.where((profile) => profile.subscriptionId != null), hasLength(1000));
  });

  test('one unsupported link waits for confirmation and then keeps the working rows', () async {
    final lines = [
      for (var i = 0; i < 99; i++) 'hy2://$secret@s$i.example.com:443#S$i',
      'wireguard://$secret@wg.example.com:51820#Nope',
    ];
    var full = false;
    final state = await open(body: () => full ? lines.join('\n') : lines.first);
    final kept = state.profiles.map((profile) => profile.id).toList();
    full = true;
    final plan = await state.refreshSubscription(subId(state));
    expect(plan, isNotNull);
    expect(plan!.processed, 99);
    expect(plan.added, 98);
    expect(plan.updated, 1);
    expect(plan.unsupported, 1);
    expect(plan.damaged, 0);
    expect(plan.duplicates, 0);
    expect(state.profiles.map((profile) => profile.id), kept);
    expect(state.pendingSubscription(subId(state)), same(plan));
    expect(plan.errors.single.preview, isNot(contains(secret)));
    expect(state.logs.map((line) => line.message).join('\n'), isNot(contains(secret)));

    await state.applyPendingSubscription(subId(state), plan);
    expect(state.pendingSubscription(subId(state)), isNull);
    expect(state.profiles.where((profile) => profile.subscriptionId != null), hasLength(99));
    expect(state.profiles.any((profile) => profile.name == 'Local'), isTrue);
  });

  test('confirming a partial import preserves newer changes in other sources', () async {
    var text = first;
    final store = ProfileStore(secrets: MemorySecretStore());
    final state = await open(body: () => text, store: store);
    final id = subId(state);
    final local = state.profiles.firstWhere((p) => p.subscriptionId == null);
    final original = state.profiles.firstWhere((p) => p.subscriptionId == id);
    text = '$first\n$second\nwireguard://invalid';
    final pending = await state.refreshSubscription(id);
    expect(pending!.partial, isTrue);
    await state.updateProfile(original.id, name: 'Renamed', favorite: true);
    await state.deleteProfile(local.id);
    await state.importText('hy2://test@later.example.org:443#Later');
    final later = state.profiles.firstWhere((p) => p.name == 'Later');
    await state.select(later.id);
    await state.applyPendingSubscription(id, state.pendingSubscription(id)!);
    final saved = await store.loadProfiles();
    expect(saved.map((p) => p.name), unorderedEquals(['Renamed', 'Second', 'Later']));
    expect(saved.singleWhere((p) => p.id == original.id).favorite, isTrue);
    expect(state.selectedId, later.id);
    expect(state.pendingSubscription(id), isNull);
  });

  test('confirming a partial import cannot roll back a second subscription', () async {
    var text = first;
    final state = await open(body: () => text);
    final id = subId(state);
    text = '$second\nwireguard://invalid';
    await state.refreshSubscription(id);
    text = first;
    final other = await state.addSubscription('https://second.example.org/sub');
    final latest = state.profiles.singleWhere((p) => p.subscriptionId == other);
    await state.applyPendingSubscription(id, state.pendingSubscription(id)!);
    expect(state.profiles.singleWhere((p) => p.subscriptionId == id).name, 'Second');
    expect(state.profiles.where((p) => p.subscriptionId == other).map((p) => p.id), [latest.id]);
  });

  test('an old dialog cannot accept or discard a newer partial update', () async {
    var text = first;
    final state = await open(body: () => text);
    final id = subId(state);
    text = '$first\nwireguard://invalid';
    final old = (await state.refreshSubscription(id))!;
    text = '$second\nwireguard://invalid';
    final current = await state.refreshSubscription(id);
    expect(await state.applyPendingSubscription(id, old), isNull);
    state.discardPendingSubscription(id, old);
    expect(state.pendingSubscription(id), same(current));
    expect(state.profiles.singleWhere((p) => p.subscriptionId == id).name, 'First');
    await state.applyPendingSubscription(id, current!);
    expect(state.profiles.singleWhere((p) => p.subscriptionId == id).name, 'Second');
  });

  test('an automatic refresh with rejected links keeps the previous list', () async {
    final secrets = MemorySecretStore();
    final store = ProfileStore(secrets: secrets);
    const id = 'auto-source';
    await store.writeSubscriptionUrl(id, url);
    await store.saveSubscriptions([
      ProfileSubscription(
        id: id,
        host: 'updates.example.com',
        autoRefresh: true,
        lastUpdated: DateTime.now().subtract(const Duration(days: 3)),
      ),
    ]);
    final seeded = parseLink(first);
    await store.saveProfiles([
      Profile.fromJson({...seeded.toJson(), 'subscriptionId': id}),
    ]);
    final state = AppState(
      core: FakeCoreService(delay: Duration.zero),
      store: store,
      systemProxy: NoopSystemProxy(),
      fetchSubscription: (_) async => SubscriptionDocument(
        '$first\nnot a link\nwireguard://$secret@wg.example.com:1#W',
      ),
    );
    addTearDown(state.dispose);
    await state.init();
    await _until(() => state.subscriptionErrors.containsKey(id) && state.updatingSubscriptions.isEmpty);
    expect(state.profiles, hasLength(1));
    expect(state.profiles.single.name, 'First');
    expect(state.profiles.single.id, seeded.id);
    expect(state.subscriptionErrors[id], contains('Сохранён предыдущий список'));
    expect(state.subscriptionErrors[id], contains('неподдерживаемых 1'));
    expect(state.subscriptionErrors[id], contains('повреждённых 1'));
    expect(state.subscriptionErrors[id], isNot(contains(secret)));
    expect(state.pendingSubscription(id), isNull);
  });

  test('an empty body, damaged base64 and a network error keep the working list', () async {
    var mode = 'ok';
    var fail = false;
    final state = await open(
      body: () => switch (mode) {
        'empty' => '\n# comment\n',
        'base64' => '****',
        _ => first,
      },
      failFetch: () => fail,
    );
    final snapshot = state.profiles.map((profile) => profile.toJson()).toList();
    final stamp = state.subscriptions.single.lastUpdated;

    mode = 'empty';
    expect(await state.refreshSubscription(subId(state)), isNull);
    expect(state.subscriptionErrors[subId(state)], contains('пуста'));

    mode = 'base64';
    expect(await state.refreshSubscription(subId(state)), isNull);
    expect(state.subscriptionErrors[subId(state)], contains('поддерживаемых'));

    fail = true;
    expect(await state.refreshSubscription(subId(state)), isNull);
    expect(state.subscriptionErrors[subId(state)], 'Не удалось загрузить подписку.');
    expect(state.profiles.map((profile) => profile.toJson()), snapshot);
    expect(state.subscriptions.single.lastUpdated, stamp);
    expect((await state.store.loadProfiles()).map((profile) => profile.name), ['Local', 'First']);
  });

  test('duplicates collapse inside one subscription and a different secret stays', () async {
    const other = 'hy2://other-secret@first.example.com:443#Other';
    final state = await open(body: () => '$first\n$first\n$other');
    final plan = state.lastSubscriptionImport(subId(state))!;
    expect(plan, isNot(isA<SubscriptionImport>()));
    expect(plan.added, 2);
    expect(plan.updated, 0);
    expect(plan.duplicates, 1);
    expect(plan.partial, isFalse);
    expect(state.pendingSubscription(subId(state)), isNull);
    expect(state.profiles.map((profile) => profile.name), ['Local', 'First', 'Other']);
  });

  test('profiles from another subscription are not merged or removed', () async {
    final state = await open(body: () => first);
    final firstId = subId(state);
    final otherId = await state.addSubscription('https://other.example.com/list');
    expect(state.subscriptions, hasLength(2));
    expect(state.profiles.where((profile) => profile.subscriptionId == otherId), isNotEmpty);
    expect(state.profiles.where((profile) => profile.subscriptionId == firstId), isNotEmpty);
    expect(state.profiles.map((profile) => profile.subscriptionId).toSet(), {null, firstId, otherId});
    expect(
      state.profiles.where((profile) => profile.subscriptionId == firstId).single.id,
      isNot(state.profiles.where((profile) => profile.subscriptionId == otherId).single.id),
    );
  });

  test('a failed save keeps the previous list and a later refresh can reorder it', () async {
    final store = _FailingStore(secrets: MemorySecretStore());
    var text = '$first\n$second';
    final core = FakeCoreService(delay: Duration.zero);
    final state = await open(body: () => text, store: store, core: core);
    final firstId = state.profiles.singleWhere((profile) => profile.name == 'First').id;
    final secondId = state.profiles.singleWhere((profile) => profile.name == 'Second').id;
    await state.select(firstId);
    await state.connect();
    expect(state.status, CoreStatus.running);
    expect(state.activeProfile?.id, firstId);

    store.failSave = true;
    text = '$second\n$first';
    expect(await state.refreshSubscription(subId(state)), isNull);
    expect(state.subscriptionErrors[subId(state)], contains('Не удалось сохранить'));
    expect(state.profiles.map((profile) => profile.id), containsAll([firstId, secondId]));
    expect(state.profiles.map((profile) => profile.name).toList().indexOf('First'), lessThan(
      state.profiles.map((profile) => profile.name).toList().indexOf('Second'),
    ));
    expect(state.status, CoreStatus.running);

    store.failSave = false;
    final plan = await state.refreshSubscription(subId(state));
    expect(plan!.updated, 2);
    expect(plan.added, 0);
    expect(state.profiles.map((profile) => profile.name), ['Local', 'Second', 'First']);
    expect(state.profiles.singleWhere((profile) => profile.name == 'First').id, firstId);
    expect(state.profiles.singleWhere((profile) => profile.name == 'Second').id, secondId);
    expect(state.selected?.id, firstId);
    expect(state.status, CoreStatus.running);
    expect(state.activeProfile?.id, firstId);

    await state.deleteProfile(firstId);
    expect(state.profiles.any((profile) => profile.id == firstId), isFalse);
    expect(state.selected?.id, isNot(firstId));
    expect(state.status, CoreStatus.running);
    expect(state.activeProfile?.id, firstId);
  });

  test('a renamed favorite keeps its local fields when the subscription renames the server', () async {
    var text = first;
    final state = await open(body: () => text);
    final id = state.profiles.singleWhere((profile) => profile.name == 'First').id;
    final checked = DateTime.utc(2026, 1, 2, 3, 4, 5);
    await state.updateProfile(
      id,
      name: 'Мой',
      favorite: true,
      customGroup: 'Дом',
      delayMs: 42,
      checkedAt: checked,
      connectedAt: checked,
      consecutiveErrors: 2,
    );
    text = 'hy2://$secret@first.example.com:443#Renamed';
    final plan = await state.refreshSubscription(subId(state));
    expect(plan!.updated, 1);
    final profile = state.profiles.singleWhere((item) => item.id == id);
    expect(profile.name, 'Мой');
    expect(profile.importedName, 'Renamed');
    expect(profile.favorite, isTrue);
    expect(profile.customGroup, 'Дом');
    expect(profile.delayMs, 42);
    expect(profile.checkedAt, checked);
    expect(profile.connectedAt, checked);
    expect(profile.consecutiveErrors, 2);

    final stored = (await state.store.loadProfiles()).singleWhere((item) => item.id == id);
    expect(stored.name, 'Мой');
    expect(stored.favorite, isTrue);
    final prefs = await SharedPreferences.getInstance();
    expect(prefs.getString('profiles.v1'), isNot(contains(secret)));
  });

  test('an old profile document without the new fields still loads', () async {
    final legacy = Profile.fromJson({
      'id': '0123456789abcdef',
      'name': 'Old',
      'type': 'hysteria2',
      'server': 'a.example.com',
      'port': 443,
    });
    expect(legacy.favorite, isFalse);
    expect(legacy.customGroup, isEmpty);
    expect(legacy.importedName, isNull);
    expect(legacy.delayMs, isNull);
    expect(legacy.checkedAt, isNull);
    expect(legacy.connectedAt, isNull);
    expect(legacy.consecutiveErrors, 0);

    final secrets = MemorySecretStore();
    await secrets.write(ProfileStore.secretKey(legacy.id), jsonEncode({'password': secret}));
    SharedPreferences.setMockInitialValues({
      'profiles.v1': jsonEncode([
        {'id': legacy.id, 'name': 'Old', 'type': 'hysteria2', 'server': 'a.example.com', 'port': 443},
      ]),
    });
    final loaded = await ProfileStore(secrets: secrets).loadProfiles();
    expect(loaded.single.name, 'Old');
    expect(loaded.single.password, secret);
    expect(loaded.single.favorite, isFalse);
    expect(jsonDecode(secrets.values[ProfileStore.secretKey(legacy.id)]!), {'password': secret});
    expect((await SharedPreferences.getInstance()).getString('profiles.v1'), isNot(contains(secret)));
  });

  test('more than 4096 profiles and an oversized body are refused without replacing the list', () async {
    var text = first;
    final state = await open(body: () => text);
    final snapshot = state.profiles.map((profile) => profile.id).toList();
    text = [for (var i = 0; i < maxSubscriptionProfiles + 1; i++) 'hy2://$secret@s$i.example.com:443#S$i'].join('\n');
    expect(await state.refreshSubscription(subId(state)), isNull);
    expect(state.subscriptionErrors[subId(state)], contains('4096'));
    expect(state.profiles.map((profile) => profile.id), snapshot);

    await expectLater(
      readBoundedBody(Stream<List<int>>.value(List<int>.filled(maxSubscriptionBytes + 1, 65))),
      throwsA(isA<SubscriptionException>()),
    );
    expect(
      () => followSubscriptionRedirect(Uri.parse('https://cdn.example/a'), 'http://cdn.example/b'),
      throwsA(isA<SubscriptionException>()),
    );
    expect(
      followSubscriptionRedirect(Uri.parse('https://cdn.example/a'), '/b'),
      Uri.parse('https://cdn.example/b'),
    );
    expect(maxSubscriptionRedirects, 3);
    expect(subscriptionConnectTimeout, const Duration(seconds: 8));
    expect(subscriptionTotalTimeout, const Duration(seconds: 20));
  });

  test('a second refresh of the same subscription does not start another download', () async {
    var text = first;
    final hold = Completer<SubscriptionDocument>();
    var holdNext = false;
    var calls = 0;
    final state = AppState(
      core: FakeCoreService(delay: Duration.zero),
      store: ProfileStore(secrets: MemorySecretStore()),
      systemProxy: NoopSystemProxy(),
      fetchSubscription: (_) {
        calls++;
        if (holdNext) return hold.future;
        return Future<SubscriptionDocument>.value(SubscriptionDocument(text));
      },
    );
    addTearDown(state.dispose);
    await state.init();
    await state.addSubscription(url);
    final id = subId(state);
    holdNext = true;
    final firstRefresh = state.refreshSubscription(id);
    final secondRefresh = state.refreshSubscription(id);
    expect(await secondRefresh, isNull);
    hold.complete(SubscriptionDocument(text));
    await firstRefresh;
    expect(calls, 2);
    expect(state.profiles.where((profile) => profile.subscriptionId == id), hasLength(1));
  });

  test('a copied profile stays manual when the subscription drops the original', () async {
    var text = '$first\n$second';
    final state = await open(body: () => text);
    final id = state.profiles.singleWhere((profile) => profile.name == 'First').id;
    await state.copyProfile(id);
    text = second;
    await state.refreshSubscription(subId(state));
    final copy = state.profiles.singleWhere((profile) => profile.name == 'First (копия)');
    expect(copy.subscriptionId, isNull);
    expect(copy.password, secret);
    expect(state.profiles.any((profile) => profile.id == id), isFalse);
    expect(state.profiles.map((profile) => profile.name), contains('Second'));
  });
}

Future<void> _until(bool Function() cond) async {
  for (var i = 0; i < 100 && !cond(); i++) {
    await Future<void>.delayed(const Duration(milliseconds: 20));
  }
  expect(cond(), isTrue);
}
