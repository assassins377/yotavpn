import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:yotavpn/config/app_settings.dart';
import 'package:yotavpn/config/config_generator.dart';
import 'package:yotavpn/config/route_rule.dart';
import 'package:yotavpn/core/core_service.dart';
import 'package:yotavpn/core/fake_core_service.dart';
import 'package:yotavpn/main.dart';
import 'package:yotavpn/platform/app_http_client.dart';
import 'package:yotavpn/platform/linux_dns_check.dart';
import 'package:yotavpn/platform/system_proxy.dart';
import 'package:yotavpn/profiles/link_parser.dart';
import 'package:yotavpn/profiles/profile_store.dart';
import 'package:yotavpn/profiles/secret_store.dart';
import 'package:yotavpn/ui/app_state.dart';

import 'settings_finder.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUp(() => SharedPreferences.setMockInitialValues({}));

  final profile = parseLink('hy2://pw@a.example.com:443#A');
  var counter = 0;
  RouteRule rule(
    RouteCondition condition, {
    List<String> values = const [],
    RouteAction action = RouteAction.vpn,
    bool enabled = true,
  }) {
    counter++;
    return RouteRule(
      id: counter.toRadixString(16).padLeft(16, '0'),
      name: 'Правило $counter',
      enabled: enabled,
      condition: condition,
      values: values,
      action: action,
      priority: counter,
    );
  }

  Map<String, dynamic> configOf(AppSettings settings, {bool windows = false, bool linux = false}) =>
      ConfigGenerator(windows: windows, linux: linux).generate(
        profile,
        settings,
        localRuleSets: true,
        ruleSetFiles: const {
          'geosite-ru': '/tmp/geosite-ru.srs',
          'geoip-ru': '/tmp/geoip-ru.srs',
          'geosite-youtube': '/tmp/geosite-youtube.srs',
        },
      );

  String dnsFinal(AppSettings settings) => (configOf(settings)['dns'] as Map)['final'] as String;
  List<Map<String, dynamic>> routeRules(Map<String, dynamic> config) =>
      ((config['route'] as Map)['rules'] as List).cast<Map<String, dynamic>>();

  group('H1 dns.final in split routing', () {
    final cases = <({String name, AppSettings settings, String dnsFinal})>[
      (name: 'legacy', settings: const AppSettings(), dnsFinal: 'dns-remote'),
      (name: 'legacy ru direct', settings: const AppSettings(ruDirect: true), dnsFinal: 'dns-remote'),
      (name: 'all', settings: const AppSettings(routeMode: RouteMode.all), dnsFinal: 'dns-remote'),
      (
        name: 'exclusions',
        settings: AppSettings(
          routeMode: RouteMode.exclusions,
          rules: [
            rule(RouteCondition.domainSuffix, values: ['example.org'], action: RouteAction.direct),
          ],
        ),
        dnsFinal: 'dns-remote',
      ),
      (
        name: 'selected without rules',
        settings: const AppSettings(routeMode: RouteMode.selected),
        dnsFinal: 'dns-local',
      ),
      (
        name: 'selected domain through VPN',
        settings: AppSettings(
          routeMode: RouteMode.selected,
          rules: [
            rule(RouteCondition.domain, values: ['vpn.example.com']),
          ],
        ),
        dnsFinal: 'dns-remote',
      ),
      (
        name: 'selected only direct and block rules',
        settings: AppSettings(
          routeMode: RouteMode.selected,
          rules: [
            rule(RouteCondition.domain, values: ['a.example.com'], action: RouteAction.direct),
            rule(RouteCondition.cidr, values: ['203.0.113.0/24'], action: RouteAction.block),
          ],
        ),
        dnsFinal: 'dns-local',
      ),
      (
        name: 'selected disabled VPN rule',
        settings: AppSettings(
          routeMode: RouteMode.selected,
          rules: [
            rule(RouteCondition.ipv4, values: ['198.51.100.7'], enabled: false),
          ],
        ),
        dnsFinal: 'dns-local',
      ),
      (
        name: 'selected IPv4 through VPN',
        settings: AppSettings(
          routeMode: RouteMode.selected,
          rules: [
            rule(RouteCondition.ipv4, values: ['198.51.100.7']),
          ],
        ),
        dnsFinal: 'dns-remote',
      ),
      (
        name: 'selected IPv6 through VPN',
        settings: AppSettings(
          routeMode: RouteMode.selected,
          rules: [
            rule(RouteCondition.ipv6, values: ['2001:db8::7']),
          ],
        ),
        dnsFinal: 'dns-remote',
      ),
      (
        name: 'selected CIDR through VPN',
        settings: AppSettings(
          routeMode: RouteMode.selected,
          rules: [
            rule(RouteCondition.cidr, values: ['203.0.113.0/24']),
          ],
        ),
        dnsFinal: 'dns-remote',
      ),
      (
        name: 'selected port range through VPN',
        settings: AppSettings(
          routeMode: RouteMode.selected,
          rules: [
            rule(RouteCondition.portRange, values: ['8000:8100']),
          ],
        ),
        dnsFinal: 'dns-remote',
      ),
      (
        name: 'selected TCP through VPN',
        settings: AppSettings(routeMode: RouteMode.selected, rules: [rule(RouteCondition.tcp)]),
        dnsFinal: 'dns-remote',
      ),
      (
        name: 'selected UDP through VPN',
        settings: AppSettings(routeMode: RouteMode.selected, rules: [rule(RouteCondition.udp)]),
        dnsFinal: 'dns-remote',
      ),
      (
        name: 'selected category through VPN',
        settings: const AppSettings(
          routeMode: RouteMode.selected,
          categories: [CategoryChoice(id: 'youtube', enabled: true, action: RouteAction.vpn)],
        ),
        dnsFinal: 'dns-remote',
      ),
      (
        name: 'selected disabled category through VPN',
        settings: const AppSettings(
          routeMode: RouteMode.selected,
          categories: [CategoryChoice(id: 'youtube', enabled: false, action: RouteAction.vpn)],
        ),
        dnsFinal: 'dns-local',
      ),
      (
        name: 'selected category direct',
        settings: const AppSettings(
          routeMode: RouteMode.selected,
          categories: [CategoryChoice(id: 'youtube', enabled: true, action: RouteAction.direct)],
        ),
        dnsFinal: 'dns-local',
      ),
      (
        name: 'selected ru direct only',
        settings: const AppSettings(routeMode: RouteMode.selected, ruDirect: true),
        dnsFinal: 'dns-local',
      ),
      (name: 'custom proxy default', settings: const AppSettings(routeMode: RouteMode.custom), dnsFinal: 'dns-remote'),
      (
        name: 'custom block default',
        settings: const AppSettings(routeMode: RouteMode.custom, customDefault: RouteAction.block),
        dnsFinal: 'dns-remote',
      ),
      (
        name: 'custom direct default without VPN rules',
        settings: AppSettings(
          routeMode: RouteMode.custom,
          customDefault: RouteAction.direct,
          rules: [
            rule(RouteCondition.domain, values: ['a.example.com'], action: RouteAction.block),
          ],
        ),
        dnsFinal: 'dns-local',
      ),
      (
        name: 'custom direct default with CIDR through VPN',
        settings: AppSettings(
          routeMode: RouteMode.custom,
          customDefault: RouteAction.direct,
          rules: [
            rule(RouteCondition.cidr, values: ['203.0.113.0/24']),
          ],
        ),
        dnsFinal: 'dns-remote',
      ),
      (
        name: 'custom direct default with port through VPN',
        settings: AppSettings(
          routeMode: RouteMode.custom,
          customDefault: RouteAction.direct,
          rules: [
            rule(RouteCondition.portRange, values: ['443']),
          ],
        ),
        dnsFinal: 'dns-remote',
      ),
    ];

    for (final c in cases) {
      test(c.name, () {
        expect(dnsFinal(c.settings), c.dnsFinal);
      });
    }

    test('Windows and Linux program rules through VPN keep remote DNS', () {
      final windows = AppSettings(
        routeMode: RouteMode.selected,
        rules: [
          rule(RouteCondition.windowsProcess, values: [r'C:\Program Files\App\app.exe']),
        ],
      );
      expect((configOf(windows, windows: true)['dns'] as Map)['final'], 'dns-remote');
      final linux = AppSettings(
        routeMode: RouteMode.custom,
        customDefault: RouteAction.direct,
        rules: [
          rule(RouteCondition.linuxProcess, values: ['/usr/bin/app']),
        ],
      );
      expect((configOf(linux, linux: true)['dns'] as Map)['final'], 'dns-remote');
    });

    test('route.final is unchanged by the DNS decision', () {
      final selected = configOf(
        AppSettings(
          routeMode: RouteMode.selected,
          rules: [
            rule(RouteCondition.cidr, values: ['203.0.113.0/24']),
          ],
        ),
      );
      expect((selected['route'] as Map)['final'], 'direct');
      expect((selected['dns'] as Map)['final'], 'dns-remote');
    });
  });

  group('H2 encrypted DNS block', () {
    bool hasDot(Map<String, dynamic> config) =>
        routeRules(config).any((r) => r['action'] == 'reject' && '${r['port']}' == '[853]');
    Map<String, dynamic>? doh(Map<String, dynamic> config) =>
        routeRules(config)
            .where((r) => r['action'] == 'reject' && r.containsKey('ip_cidr') && '${r['port']}' == '[443]')
            .firstOrNull;

    test('off by default and absent from configs', () {
      expect(const AppSettings().blockEncryptedDns, isFalse);
      for (final mode in RouteMode.values) {
        final config = configOf(AppSettings(routeMode: mode));
        expect(hasDot(config), isFalse, reason: mode.name);
        expect(doh(config), isNull, reason: mode.name);
      }
    });

    test('enabled adds DoT and public DoH rejects in every mode, before user rules', () {
      for (final mode in RouteMode.values) {
        final config = configOf(
          AppSettings(
            routeMode: mode,
            blockEncryptedDns: true,
            rules: [
              rule(RouteCondition.domain, values: ['vpn.example.com']),
            ],
          ),
        );
        final rules = routeRules(config);
        expect(hasDot(config), isTrue, reason: mode.name);
        final block = doh(config);
        expect(block, isNotNull, reason: mode.name);
        final cidrs = (block!['ip_cidr'] as List).cast<String>();
        expect(
          cidrs,
          containsAll([
            '1.1.1.1/32',
            '8.8.8.8/32',
            '9.9.9.9/32',
            '2606:4700:4700::1111/128',
            '2001:4860:4860::8888/128',
            '2620:fe::fe/128',
          ]),
        );
        expect(cidrs, hasLength(12));
        final dotIndex = rules.indexWhere((r) => '${r['port']}' == '[853]');
        final userIndex = rules.indexWhere((r) => r['domain'] != null);
        if (userIndex >= 0 && mode.usesUserRules) expect(dotIndex, lessThan(userIndex));
        expect(rules.indexWhere((r) => r['action'] == 'hijack-dns'), lessThan(dotIndex));
        final servers = ((config['dns'] as Map)['servers'] as List).cast<Map>();
        expect(servers.firstWhere((s) => s['tag'] == 'dns-remote')['detour'], 'proxy');
      }
    });

    test('encrypted DNS rejects precede direct exceptions on Windows and Android', () {
      for (final generator in const [ConfigGenerator(windows: true), ConfigGenerator(android: true)]) {
        for (final mode in RouteMode.values) {
          final config = generator.generate(
            profile,
            AppSettings(
              mode: ConnectionMode.tun,
              routeMode: mode,
              blockEncryptedDns: true,
              directAppPaths: [r'C:\Apps\Browser.exe'],
            ),
          );
          final rules = routeRules(config);
          final direct = rules.indexWhere((r) => r['outbound'] == 'direct');
          for (final reject in [
            rules.indexWhere((r) => '${r['port']}' == '[853]'),
            rules.indexWhere((r) => r['domain'] is List && (r['domain'] as List).contains('dns.google')),
            rules.indexWhere(
              (r) => r['ip_cidr'] is List && (r['ip_cidr'] as List).contains('2001:4860:4860::8888/128'),
            ),
          ]) {
            expect(reject, inInclusiveRange(3, direct - 1));
            expect(rules[reject]['action'], 'reject');
          }
          if (generator.android) {
            expect(rules[3], {'ip_version': 6, 'action': 'reject'});
            expect((config['inbounds'] as List).single['address'], contains('fdfe:dcba:9876::1/126'));
          }
        }
      }
    });

    test('settings round trip and connection comparison', () {
      const s = AppSettings(blockEncryptedDns: true);
      expect(s.toJson()['blockEncryptedDns'], isTrue);
      expect(AppSettings.fromJson(s.toJson()).blockEncryptedDns, isTrue);
      expect(AppSettings.fromJson(const AppSettings().toJson()).blockEncryptedDns, isFalse);
      expect(const AppSettings().toJson().containsKey('blockEncryptedDns'), isFalse);
      expect(const AppSettings().sameConnectionAs(s), isFalse);
      expect(s.copyWith(blockQuic: true).blockEncryptedDns, isTrue);
      expect(s.normalizedFor(android: true).blockEncryptedDns, isTrue);
    });

    testWidgets('settings switch saves the option', (tester) async {
      final state = AppState(
        store: ProfileStore(secrets: MemorySecretStore()),
        core: FakeCoreService(),
        systemProxy: NoopSystemProxy(),
      );
      await state.load();
      await tester.pumpWidget(YotaApp(state: state));
      await tester.tap(find.byKey(const Key('nav-settings')));
      await tester.pumpAndSettle();
      final toggle = find.byKey(const Key('block-encrypted-dns-switch'));
      await tester.scrollUntilVisible(toggle.hitTestable(), 250, scrollable: settingsScroll);
      expect(tester.widget<SwitchListTile>(toggle).value, isFalse);
      await tester.tap(toggle);
      await tester.pumpAndSettle();
      expect(state.settings.blockEncryptedDns, isTrue);
      await tester.pumpWidget(const SizedBox());
      state.dispose();
    });
  });

  group('H3 Linux resolvectl check', () {
    const routed = '''
Global
       Protocols: -LLMNR -mDNS -DNSOverTLS DNSSEC=no/unsupported
resolv.conf mode: stub

Link 2 (enp1s0)
    Current Scopes: DNS
         Protocols: +DefaultRoute
Current DNS Server: 192.0.2.1
       DNS Servers: 192.0.2.1
        DNS Domain: lan

Link 7 (yotavpn0)
    Current Scopes: DNS
         Protocols: +DefaultRoute
Current DNS Server: 172.19.0.2
       DNS Servers: 172.19.0.2
        DNS Domain: ~.
''';
    const notRouted = '''
Global
       Protocols: -LLMNR -mDNS

Link 2 (enp1s0)
       DNS Servers: 192.0.2.1
        DNS Domain: ~.

Link 7 (yotavpn0)
       DNS Servers: 172.19.0.2
''';
    test('only YotaVPN with the expected DNS and an unambiguous default passes', () async {
      Future<LinuxDnsCheckStatus> status(String value) async =>
          (await checkLinuxTunDns(runner: () async => ResolvectlOutput(exitCode: 0, stdout: value))).status;
      expect(await status(routed.replaceAll('yotavpn0', 'tun0')), LinuxDnsCheckStatus.tunDomainMissing);
      expect(await status(routed.replaceAll('yotavpn0', 'yota0')), LinuxDnsCheckStatus.tunDomainMissing);
      expect(await status(routed.replaceAll('172.19.0.2', '192.0.2.1')), LinuxDnsCheckStatus.unexpectedDns);
      expect(await status('Link 9 (yotavpn0)\n DNS Domains: ~.'), LinuxDnsCheckStatus.unexpectedDns);
      expect(await status(routed.replaceAll('lan', 'lan ~.')), LinuxDnsCheckStatus.competingDomain);
      expect(
        await status(routed.replaceFirst('Global', 'Global\n DNS Domain: ~.')),
        LinuxDnsCheckStatus.competingDomain,
      );
      expect(await status(routed.replaceAll('172.19.0.2', '172.19.0.2 fdfe:dcba:9876::2')), LinuxDnsCheckStatus.ok);
    });

    test('all branches', () async {
      Future<LinuxDnsCheckResult> check(ResolvectlOutput out) => checkLinuxTunDns(runner: () async => out);
      expect((await check(const ResolvectlOutput(exitCode: 0, stdout: routed))).status, LinuxDnsCheckStatus.ok);
      expect((await check(const ResolvectlOutput(exitCode: 0, stdout: routed))).warning, isNull);
      final missing = await check(const ResolvectlOutput.missing());
      expect(missing.status, LinuxDnsCheckStatus.resolvectlMissing);
      expect(missing.warning, contains('resolvectl'));
      expect(missing.warning, contains('VPN продолжает работать'));
      final failed = await check(const ResolvectlOutput(exitCode: 1, stderr: 'Failed'));
      expect(failed.status, LinuxDnsCheckStatus.resolvectlFailed);
      expect(failed.warning, isNotNull);
      final domain = await check(const ResolvectlOutput(exitCode: 0, stdout: notRouted));
      expect(domain.status, LinuxDnsCheckStatus.tunDomainMissing);
      expect(domain.warning, contains('~.'));
      final thrown = await checkLinuxTunDns(runner: () async => throw StateError('boom'));
      expect(thrown.status, LinuxDnsCheckStatus.resolvectlFailed);
    });

    test('real runner never throws', () async {
      final output = await runResolvectlStatus();
      expect(output.exitCode, anyOf(isNull, isA<int>()));
    });
  });

  group('M3 app HTTP through local proxy', () {
    test('directive', () {
      expect(appHttpProxyDirective(null), 'DIRECT');
      expect(appHttpProxyDirective(2080), 'PROXY 127.0.0.1:2080');
    });

    test('three connection states', () async {
      Future<AppState> make(ConnectionMode mode) async {
        final state = AppState(
          store: ProfileStore(secrets: MemorySecretStore()),
          core: FakeCoreService(),
          systemProxy: NoopSystemProxy(),
          isAndroid: false,
        );
        await state.load();
        await state.importText('hy2://pw@a.example.com:443#A');
        await state.updateSettings((s) => s.copyWith(mode: mode));
        return state;
      }

      final proxy = await make(ConnectionMode.systemProxy);
      expect(activeAppLocalProxyPort(), isNull, reason: 'disconnected');
      await proxy.toggle();
      await Future<void>.delayed(const Duration(milliseconds: 100));
      expect(proxy.status, CoreStatus.running);
      expect(activeAppLocalProxyPort(), proxy.settings.proxyPort, reason: 'connected system proxy');
      await proxy.toggle();
      await Future<void>.delayed(const Duration(milliseconds: 100));
      expect(activeAppLocalProxyPort(), isNull, reason: 'disconnected again');
      proxy.dispose();

      final tun = await make(ConnectionMode.tun);
      await tun.toggle();
      await Future<void>.delayed(const Duration(milliseconds: 100));
      expect(tun.status, CoreStatus.running);
      expect(activeAppLocalProxyPort(), isNull, reason: 'connected TUN');
      await tun.toggle();
      tun.dispose();
    });
  });

  group('H3 controller warning after Linux TUN start', () {
    const routed = 'Link 7 (yotavpn0)\n DNS Servers: 172.19.0.2\n        DNS Domain: ~.\n';
    const notRouted = 'Link 2 (enp1s0)\n        DNS Domain: ~.\n';

    Future<AppState> connectLinux(
      ResolvectlRunner runner, {
      ConnectionMode mode = ConnectionMode.tun,
      bool check = true,
    }) async {
      final state = AppState(
        store: ProfileStore(secrets: MemorySecretStore()),
        core: FakeCoreService(delay: const Duration(milliseconds: 10)),
        systemProxy: NoopSystemProxy(),
        isAndroid: false,
        resolvectlRunner: check ? runner : null,
      );
      await state.load();
      await state.importText('hy2://pw@a.example.com:443#A');
      await state.updateSettings((s) => s.copyWith(mode: mode));
      await state.toggle();
      await Future<void>.delayed(const Duration(milliseconds: 200));
      return state;
    }

    test('missing resolvectl warns, logs and keeps the VPN running', () async {
      final state = await connectLinux(() async => const ResolvectlOutput.missing());
      expect(state.status, CoreStatus.running);
      expect(state.linuxDnsWarning, contains('resolvectl'));
      expect(state.logs.any((line) => line.level == 'warn' && line.message.contains('resolvectl')), isTrue);
      await state.toggle();
      await Future<void>.delayed(const Duration(milliseconds: 100));
      expect(state.linuxDnsWarning, isNull, reason: 'cleared after disconnect');
      state.dispose();
    });

    test('~. on TUN link gives no warning', () async {
      final state = await connectLinux(() async => const ResolvectlOutput(exitCode: 0, stdout: routed));
      expect(state.status, CoreStatus.running);
      expect(state.linuxDnsWarning, isNull);
      state.dispose();
    });

    test('~. missing on TUN link warns', () async {
      final state = await connectLinux(() async => const ResolvectlOutput(exitCode: 0, stdout: notRouted));
      expect(state.status, CoreStatus.running);
      expect(state.linuxDnsWarning, contains('~.'));
      state.dispose();
    });

    test('a network change replaces the DNS verdict and ignores late replies', () async {
      final old = Completer<ResolvectlOutput>();
      var attempts = 0;
      final state = await connectLinux(() async {
        attempts++;
        if (attempts == 2) return old.future;
        return ResolvectlOutput(exitCode: 0, stdout: attempts == 1 ? notRouted : routed);
      });
      addTearDown(state.dispose);
      expect(state.linuxDnsWarning, isNotNull);
      await state.networkChanged();
      await state.networkChanged();
      await Future<void>.delayed(Duration.zero);
      expect(attempts, 3);
      expect(state.linuxDnsWarning, isNull);
      old.complete(const ResolvectlOutput.missing());
      await Future<void>.delayed(Duration.zero);
      expect(state.linuxDnsWarning, isNull);
      expect(state.status, CoreStatus.running);
    });

    test('non-zero exit warns', () async {
      final state = await connectLinux(() async => const ResolvectlOutput(exitCode: 1));
      expect(state.linuxDnsWarning, contains('ошибкой'));
      state.dispose();
    });

    test('system proxy mode and disabled check skip resolvectl', () async {
      var calls = 0;
      Future<ResolvectlOutput> runner() async {
        calls++;
        return const ResolvectlOutput.missing();
      }

      final proxy = await connectLinux(runner, mode: ConnectionMode.systemProxy);
      expect(proxy.linuxDnsWarning, isNull);
      proxy.dispose();
      final off = await connectLinux(runner, check: false);
      expect(off.linuxDnsWarning, isNull);
      off.dispose();
      expect(calls, 0);
    });
  });
}
