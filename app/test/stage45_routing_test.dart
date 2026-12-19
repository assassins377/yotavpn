import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:yotavpn/config/app_settings.dart';
import 'package:yotavpn/config/config_generator.dart';
import 'package:yotavpn/config/route_catalog.dart';
import 'package:yotavpn/config/route_conflicts.dart';
import 'package:yotavpn/config/route_preview.dart';
import 'package:yotavpn/config/route_rule.dart';
import 'package:yotavpn/config/rule_set_store.dart';
import 'package:yotavpn/profiles/link_parser.dart';
import 'package:yotavpn/profiles/profile_store.dart';
import 'package:yotavpn/profiles/secret_store.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  final profile = parseLink('hy2://pw@a.example.com:443#A');
  final exit = parseLink('vless://11111111-1111-4111-8111-111111111111@b.example.com:443#B');
  const gen = ConfigGenerator();

  RouteRule rule({
    required String id,
    String name = 'Правило',
    RouteCondition condition = RouteCondition.domain,
    List<String> values = const ['vpn.example.com'],
    RouteAction action = RouteAction.vpn,
    int priority = 10,
  }) => RouteRule(
    id: id,
    name: name,
    enabled: true,
    condition: condition,
    values: values,
    action: action,
    priority: priority,
  );

  List<RouteRule> many(int count, {int? lastPriority}) => [
    for (var i = 0; i < count; i++)
      rule(
        id: i.toRadixString(16).padLeft(16, '0'),
        name: 'Правило $i',
        values: ['u$i.example.com'],
        priority: i == count - 1 && lastPriority != null ? lastPriority : (i + 1) * 10,
      ),
  ];

  Map<String, dynamic> configOf(AppSettings settings) => gen.generate(profile, settings);

  List<Map<String, dynamic>> rulesOf(Map<String, dynamic> config) =>
      ((config['route'] as Map)['rules'] as List).cast<Map<String, dynamic>>();

  setUp(() => SharedPreferences.setMockInitialValues({}));

  test('user rules stay ahead of categories at 999, 1000, 1001 and 5000', () {
    expect(categoryPriority('youtube'), 1);
    expect(categoryPriority('youtube'), lessThan(10000));
    for (final count in [999, 1000, 1001, 5000]) {
      final settings = AppSettings(
        routeMode: RouteMode.exclusions,
        rules: many(count, lastPriority: 1000000),
        categories: const [CategoryChoice(id: 'youtube', enabled: true, action: RouteAction.direct)],
        ruDirect: true,
      );
      final rows = rulesOf(configOf(settings));
      final privateAt = rows.indexWhere((row) => row['ip_is_private'] == true);
      final firstUser = rows.indexWhere((row) => row.containsKey('domain'));
      final lastUser = rows.lastIndexWhere((row) => row.containsKey('domain'));
      final firstList = rows.indexWhere((row) => row.containsKey('rule_set') || row.containsKey('domain_suffix'));
      expect(privateAt, greaterThanOrEqualTo(0), reason: '$count');
      expect(firstUser, greaterThan(privateAt), reason: '$count');
      expect(lastUser, lessThan(firstList), reason: '$count');
      expect(rows[lastUser]['domain'], ['u${count - 1}.example.com']);
      final dns = ((configOf(settings)['dns'] as Map)['rules'] as List).cast<Map>();
      final userDns = dns.indexWhere((row) => row['domain'] != null && row['server'] == 'dns-remote');
      final listDns = dns.indexWhere((row) => row['rule_set'] != null && row['server'] == 'dns-local');
      expect(userDns, greaterThanOrEqualTo(0), reason: '$count');
      expect(userDns, lessThan(listDns), reason: '$count');
    }
  });

  test('a catch-all reject stays after every user rule and category', () {
    final blocked = configOf(
      AppSettings(
        routeMode: RouteMode.custom,
        customDefault: RouteAction.block,
        rules: many(1001, lastPriority: 1000000),
        categories: const [CategoryChoice(id: 'ads', enabled: true, action: RouteAction.block)],
      ),
    );
    final rows = rulesOf(blocked);
    expect(rows.last['action'], 'reject');
    expect(rows.last.containsKey('domain'), isFalse);
    expect((blocked['route'] as Map)['final'], 'proxy');
    expect(rows.indexWhere((row) => row.containsKey('domain')), lessThan(rows.indexWhere((row) => row.containsKey('rule_set'))));
  });

  test('system rules shadow private addresses, DNS, QUIC, IPv6 and Windows exceptions', () {
    final notes = findSystemShadows(
      AppSettings(
        routeMode: RouteMode.custom,
        enableIpv6: true,
        blockQuic: true,
        ruDirect: true,
        directAppPaths: const [r'C:\Games\Game.exe'],
        rules: [
          rule(id: '0000000000000001', name: 'Частный', condition: RouteCondition.ipv4, values: const ['10.1.2.3'], action: RouteAction.block),
          rule(id: '0000000000000002', name: 'Широкая', condition: RouteCondition.cidr, values: const ['0.0.0.0/0'], action: RouteAction.vpn),
          rule(id: '0000000000000003', name: 'Свой прямой', condition: RouteCondition.ipv4, values: const ['192.168.1.1'], action: RouteAction.direct),
          rule(id: '0000000000000004', name: 'Петля', condition: RouteCondition.ipv6, values: const ['::1'], action: RouteAction.vpn),
          rule(id: '0000000000000005', name: 'DNS', condition: RouteCondition.portRange, values: const ['1:100']),
          rule(id: '0000000000000006', name: 'QUIC', condition: RouteCondition.udp, values: const [], action: RouteAction.vpn),
          rule(id: '0000000000000007', name: 'Порт 443', condition: RouteCondition.portRange, values: const ['443']),
          rule(
            id: '0000000000000008',
            name: 'Игра',
            condition: RouteCondition.windowsProcess,
            values: const [r'C:\Games\Game.exe'],
            action: RouteAction.vpn,
          ),
          rule(id: '0000000000000009', name: 'Домен', values: const ['vpn.example.com']),
        ],
        categories: const [CategoryChoice(id: 'youtube', enabled: true, action: RouteAction.direct)],
      ),
      android: false,
      windowsTun: true,
    );
    String of(String id) => notes.where((note) => note.ruleId == id).map((note) => note.message).join('\n');
    expect(of('0000000000000001'), contains('не сработает для этих адресов'));
    expect(of('0000000000000002'), contains('Часть адресов'));
    expect(of('0000000000000003'), isEmpty);
    expect(of('0000000000000004'), contains('частные сети'));
    expect(of('0000000000000005'), contains('портом 53'));
    expect(of('0000000000000006'), contains('QUIC'));
    expect(of('0000000000000007'), contains('QUIC'));
    expect(of('0000000000000008'), contains('исключениях Windows'));
    expect(notes.any((note) => note.ruleId.isEmpty && note.message.contains('раньше готовых списков')), isTrue);

    final family = findSystemShadows(
      AppSettings(
        routeMode: RouteMode.custom,
        enableIpv6: false,
        rules: [rule(id: '000000000000000a', name: 'Шесть', condition: RouteCondition.ipv6, values: const ['2001:db8::1'], action: RouteAction.block)],
      ),
      android: false,
      windowsTun: false,
    );
    expect(family.single.message, contains('IPv6'));
    expect(family.single.message, isNot(contains('частн')));

    final packages = findSystemShadows(
      AppSettings(
        routeMode: RouteMode.exclusions,
        androidSplit: AndroidSplit.exceptSelected,
        androidPackages: const ['com.example.browser'],
        rules: [
          rule(id: '000000000000000b', name: 'Блок', condition: RouteCondition.androidPackage, values: const ['com.example.browser'], action: RouteAction.block),
          rule(id: '000000000000000c', name: 'Вернуть', condition: RouteCondition.androidPackage, values: const ['com.example.mail'], action: RouteAction.vpn),
        ],
      ),
      android: true,
      windowsTun: false,
    );
    expect(packages.map((note) => note.message).join('\n'), contains('не заблокирует приложение'));
    expect(packages.map((note) => note.message).join('\n'), contains('не вернёт приложение'));
  });

  test('preview tells that user rules are checked before the Russian list', () {
    final preview = previewRoute(
      'news.ru',
      mode: RouteMode.exclusions,
      customDefault: RouteAction.vpn,
      enableIpv6: false,
      android: false,
      tun: true,
      rules: const [],
      ruDirect: true,
    );
    expect(preview.reason, contains('Свои правила проверяются раньше этого списка'));
  });

  test('a cascade profile keeps the new route and the hop', () {
    final second = exit.copyWith(detourId: profile.id);
    final built = gen.generate(
      second,
      AppSettings(routeMode: RouteMode.exclusions, rules: [rule(id: '000000000000000d')]),
      all: [profile, second],
    );
    expect((built['outbounds'] as List).first['detour'], 'hop-1');
    expect(rulesOf(built).any((row) => row['domain']?.toString() == '[vpn.example.com]'), isTrue);
    expect((built['route'] as Map)['final'], 'proxy');
  });

  test('the rule-set store rejects bombs, bad versions and a blocked directory', () async {
    final bomb = zlib.encode(Uint8List(ruleSetMaxDecodedBytes + 1));
    expect(bomb.length, lessThan(ruleSetMaxBytes));
    expect(srsBytesOk([0x53, 0x52, 0x53, 5, ...bomb]), isFalse);
    expect(srsBytesOk([0x53, 0x52, 0x53, 9, ...zlib.encode([1, 2, 3, 4])]), isFalse);
    expect(srsBytesOk([0x53, 0x52, 0x53, 5, 1, 2, 3, 4]), isFalse);

    final blocked = File('${Directory.systemTemp.path}${Platform.pathSeparator}yotavpn-not-a-dir-${DateTime.now().microsecondsSinceEpoch}');
    await blocked.writeAsString('x');
    addTearDown(blocked.delete);
    final store = RuleSetStore(directory: blocked.path, fetch: (_) async => srs([1]));
    await expectLater(
      store.prepare(
        const AppSettings(routeMode: RouteMode.exclusions, categories: [CategoryChoice(id: 'youtube', enabled: true, action: RouteAction.vpn)]),
        force: true,
      ),
      throwsA(isA<RuleSetUnavailable>().having((error) => error.message, 'message', contains('каталог'))),
    );
  });

  test('a failed prepare does not block the next one, and a bad parser keeps the last file', () async {
    final root = await Directory.systemTemp.createTemp('yotavpn-stage45-rules');
    addTearDown(() => root.delete(recursive: true));
    final good = srs([1, 2, 3, 4]);
    var fetches = 0;
    Future<List<int>> fetch(Uri url) async {
      fetches++;
      if (fetches <= 2) throw const SocketException('offline');
      return good;
    }

    final settings = const AppSettings(
      routeMode: RouteMode.exclusions,
      categories: [CategoryChoice(id: 'youtube', enabled: true, action: RouteAction.vpn)],
    );
    final store = RuleSetStore(directory: root.path, fetch: fetch, now: () => DateTime.utc(2026, 12, 19));
    final first = store.prepare(settings, force: true);
    final second = store.prepare(settings, force: true);
    await expectLater(first, throwsA(isA<RuleSetUnavailable>()));
    final ready = await second;
    expect(srsBytesOk(File(ready.files['geosite-youtube']!).readAsBytesSync()), isTrue);

    final kept = List<int>.from(File(ready.files['geosite-youtube']!).readAsBytesSync());
    await File('${ready.files['geosite-youtube']!}.bak').writeAsBytes(kept);
    await File(ready.files['geosite-youtube']!).delete();
    final restored = await store.prepare(settings, force: false);
    expect(fetches, 3);
    expect(File(restored.files['geosite-youtube']!).readAsBytesSync(), kept);

    final strict = RuleSetStore(
      directory: root.path,
      fetch: (_) async => srs([9, 9, 9, 9]),
      now: () => DateTime.utc(2026, 12, 22),
      inspect: (_) async => throw StateError('не список'),
    );
    final warned = await strict.prepare(settings, force: true);
    expect(warned.warnings, isNotEmpty);
    expect(File(warned.files['geosite-youtube']!).readAsBytesSync(), kept);
  });

  test('two overlapping prepares both finish with a readable file', () async {
    final root = await Directory.systemTemp.createTemp('yotavpn-stage45-parallel');
    addTearDown(() => root.delete(recursive: true));
    final payload = srs([4, 5, 6, 7]);
    var fetches = 0;
    final store = RuleSetStore(
      directory: root.path,
      fetch: (_) async {
        fetches++;
        await Future<void>.delayed(const Duration(milliseconds: 20));
        return payload;
      },
      now: () => DateTime.utc(2026, 12, 19),
    );
    const settings = AppSettings(
      routeMode: RouteMode.exclusions,
      categories: [CategoryChoice(id: 'youtube', enabled: true, action: RouteAction.vpn)],
    );
    final both = await Future.wait([store.prepare(settings, force: true), store.prepare(settings, force: true)]);
    expect(fetches, 2);
    for (final result in both) {
      expect(srsBytesOk(File(result.files['geosite-youtube']!).readAsBytesSync()), isTrue);
    }
  });

  test('test-process timings for profiles, settings, routes and rule-set prepare', () async {
    final secrets = MemorySecretStore();
    final store = ProfileStore(secrets: secrets);
    Future<void> timeProfiles(int count) async {
      final profiles = [for (var i = 0; i < count; i++) parseLink('hy2://pw@s$i.example.com:443#S$i')];
      final save = Stopwatch()..start();
      await store.saveProfiles(profiles);
      save.stop();
      final load = Stopwatch()..start();
      final loaded = await store.loadProfiles();
      load.stop();
      expect(loaded, hasLength(count));
      debugPrint('stage45 profiles $count save ${save.elapsedMilliseconds} ms load ${load.elapsedMilliseconds} ms');
    }

    await timeProfiles(1000);
    await timeProfiles(4096);

    final rules = many(5000);
    final settings = AppSettings(routeMode: RouteMode.exclusions, rules: rules);
    final saveSettings = Stopwatch()..start();
    await store.saveSettings(settings);
    saveSettings.stop();
    final loadSettings = Stopwatch()..start();
    final loadedSettings = await store.loadSettings();
    loadSettings.stop();
    expect(loadedSettings.rules, hasLength(5000));
    debugPrint('stage45 settings 5000 rules save ${saveSettings.elapsedMilliseconds} ms load ${loadSettings.elapsedMilliseconds} ms');

    for (final count in [1000, 5000]) {
      final watch = Stopwatch()..start();
      final built = configOf(AppSettings(routeMode: RouteMode.exclusions, rules: many(count)));
      watch.stop();
      expect(rulesOf(built).where((row) => row.containsKey('domain')), hasLength(count));
      debugPrint('stage45 generate $count rules ${watch.elapsedMilliseconds} ms');
    }

    final root = await Directory.systemTemp.createTemp('yotavpn-stage45-perf');
    addTearDown(() => root.delete(recursive: true));
    final rulesStore = RuleSetStore(
      directory: root.path,
      fetch: (_) async => srs([1, 2, 3, 4]),
      now: () => DateTime.utc(2026, 12, 19),
    );
    final prepareWatch = Stopwatch()..start();
    await rulesStore.prepare(
      const AppSettings(routeMode: RouteMode.exclusions, categories: [CategoryChoice(id: 'youtube', enabled: true, action: RouteAction.vpn)]),
      force: true,
    );
    prepareWatch.stop();
    debugPrint('stage45 rule-set prepare ${prepareWatch.elapsedMilliseconds} ms rss ${ProcessInfo.currentRss}');
    expect(prepareWatch.elapsedMilliseconds, lessThan(5000));
  });
}

List<int> srs(List<int> payload) => [0x53, 0x52, 0x53, 5, ...zlib.encode(payload)];
