import 'dart:convert';

import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:yotavpn/core/fake_core_service.dart';
import 'package:yotavpn/main.dart';
import 'package:yotavpn/platform/system_proxy.dart';
import 'package:yotavpn/profiles/profile_store.dart';
import 'package:yotavpn/profiles/secret_store.dart';
import 'package:yotavpn/ui/app_state.dart';
import 'package:yotavpn/config/app_settings.dart';
import 'package:yotavpn/config/config_generator.dart';
import 'package:yotavpn/profiles/link_parser.dart';
import 'package:yotavpn/profiles/profile.dart';

import 'settings_finder.dart';

Map<String, dynamic> tun(Map<String, dynamic> c) => (c['inbounds'] as List).first as Map<String, dynamic>;
List<Map> rules(Map<String, dynamic> c) => ((c['route'] as Map)['rules'] as List).cast<Map>();
Map ob(Map<String, dynamic> c) => (c['outbounds'] as List).first as Map;

void main() {
  final hy2 = parseLink('hy2://pw@hy.example.com:443?sni=hy.example.com#H');
  const android = ConfigGenerator(android: true);
  const desktop = ConfigGenerator();

  group('IPv6', () {
    test('default keeps IPv4 DNS; Android still captures IPv6 and drops it', () {
      const s = AppSettings();
      expect(s.enableIpv6, isFalse);
      final c = android.generate(hy2, s);
      expect(tun(c)['address'], ['172.19.0.1/30', 'fdfe:dcba:9876::1/126']);
      expect(c['dns']['strategy'], 'ipv4_only');
      final routeRules = rules(c);
      final drop = routeRules.indexWhere((rule) => rule['ip_version'] == 6);
      final hijack = routeRules.lastIndexWhere((rule) => rule['action'] == 'hijack-dns');
      final private = routeRules.indexWhere((rule) => rule['ip_is_private'] == true);
      expect(routeRules[drop], {'ip_version': 6, 'action': 'reject'});
      expect(hijack, lessThan(drop));
      expect(drop, lessThan(private));
      final desk = desktop.generate(hy2, s);
      expect(tun(desk)['address'], ['172.19.0.1/30']);
      expect(rules(desk).any((rule) => rule['ip_version'] == 6), isFalse);
    });
    test('enabled: dual-stack TUN, no dns strategy, IPv6 is not rejected', () {
      final c = android.generate(hy2, const AppSettings(enableIpv6: true));
      expect(tun(c)['address'], ['172.19.0.1/30', 'fdfe:dcba:9876::1/126']);
      expect((c['dns'] as Map).containsKey('strategy'), isFalse);
      expect(rules(c).any((rule) => rule['ip_version'] == 6), isFalse);
    });
  });

  group('MTU', () {
    test('1500 on Android, 9000 on desktop', () {
      expect(tun(android.generate(hy2, const AppSettings()))['mtu'], 1500);
      expect(tun(desktop.generate(hy2, const AppSettings()))['mtu'], 9000);
    });
  });

  group('block QUIC', () {
    test('off by default', () {
      expect(const AppSettings().blockQuic, isFalse);
      expect(rules(android.generate(hy2, const AppSettings())).any((r) => r['protocol'] == 'quic'), isFalse);
    });
    test('adds reject rule after sniff, hijack-dns and private-direct', () {
      final r = rules(android.generate(hy2, const AppSettings(blockQuic: true)));
      final quic = r.indexWhere((e) => e['protocol'] == 'quic' && e['action'] == 'reject');
      expect(quic, greaterThan(r.indexWhere((e) => e['action'] == 'sniff')));
      expect(quic, greaterThan(r.indexWhere((e) => e['action'] == 'hijack-dns')));
      expect(quic, greaterThan(r.indexWhere((e) => e['ip_is_private'] == true)));
    });
  });

  group('Hysteria2 bandwidth', () {
    test('parseMbps', () {
      expect(parseMbps('50'), 50);
      expect(parseMbps('50mbps'), 50);
      expect(parseMbps('50 Mbps'), 50);
      expect(parseMbps('100M'), 100);
      expect(parseMbps('1gbps'), 1000);
      expect(parseMbps('12.6'), 13);
      for (final bad in ['', '0', 'abc', '-5', '10kbps', '5 x']) {
        expect(parseMbps(bad), isNull, reason: bad);
      }
    });
    test('parsed from hy2:// and hysteria2:// (upmbps/downmbps and up/down)', () {
      final a = parseLink('hy2://pw@h.example.com:443?upmbps=30&downmbps=100#a');
      expect([a.upMbps, a.downMbps], [30, 100]);
      final b = parseLink('hysteria2://pw@h.example.com:443?up=20mbps&down=80%20Mbps#b');
      expect([b.upMbps, b.downMbps], [20, 80]);
      final c = parseLink('hy2://pw@h.example.com:443#c');
      expect([c.upMbps, c.downMbps], [null, null]);
      final d = parseLink('hy2://pw@h.example.com:443?upmbps=zzz&downmbps=0#d');
      expect([d.upMbps, d.downMbps], [null, null]);
    });
    test('JSON round trip keeps values; absent stays absent', () {
      final a = parseLink('hy2://pw@h.example.com:443?upmbps=30&downmbps=100#a');
      final back = Profile.fromJson(jsonDecode(jsonEncode(a.toJson())) as Map<String, dynamic>);
      expect([back.upMbps, back.downMbps], [30, 100]);
      expect(parseLink('hy2://pw@h.example.com:443#c').toJson().containsKey('upMbps'), isFalse);
      expect(a.copyWith(name: 'x').upMbps, 30);
    });
    test('config: profile values win, then app defaults, zero means omitted', () {
      var o = ob(android.generate(hy2, const AppSettings()));
      expect(o.containsKey('up_mbps'), isFalse);
      expect(o.containsKey('down_mbps'), isFalse);
      o = ob(android.generate(hy2, const AppSettings(hy2UpMbps: 10, hy2DownMbps: 50)));
      expect([o['up_mbps'], o['down_mbps']], [10, 50]);
      final p = parseLink('hy2://pw@h.example.com:443?upmbps=30#p');
      o = ob(android.generate(p, const AppSettings(hy2UpMbps: 10, hy2DownMbps: 50)));
      expect([o['up_mbps'], o['down_mbps']], [30, 50]);
    });
  });

  group('settings persistence', () {
    test('new fields round trip and have safe defaults for old data', () {
      const s = AppSettings(enableIpv6: true, blockQuic: true, hy2UpMbps: 12, hy2DownMbps: 34);
      final back = AppSettings.fromJson(jsonDecode(jsonEncode(s.toJson())) as Map<String, dynamic>);
      expect([back.enableIpv6, back.blockQuic, back.hy2UpMbps, back.hy2DownMbps], [true, true, 12, 34]);
      final old = AppSettings.fromJson({'mode': 'tun'});
      expect([old.enableIpv6, old.blockQuic, old.hy2UpMbps, old.hy2DownMbps], [false, false, 0, 0]);
      expect(AppSettings.fromJson({'hy2UpMbps': -4}).hy2UpMbps, 0);
      expect(s.copyWith(blockQuic: false).enableIpv6, isTrue);
    });
  });

  testWidgets('settings screen: IPv6, QUIC and Hysteria2 bandwidth controls persist', (tester) async {
    SharedPreferences.setMockInitialValues({});
    final state = AppState(
      store: ProfileStore(secrets: MemorySecretStore()),
      core: FakeCoreService(delay: Duration.zero),
      systemProxy: NoopSystemProxy(),
    );
    await state.load();
    await tester.pumpWidget(YotaApp(state: state));
    await tester.tap(find.byKey(const Key('nav-settings')));
    await tester.pumpAndSettle();
    final scroll = settingsScroll;
    final ipv6 = find.byKey(const Key('ipv6-switch'));
    await tester.scrollUntilVisible(ipv6.hitTestable(), 250, scrollable: scroll);
    expect(find.textContaining('Сервер VPN должен поддерживать IPv6'), findsOneWidget);
    await tester.tap(ipv6);
    await tester.pumpAndSettle();
    expect(state.settings.enableIpv6, isTrue);
    final blockQuic = find.byKey(const Key('block-quic-switch'));
    await tester.scrollUntilVisible(blockQuic.hitTestable(), 250, scrollable: scroll);
    await tester.tap(blockQuic);
    await tester.pumpAndSettle();
    expect(state.settings.blockQuic, isTrue);
    await tester.scrollUntilVisible(find.byKey(const Key('hy2-up')), 300, scrollable: scroll);
    expect(find.textContaining('Оставьте 0 для автоматической настройки'), findsOneWidget);
    await tester.enterText(find.byKey(const Key('hy2-up')), '25');
    await tester.enterText(find.byKey(const Key('hy2-down')), '9x0');
    await tester.pumpAndSettle();
    expect(state.settings.hy2UpMbps, 25);
    expect(state.settings.hy2DownMbps, 90);
  });
}
