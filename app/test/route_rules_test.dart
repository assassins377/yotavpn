import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:yotavpn/config/app_settings.dart';
import 'package:yotavpn/config/config_generator.dart';
import 'package:yotavpn/config/route_conflicts.dart';
import 'package:yotavpn/config/route_exchange.dart';
import 'package:yotavpn/config/route_preview.dart';
import 'package:yotavpn/config/route_rule.dart';
import 'package:yotavpn/config/rule_set_store.dart';
import 'package:yotavpn/core/core_service.dart';
import 'package:yotavpn/core/fake_core_service.dart';
import 'package:yotavpn/platform/system_proxy.dart';
import 'package:yotavpn/profiles/link_parser.dart';
import 'package:yotavpn/profiles/profile.dart';
import 'package:yotavpn/profiles/profile_store.dart';
import 'package:yotavpn/profiles/secret_store.dart';
import 'package:yotavpn/ui/app_state.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  final profile = parseLink('hy2://pw@a.example.com:443#A');
  final other = parseLink('vless://11111111-1111-4111-8111-111111111111@b.example.com:443#B');
  const gen = ConfigGenerator();

  RouteRule rule({
    String id = '0123456789abcdef',
    String name = 'Правило',
    bool enabled = true,
    RouteCondition condition = RouteCondition.domain,
    List<String> values = const ['vpn.example.com'],
    RouteAction action = RouteAction.vpn,
    int priority = 10,
    String description = '',
  }) => RouteRule(
    id: id,
    name: name,
    enabled: enabled,
    condition: condition,
    values: values,
    action: action,
    priority: priority,
    description: description,
  );

  Map<String, dynamic> configOf(AppSettings settings, {ConfigGenerator? generator, Profile? selected, List<Profile>? all, bool local = false, Map<String, String> files = const {}}) =>
      (generator ?? gen).generate(selected ?? profile, settings, all: all ?? const [], localRuleSets: local, ruleSetFiles: files);

  List<Map<String, dynamic>> rulesOf(Map<String, dynamic> config) =>
      ((config['route'] as Map)['rules'] as List).cast<Map<String, dynamic>>();

  setUp(() => SharedPreferences.setMockInitialValues({}));

  test('old settings migrate once and keep the previous route', () {
    final ru = AppSettings.fromJson({'mode': 'tun', 'ruDirect': true, 'enableIpv6': true, 'dohServer': '9.9.9.9'});
    expect(ru.routeMode, RouteMode.exclusions);
    expect(ru.ruDirect, isTrue);
    expect(ru.categories, isEmpty);
    expect(ru.enableIpv6, isTrue);
    expect(ru.dohServer, '9.9.9.9');
    final again = AppSettings.fromJson(ru.toJson());
    expect(again.routeMode, RouteMode.exclusions);
    expect(again.categories, isEmpty);
    expect(again.ruDirect, isTrue);

    final apps = AppSettings.fromJson({
      'directAppPaths': [r'C:\Games\Game.exe'],
      'ruDirect': false,
    });
    expect(apps.routeMode, RouteMode.exclusions);
    expect(apps.directAppPaths, [r'C:\Games\Game.exe']);

    final only = AppSettings.fromJson({
      'androidSplit': 'onlySelected',
      'androidPackages': ['com.example.browser'],
    });
    expect(only.routeMode, RouteMode.all);
    expect(only.androidSplit, AndroidSplit.onlySelected);
    expect(only.androidPackages, ['com.example.browser']);

    final plain = AppSettings.fromJson({'mode': 'tun'});
    expect(plain.routeMode, RouteMode.all);
    expect(plain.rules, isEmpty);

    expect(const AppSettings().toJson()['routeMode'], 'legacy');
    expect(AppSettings.fromJson(const AppSettings(ruDirect: true).toJson()).routeMode, RouteMode.legacy);
    expect(() => AppSettings.fromJson({'routeMode': 'magic'}), throwsFormatException);
  });

  test('constructor routing still matches the previous sing-box document', () {
    final legacy = gen.generate(profile, const AppSettings(ruDirect: true));
    final migrated = configOf(AppSettings.fromJson({'ruDirect': true}));
    expect((migrated['route'] as Map)['final'], 'proxy');
    expect((migrated['route'] as Map)['rule_set'], (legacy['route'] as Map)['rule_set']);
    expect(migrated['http_clients'], legacy['http_clients']);
    expect((migrated['dns'] as Map)['rules'], (legacy['dns'] as Map)['rules']);
    expect((migrated['dns'] as Map)['final'], 'dns-remote');
    final legacyRules = rulesOf(legacy).where((rule) => rule.containsKey('domain_suffix') || rule.containsKey('rule_set'));
    final migratedRules = rulesOf(migrated).where((rule) => rule.containsKey('domain_suffix') || rule.containsKey('rule_set'));
    expect(migratedRules, legacyRules);
  });

  test('values, duplicates and conflicts stay in the saved list', () {
    expect(normalizeConditionValue(RouteCondition.domain, 'VPN.Example.com.'), 'vpn.example.com');
    expect(normalizeConditionValue(RouteCondition.domainSuffix, '.ru'), 'ru');
    expect(normalizeConditionValue(RouteCondition.domainKeyword, 'YouTube'), 'youtube');
    expect(normalizeConditionValue(RouteCondition.ipv4, '1.2.3.4'), '1.2.3.4');
    expect(normalizeConditionValue(RouteCondition.ipv6, '::1'), '0:0:0:0:0:0:0:1');
    expect(normalizeConditionValue(RouteCondition.cidr, '10.0.0.0/8'), '10.0.0.0/8');
    expect(normalizeConditionValue(RouteCondition.portRange, '80:443'), '80:443');
    expect(() => normalizeConditionValue(RouteCondition.domain, 'not a domain'), throwsFormatException);
    expect(() => normalizeConditionValue(RouteCondition.ipv4, '1.2.3.256'), throwsFormatException);
    expect(() => normalizeConditionValue(RouteCondition.portRange, '0:10'), throwsFormatException);
    expect(() => RouteRule.parse({'id': 'aa', 'name': 'x', 'enabled': true, 'condition': 'tcp', 'values': [], 'action': 'vpn', 'priority': 1}), throwsFormatException);

    final saved = [
      rule(name: 'Один', values: const ['vpn.example.com']),
      rule(id: 'fedcba9876543210', name: 'Копия', values: const ['vpn.example.com']),
      rule(id: 'abcdefabcdefabcd', name: 'Другое', action: RouteAction.direct, values: const ['direct.example.com'], priority: 20),
    ];
    final notes = findRouteConflicts(saved);
    expect(notes.any((note) => note.message.contains('повторяет')), isTrue);
    expect(saved, hasLength(3));
    final overlap = findRouteConflicts([
      rule(name: 'Широкая', condition: RouteCondition.cidr, values: const ['10.1.0.0/16'], priority: 1),
      rule(id: 'fedcba9876543210', name: 'Ещё шире', condition: RouteCondition.cidr, values: const ['10.0.0.0/8'], action: RouteAction.direct, priority: 2),
    ]);
    expect(overlap.any((note) => note.message.contains('пересекаются')), isTrue);
    final covered = findRouteConflicts([
      rule(name: 'Суффикс', condition: RouteCondition.domainSuffix, values: const ['example.com'], priority: 1),
      rule(id: 'fedcba9876543210', name: 'Точный', condition: RouteCondition.domain, values: const ['a.example.com'], action: RouteAction.block, priority: 2),
    ]);
    expect(covered.any((note) => note.message.contains('перекрыто')), isTrue);
    expect(findRouteConflicts(const []).last.message, contains('пересекаются'));
  });

  test('preview is static and does not treat a guess as a core result', () {
    final settingsRules = [
      rule(),
      rule(id: 'fedcba9876543210', name: 'Порт', condition: RouteCondition.tcp, values: const [], priority: 5),
    ];
    final hit = previewRoute(
      'vpn.example.com',
      mode: RouteMode.exclusions,
      customDefault: RouteAction.vpn,
      enableIpv6: false,
      android: false,
      tun: true,
      rules: settingsRules,
      ruDirect: false,
    );
    expect(hit.confirmedByCore, isFalse);
    expect(hit.action, RouteAction.vpn);
    expect(hit.ruleLabel, 'Правило');
    expect(hit.priority, 10);
    final all = previewRoute(
      'vpn.example.com',
      mode: RouteMode.all,
      customDefault: RouteAction.vpn,
      enableIpv6: false,
      android: false,
      tun: true,
      rules: settingsRules,
      ruDirect: false,
    );
    expect(all.action, RouteAction.vpn);
    expect(all.ruleLabel, 'Маршрут по умолчанию');
    final lan = previewRoute('10.1.2.3', mode: RouteMode.selected, customDefault: RouteAction.vpn, enableIpv6: true, android: false, tun: true, rules: const [], ruDirect: false);
    expect(lan.action, RouteAction.direct);
    expect(lan.mode, RouteMode.selected);
    final missing = previewRoute('other.example.com', mode: RouteMode.exclusions, customDefault: RouteAction.vpn, enableIpv6: false, android: false, tun: true, rules: settingsRules, ruDirect: false);
    expect(missing.limitation, contains('порта или протокола'));
  });

  test('import rejects secrets and keeps the previous document on a bad file', () {
    final text = exportRoutes(
      mode: RouteMode.exclusions,
      customDefault: RouteAction.vpn,
      rules: [rule()],
      categories: const [],
      ruDirect: true,
    );
    expect(text, isNot(contains('password')));
    expect(text, isNot(contains('uuid')));
    final parsed = parseRouteDocument(text);
    expect(parsed.rules.single.name, 'Правило');
    expect(parsed.ruDirect, isTrue);
    expect(() => parseRouteDocument('{"format":"yotavpn-routes","version":2}'), throwsA(isA<RouteExchangeException>()));
    expect(() => parseRouteDocument('{"format":"yotavpn-routes","version":1,"password":"x"}'), throwsA(isA<RouteExchangeException>()));
    expect(() => parseRouteDocument('{"format":"yotavpn-routes","version":1,"note":"vless://u@h:1"}'), throwsA(isA<RouteExchangeException>()));
    expect(() => parseRouteDocument('x' * (routeExchangeMaxBytes + 1)), throwsA(isA<RouteExchangeException>()));
    expect(() => parseRouteDocument('{'), throwsA(isA<RouteExchangeException>()));
  });

  test('four modes, match fields, priorities and duplicates', () {
    final user = [
      rule(priority: 30, values: const ['late.example.com']),
      rule(id: 'fedcba9876543210', priority: 10, name: 'Раннее', values: const ['early.example.com'], action: RouteAction.direct),
      rule(id: 'abcdefabcdefabcd', priority: 20, name: 'Повтор', values: const ['early.example.com'], action: RouteAction.direct),
      rule(id: '0011223344556677', name: 'Сеть', condition: RouteCondition.cidr, values: const ['203.0.113.0/24'], action: RouteAction.block, priority: 40),
      rule(id: '0011223344556678', name: 'Адрес', condition: RouteCondition.ipv4, values: const ['198.51.100.10'], priority: 50),
      rule(id: '0011223344556679', name: 'Шесть', condition: RouteCondition.ipv6, values: const ['2001:db8::1'], priority: 60),
      rule(id: '001122334455667a', name: 'Порты', condition: RouteCondition.portRange, values: const ['1000:2000'], priority: 70),
      rule(id: '001122334455667b', name: 'TCP', condition: RouteCondition.tcp, values: const [], priority: 80),
      rule(id: '001122334455667c', name: 'UDP', condition: RouteCondition.udp, values: const [], action: RouteAction.direct, priority: 90),
    ];
    final selected = configOf(AppSettings(routeMode: RouteMode.selected, rules: user));
    expect((selected['route'] as Map)['final'], 'direct');
    expect((selected['dns'] as Map)['final'], 'dns-remote');
    final rows = rulesOf(selected);
    final early = rows.indexWhere((row) => row['domain']?.toString() == '[early.example.com]');
    final late = rows.indexWhere((row) => row['domain']?.toString() == '[late.example.com]');
    expect(early, greaterThanOrEqualTo(0));
    expect(early, lessThan(late));
    expect(rows.where((row) => row['domain']?.toString() == '[early.example.com]'), hasLength(1));
    expect(rows.any((row) => row['ip_cidr']?.toString() == '[203.0.113.0/24]' && row['action'] == 'reject'), isTrue);
    expect(rows.any((row) => row['ip_cidr']?.toString() == '[198.51.100.10/32]' && row['outbound'] == 'proxy'), isTrue);
    expect(rows.any((row) => '${row['ip_cidr']}'.contains('/128')), isTrue);
    expect(rows.any((row) => row['port_range']?.toString() == '[1000:2000]'), isTrue);
    expect(rows.any((row) => row['network']?.toString() == '[tcp]'), isTrue);
    expect(rows.any((row) => row['network']?.toString() == '[udp]' && row['outbound'] == 'direct'), isTrue);
    final dns = ((selected['dns'] as Map)['rules'] as List).cast<Map>();
    expect(dns.any((row) => row['domain']?.toString() == '[early.example.com]' && row['server'] == 'dns-local'), isTrue);
    expect(dns.any((row) => row['domain']?.toString() == '[late.example.com]' && row['server'] == 'dns-remote'), isTrue);
    expect(dns.any((row) => row.containsKey('ip_cidr')), isFalse);

    final whole = configOf(AppSettings(routeMode: RouteMode.all, ruDirect: true, rules: user));
    expect((whole['route'] as Map)['final'], 'proxy');
    expect((whole['route'] as Map).containsKey('rule_set'), isFalse);
    expect(rulesOf(whole).any((row) => row.containsKey('domain')), isFalse);

    final blocked = configOf(AppSettings(routeMode: RouteMode.custom, customDefault: RouteAction.block));
    expect(rulesOf(blocked).last['action'], 'reject');
    expect((blocked['route'] as Map)['final'], 'proxy');
    expect(((blocked['dns'] as Map)['rules'] as List).last['action'], 'reject');

    final excluded = configOf(AppSettings(routeMode: RouteMode.exclusions, rules: [rule(action: RouteAction.vpn)]));
    expect((excluded['route'] as Map)['final'], 'proxy');
    expect(rulesOf(excluded).any((row) => row['outbound'] == 'proxy' && row.containsKey('domain')), isTrue);
  });

  test('platform rules and a missing database do not become direct', () {
    const windowsPath = r'C:\Program Files\Игра\Game.exe';
    final windows = configOf(
      AppSettings(routeMode: RouteMode.exclusions, rules: [rule(condition: RouteCondition.windowsProcess, values: [windowsPath], action: RouteAction.direct)]),
      generator: const ConfigGenerator(windows: true),
    );
    final process = rulesOf(windows).singleWhere((row) => row.containsKey('process_path_regex'));
    expect((process['process_path_regex'] as List).single, contains('Program Files'));
    expect((process['process_path_regex'] as List).single, contains('Игра'));
    expect((windows['route'] as Map)['find_process'], isTrue);

    expect(
      () => configOf(
        AppSettings(mode: ConnectionMode.systemProxy, routeMode: RouteMode.exclusions, rules: [rule(condition: RouteCondition.windowsProcess, values: [windowsPath])]),
        generator: const ConfigGenerator(windows: true),
      ),
      throwsA(isA<ConfigException>().having((error) => error.message, 'message', contains('не заменено'))),
    );

    final linux = configOf(
      AppSettings(routeMode: RouteMode.custom, rules: [rule(condition: RouteCondition.linuxProcess, values: const ['/usr/bin/firefox'], action: RouteAction.block)]),
      generator: const ConfigGenerator(linux: true),
    );
    expect(rulesOf(linux).any((row) => row['process_path']?.toString() == '[/usr/bin/firefox]' && row['action'] == 'reject'), isTrue);
    expect((linux['route'] as Map)['find_process'], isTrue);
    expect(
      () => configOf(
        AppSettings(mode: ConnectionMode.systemProxy, routeMode: RouteMode.custom, rules: [rule(condition: RouteCondition.linuxProcess, values: const ['/usr/bin/firefox'])]),
        generator: const ConfigGenerator(linux: true),
      ),
      throwsA(isA<ConfigException>()),
    );

    final android = configOf(
      AppSettings(routeMode: RouteMode.exclusions, rules: [rule(condition: RouteCondition.androidPackage, values: const ['com.example.browser'], action: RouteAction.direct)]),
      generator: const ConfigGenerator(android: true),
    );
    expect((android['inbounds'] as List).single['exclude_package'], ['com.example.browser']);
    expect(jsonEncode(android['route']), isNot(contains('package_name')));
    expect(
      () => configOf(
        AppSettings(routeMode: RouteMode.exclusions, rules: [rule(condition: RouteCondition.androidPackage, values: const ['com.example.browser'], action: RouteAction.block)]),
        generator: const ConfigGenerator(android: true),
      ),
      throwsA(isA<ConfigException>()),
    );
    expect(
      () => const ConfigGenerator(android: true).generate(
        profile,
        AppSettings(
          routeMode: RouteMode.exclusions,
          androidSplit: AndroidSplit.onlySelected,
          androidPackages: const ['com.example.keep'],
          rules: [rule(condition: RouteCondition.androidPackage, values: const ['com.example.browser'], action: RouteAction.direct)],
        ),
      ),
      throwsA(isA<ConfigException>()),
    );
    expect(
      () => configOf(AppSettings(routeMode: RouteMode.exclusions, ruDirect: true), local: true),
      throwsA(isA<ConfigException>().having((error) => error.message, 'message', contains('напрямую'))),
    );
  });

  test('IPv6 off, DNS and cascade stay in place across servers', () {
    final android = const ConfigGenerator(android: true).generate(profile, const AppSettings(routeMode: RouteMode.all));
    final inbound = (android['inbounds'] as List).single as Map;
    expect(inbound['address'], contains('fdfe:dcba:9876::1/126'));
    expect(rulesOf(android).any((row) => row['ip_version'] == 6 && row['action'] == 'reject'), isTrue);
    expect((android['dns'] as Map)['strategy'], 'ipv4_only');

    final exit = other.copyWith(detourId: profile.id);
    final first = gen.generate(profile, AppSettings(routeMode: RouteMode.exclusions, rules: [rule()]), all: [profile, exit]);
    final second = gen.generate(exit, AppSettings(routeMode: RouteMode.exclusions, rules: [rule()]), all: [profile, exit]);
    expect(second['route'], first['route']);
    expect(second['dns'], first['dns']);
    expect((second['outbounds'] as List).first['detour'], 'hop-1');
  });

  test('a missing rule-set does not start the core or walk to another server', () async {
    final core = FakeCoreService(delay: Duration.zero);
    var calls = 0;
    final state = AppState(
      core: core,
      store: ProfileStore(secrets: MemorySecretStore()),
      hasInternet: () async => true,
      systemProxy: NoopSystemProxy(),
      prepareRuleSets: (settings, {required bool force}) async {
        calls++;
        throw RuleSetUnavailable('Список «geosite-ru» не скачан. Маршрут не заменён на «напрямую», подключение не запущено.');
      },
    );
    addTearDown(state.dispose);
    await state.init();
    await state.importText('hy2://pw@a.example.com:443#A\nhy2://pw@b.example.com:443#B');
    for (final item in state.profiles) {
      await state.updateProfile(item.id, favorite: true);
    }
    await state.updateSettings((current) => current.copyWith(routeMode: RouteMode.exclusions, ruDirect: true, smartMode: SmartConnectMode.favorites));
    await state.connect();
    expect(calls, 1);
    expect(core.lastConfig, isNull);
    expect(state.status, CoreStatus.stopped);
  });

  test('changing the route leaves the running tunnel until the user reconnects', () async {
    final core = FakeCoreService(delay: Duration.zero);
    final state = AppState(
      core: core,
      store: ProfileStore(secrets: MemorySecretStore()),
      systemProxy: NoopSystemProxy(),
    );
    addTearDown(state.dispose);
    await state.init();
    await state.importText('hy2://pw@a.example.com:443#A');
    await state.connect();
    final started = core.lastConfig;
    expect(started, isNotNull);
    await state.updateSettings((current) => current.copyWith(routeMode: RouteMode.selected));
    expect(core.lastConfig, started);
    expect(state.status, CoreStatus.running);
    expect(state.reconnectNeeded, isTrue);
    expect(state.reconnectNote, contains('переподключения'));
  });

  test('rule-set store keeps the last good file and rejects a bad download', () async {
    final root = await Directory.systemTemp.createTemp('yotavpn-rules');
    addTearDown(() => root.delete(recursive: true));
    final clock = DateTime.utc(2026, 12, 19, 12);
    var payload = srs([1, 2, 3, 4]);
    var fetches = 0;
    Future<List<int>> fetch(Uri url) async {
      fetches++;
      if (url.host == 'down') throw const SocketException('offline');
      if (url.host == 'big') return List<int>.filled(ruleSetMaxBytes + 1, 1);
      if (url.host == 'bad') return [1, 2, 3, 4, 5, 6];
      return payload;
    }

    final store = RuleSetStore(directory: root.path, fetch: fetch, now: () => clock);
    final settings = AppSettings(
      routeMode: RouteMode.exclusions,
      categories: const [CategoryChoice(id: 'youtube', enabled: true, action: RouteAction.vpn)],
    );
    final ready = await store.prepare(settings, force: true);
    expect(fetches, 1);
    expect(File(ready.files['geosite-youtube']!).readAsBytesSync(), payload);
    expect(ready.updatedAt['geosite-youtube'], isNotNull);
    await store.prepare(settings, force: false);
    expect(fetches, 1);

    payload = srs([9, 9, 9, 9]);
    final forced = await store.prepare(settings, force: true);
    expect(fetches, 2);
    expect(File(forced.files['geosite-youtube']!).readAsBytesSync(), payload);

    final broken = RuleSetStore(
      directory: root.path,
      fetch: (url) async => url.host == 'raw.githubusercontent.com' ? [1, 2, 3, 4, 5, 6] : payload,
      now: () => clock.add(const Duration(days: 2)),
    );
    final kept = await broken.prepare(settings, force: true);
    expect(kept.warnings, isNotEmpty);
    expect(File(kept.files['geosite-youtube']!).readAsBytesSync(), payload);

    final backup = File('${kept.files['geosite-youtube']!}.bak');
    final backupBytes = backup.readAsBytesSync();
    await File(kept.files['geosite-youtube']!).writeAsBytes([1, 2, 3]);
    final healed = await broken.prepare(settings, force: false);
    expect(File(healed.files['geosite-youtube']!).readAsBytesSync(), backupBytes);
    await File(healed.files['geosite-youtube']!).writeAsBytes([1, 2, 3]);
    final restoredBackup = File('${healed.files['geosite-youtube']!}.bak');
    if (await restoredBackup.exists()) await restoredBackup.writeAsBytes([1, 2, 3]);
    await expectLater(broken.prepare(settings, force: false), throwsA(isA<RuleSetUnavailable>()));
    expect(srsBytesOk(List<int>.filled(ruleSetMaxBytes + 1, 7)), isFalse);
  });

  test('generated configs are written for yotacheck', () async {
    final dir = Directory('${Directory.systemTemp.path}${Platform.pathSeparator}yotavpn-stage4-check');
    if (await dir.exists()) await dir.delete(recursive: true);
    await dir.create();
    final samples = {
      'all.json': configOf(const AppSettings(routeMode: RouteMode.all)),
      'selected.json': configOf(AppSettings(routeMode: RouteMode.selected, rules: [rule()])),
      'exclusions.json': configOf(AppSettings(routeMode: RouteMode.exclusions, ruDirect: true, rules: [rule(action: RouteAction.direct, values: const ['direct.example.com'])])),
      'custom-block.json': configOf(AppSettings(routeMode: RouteMode.custom, customDefault: RouteAction.block, rules: [rule(condition: RouteCondition.tcp, values: const [])])),
      'legacy-ru.json': gen.generate(profile, const AppSettings(ruDirect: true)),
    };
    for (final entry in samples.entries) {
      await File('${dir.path}${Platform.pathSeparator}${entry.key}').writeAsString(const JsonEncoder.withIndent('  ').convert(entry.value));
    }
    expect(samples, hasLength(5));
  });
}

List<int> srs(List<int> payload) => [0x53, 0x52, 0x53, 5, ...zlib.encode(payload)];
