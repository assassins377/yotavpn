import 'dart:async';
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:yotavpn/config/app_settings.dart';
import 'package:yotavpn/config/config_generator.dart';
import 'package:yotavpn/core/fake_core_service.dart';
import 'package:yotavpn/platform/system_proxy.dart';
import 'package:yotavpn/profiles/link_parser.dart';
import 'package:yotavpn/profiles/profile_store.dart';
import 'package:yotavpn/profiles/secret_store.dart';
import 'package:yotavpn/profiles/subscription.dart';
import 'package:yotavpn/ui/app_state.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const original = 'hy2://test@first.example.com:443#First';
  const second = 'hy2://test@second.example.com:443#Second';
  const local = 'hy2://test@local.example.com:443#Local';
  const path = r'C:\Games\Warface (Test)\Game.exe';

  setUp(() => SharedPreferences.setMockInitialValues({}));

  test('Windows TUN matches only the selected executable and retains the proxy default', () {
    final profile = parseLink(original);
    const settings = AppSettings(blockQuic: true, directAppPaths: [path]);
    final reread = AppSettings.fromJson(settings.toJson());
    expect(reread.directAppPaths, [path]);
    expect(reread.sameConnectionAs(settings), isTrue);

    final route = const ConfigGenerator(windows: true).generate(profile, reread)['route'] as Map;
    final rules = (route['rules'] as List).cast<Map>();
    final direct = rules.singleWhere((rule) => rule.containsKey('process_path_regex'));
    final pattern = (direct['process_path_regex'] as List).single as String;
    expect(pattern, startsWith('(?i)'));
    final match = RegExp(pattern.substring(4), caseSensitive: false);
    expect(match.hasMatch(path.toUpperCase()), isTrue);
    expect(match.hasMatch(r'C:\Other\Game.exe'), isFalse);
    expect(match.hasMatch('${path}2'), isFalse);
    expect(direct['outbound'], 'direct');
    expect(rules.indexOf(direct), lessThan(rules.indexWhere((rule) => rule['protocol'] == 'quic')));
    expect(route['final'], 'proxy');
    expect(route['find_process'], isTrue);
    final windowsWithoutExceptions = const ConfigGenerator(windows: true).generate(profile, const AppSettings());
    expect((windowsWithoutExceptions['route'] as Map)['find_process'], isTrue);

    for (final (generator, config) in [
      (const ConfigGenerator(windows: true), settings.copyWith(mode: ConnectionMode.systemProxy)),
      (const ConfigGenerator(android: true), settings),
      (const ConfigGenerator(), settings),
    ]) {
      final routes = generator.generate(profile, config)['route'] as Map;
      expect(routes.containsKey('find_process'), isFalse);
      expect((routes['rules'] as List).cast<Map>().any((rule) => rule.containsKey('process_path_regex')), isFalse);
    }
  });

  test('subscription refresh preserves matching IDs, selection and the last working list', () async {
    final store = ProfileStore(secrets: MemorySecretStore());
    var body = original;
    var fail = false;
    final state = AppState(
      core: FakeCoreService(delay: Duration.zero),
      store: store,
      systemProxy: NoopSystemProxy(),
      fetchSubscription: (_) async {
        if (fail) throw const SubscriptionException('Не удалось загрузить подписку.');
        return SubscriptionDocument(body);
      },
    );
    addTearDown(state.dispose);

    await state.init();
    await state.importText(local);
    await state.addSubscription('https://example.com/list?token=private-placeholder');
    final subscription = state.subscriptions.single;
    final selected = state.profiles.singleWhere((profile) => profile.subscriptionId == subscription.id).id;
    await state.select(selected);

    body = base64.encode(utf8.encode('$original\n$second\n$original'));
    await state.refreshSubscription(subscription.id);
    expect(state.profiles.map((profile) => profile.name), ['Local', 'First', 'Second']);
    expect(state.selected?.id, selected);
    final snapshot = state.profiles.map((profile) => profile.toJson()).toList();
    final timestamp = state.subscriptions.single.lastUpdated;
    final prefs = await SharedPreferences.getInstance();
    for (final key in prefs.getKeys()) {
      expect(prefs.get(key).toString(), isNot(contains('private-placeholder')));
    }

    body = '';
    await state.refreshSubscription(subscription.id);
    expect(state.subscriptionErrors[subscription.id], isNotNull);
    expect(state.profiles.map((profile) => profile.toJson()), snapshot);
    fail = true;
    await state.refreshSubscription(subscription.id);
    expect(state.subscriptions.single.lastUpdated, timestamp);
    expect((await store.loadProfiles()).map((profile) => profile.toJson()), snapshot);
  });

  test('an enabled subscription refreshes on startup after its last update expires', () async {
    final store = ProfileStore(secrets: MemorySecretStore());
    const id = 'saved-subscription';
    await store.writeSubscriptionUrl(id, 'https://example.com/list');
    await store.saveSubscriptions([
      ProfileSubscription(
        id: id,
        host: 'example.com',
        autoRefresh: true,
        lastUpdated: DateTime.now().subtract(const Duration(days: 2)),
      ),
    ]);
    final checked = Completer<void>();
    final state = AppState(
      core: FakeCoreService(delay: Duration.zero),
      store: store,
      systemProxy: NoopSystemProxy(),
      fetchSubscription: (_) async => SubscriptionDocument(original),
    );
    addTearDown(state.dispose);
    state.addListener(() {
      if (state.profiles.any((profile) => profile.subscriptionId == id) &&
          state.updatingSubscriptions.isEmpty &&
          !checked.isCompleted) {
        checked.complete();
      }
    });

    await state.init();
    await checked.future.timeout(const Duration(seconds: 3));
    expect(state.subscriptionErrors, isEmpty);
    expect(DateTime.now().difference(state.subscriptions.single.lastUpdated!).inHours, 0);
  });
}
