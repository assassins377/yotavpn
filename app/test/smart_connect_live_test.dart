// Start with check_smart_connect.py. All four daemons and destinations are
// private to the network namespace. The OS proxy settings stay untouched.
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:yotavpn/config/app_settings.dart';
import 'package:yotavpn/core/core_diagnostics.dart';
import 'package:yotavpn/core/core_service.dart';
import 'package:yotavpn/core/daemon_core_service.dart';
import 'package:yotavpn/core/daemon_transport.dart';
import 'package:yotavpn/platform/system_proxy.dart';
import 'package:yotavpn/profiles/link_parser.dart';
import 'package:yotavpn/profiles/profile_stats.dart';
import 'package:yotavpn/profiles/profile_store.dart';
import 'package:yotavpn/profiles/secret_store.dart';
import 'package:yotavpn/ui/app_state.dart';

const _target = '203.0.113.10';
const _primary = '203.0.113.11';
const _reserve = '203.0.113.12';
const _other = '203.0.113.13';
const _delays = {_primary: 40, _reserve: 150, _other: 5};
const _proxyPort = 2080;

String _server(int port, String source) => jsonEncode({
  'inbounds': [
    {
      'type': 'shadowsocks',
      'listen': '127.0.0.1',
      'listen_port': port,
      'method': 'aes-128-gcm',
      'password': 'local-test',
    },
  ],
  'outbounds': [
    {'type': 'direct', 'inet4_bind_address': source},
  ],
});

Future<void> _waitFor(bool Function() ready, AppState state) async {
  final watch = Stopwatch()..start();
  while (!ready()) {
    if (watch.elapsed > const Duration(seconds: 9)) {
      fail(
        'Timeout. ${state.status} ${state.lastError} ${state.failoverReason}',
      );
    }
    await Future<void>.delayed(const Duration(milliseconds: 10));
  }
}

Future<String?> _get(String url) async {
  final http = HttpClient()..findProxy = (_) => 'PROXY 127.0.0.1:$_proxyPort';
  try {
    final request = await http.getUrl(Uri.parse(url));
    final response = await request.close().timeout(const Duration(seconds: 2));
    final body = await response.transform(utf8.decoder).join();
    return response.statusCode == 200 ? body : null;
  } on IOException {
    return null;
  } finally {
    http.close(force: true);
  }
}

class _RealHttp extends HttpOverrides {}

void main() {
  final root = Platform.environment['YOTA_SMART_DIR'];
  if (root == null) return;
  final poll = Platform.environment['YOTA_SMART_POLL'] == '1';
  TestWidgetsFlutterBinding.ensureInitialized();
  test('Smart Connect with real daemon, isolated peers and Clash', () async {
    await HttpOverrides.runWithHttpOverrides(() async {
      SharedPreferences.setMockInitialValues({});
      DaemonCoreService daemon(String name) {
        final service = DaemonCoreService(
          transport: UnixSocketTransport(
            path: '$root/$name/yotavpn/control.sock',
          ),
        );
        addTearDown(service.dispose);
        return service;
      }

      final client = daemon('client');
      final primary = daemon('primary');
      final reserve = daemon('reserve');
      final other = daemon('other');
      expect(await client.observe(), CoreStatus.stopped);
      final server = await HttpServer.bind(_target, 0);
      addTearDown(() => server.close(force: true));
      final tls = SecurityContext()
        ..useCertificateChain('$root/cert.pem')
        ..usePrivateKey('$root/key.pem');
      final health = await HttpServer.bindSecure(_target, 0, tls);
      addTearDown(() => health.close(force: true));
      final hits = <String>[];
      Future<void> respond(HttpRequest request) async {
        final source = request.connectionInfo!.remoteAddress.address;
        hits.add(source);
        if (request.uri.path == '/health') {
          await Future<void>.delayed(
            Duration(milliseconds: _delays[source] ?? 0),
          );
          request.response.statusCode = HttpStatus.noContent;
        } else {
          request.response.write(source);
        }
        await request.response.close();
      }

      server.listen(respond);
      health.listen(respond);
      var failedChecks = 0;
      var controlPort = health.port;
      final url = 'http://$_target:${server.port}';
      Future<int> measure(
        CoreDiagnostics diagnostics, [
        String tag = 'proxy',
      ]) async {
        try {
          return await diagnostics.measureDelay(
            tag: tag,
            url: 'https://$_target:$controlPort/health',
            timeoutMs: 2000,
          );
        } on ProbeHttpException {
          failedChecks++;
          throw const TunnelProbeException(TunnelProbeKind.controlUnreachable);
        }
      }

      final state = AppState(
        core: client,
        store: ProfileStore(secrets: MemorySecretStore()),
        systemProxy: NoopSystemProxy(),
        diagnosticsEnabled: true,
        hasInternet: () async => true,
        measureTag: measure,
        measureConnection: measure,
      );
      addTearDown(() async {
        await state.shutdown();
        state.dispose();
      });
      await state.load();
      await primary.start(_server(18441, _primary));
      await reserve.start(_server(18442, _reserve));
      await other.start(_server(18443, _other));
      state.profiles = [
        for (final (name, port) in [
          ('other', 18443),
          ('reserve', 18442),
          ('primary', 18441),
        ])
          parseLink('ss://aes-128-gcm:local-test@127.0.0.1:$port#$name')
              .copyWith(customGroup: name == 'other' ? 'outside' : 'inside'),
      ];
      await state.updateSettings(
        (s) => s.copyWith(
          mode: ConnectionMode.systemProxy,
          smartMode: SmartConnectMode.group,
          smartGroup: 'inside',
          autoReconnect: true,
        ),
      );
      final baseline = (await client.resources())!;
      final total = Stopwatch()..start();
      final timer = Stopwatch()..start();
      await state.checkProfiles(state.profiles);
      final probeMs = timer.elapsedMilliseconds;
      final delays = {for (final p in state.profiles) p.name: p.delayMs};
      stdout.writeln('Check ${probeMs}ms $delays hits=$hits');
      expect(hits.toSet(), _delays.keys.toSet());
      for (final profile in state.profiles) {
        expect(state.checkState(profile), ProfileCheckState.available);
      }
      expect(delays['primary']!, lessThan(delays['reserve']!));
      expect(delays['other']!, lessThan(delays['primary']!));
      hits.clear();
      timer.reset();
      await state.connect();
      final connectMs = timer.elapsedMilliseconds;
      expect(state.activeProfile?.name, 'primary', reason: state.lastError);
      expect(state.smartConnectionUnconfirmed, isTrue);
      expect(state.profiles.every((p) => p.connectedAt == null), isTrue);
      expect(await _get(url), _primary);
      stdout.writeln(
        'Connect ${connectMs}ms, first payload ${timer.elapsedMilliseconds}ms',
      );
      if (poll) {
        await _waitFor(() => state.connectionDelayMs != null, state);
        stdout.writeln(
          'First automatic confirmation: ${timer.elapsedMilliseconds}ms',
        );
      } else {
        await state.checkConnection();
      }
      expect(state.connectionDelayMs, isPositive);
      expect(state.smartConnectionUnconfirmed, isFalse);
      final session = state.diagnostics;
      await primary.stop();
      expect(await _get(url), isNull);
      await state.checkConnection();
      await state.checkConnection();
      expect(state.connectionDelayMs, isNull);
      expect(failedChecks, 2);
      expect(state.failoverReason, isNotNull);
      expect(state.diagnostics, same(session));
      expect(state.reconnecting, isFalse);
      stdout.writeln('Peer down: ${state.failoverReason}');
      timer.reset();
      await primary.start(_server(18441, _primary));
      if (poll) {
        // Check real payload immediately, then wait for the UI to notice.
        expect(await _get(url), _primary);
        stdout.writeln(
          'Payload after peer restored: ${timer.elapsedMilliseconds}ms',
        );
        while (state.connectionDelayMs == null &&
            timer.elapsed < const Duration(seconds: 55)) {
          await Future<void>.delayed(const Duration(milliseconds: 50));
        }
      } else {
        await state.networkChanged();
      }
      expect(state.connectionDelayMs, isPositive);
      expect(state.diagnostics, same(session));
      expect(await _get(url), _primary);
      stdout.writeln(
        'Peer restored + ${poll ? 'regular poll' : 'network event'}: ${timer.elapsedMilliseconds}ms',
      );

      final end = (await client.resources())!;
      expect(end.generation, baseline.generation);
      stdout.writeln(
        'Client daemon ${total.elapsedMilliseconds}ms, CPU ${end.cpuUs! - baseline.cpuUs!}us, RSS ${baseline.rssBytes} -> ${end.rssBytes}',
      );

      Future<void> crash() async {
        await File('$root/crash').create();
        await _waitFor(() => state.reconnecting, state);
      }

      // The launcher replaces a crashed daemon. AppState restores the session.
      timer.reset();
      await crash();
      await _waitFor(
        () => state.status == CoreStatus.running && !state.reconnecting,
        state,
      );
      expect(state.activeProfile?.name, 'primary');
      expect(await _get(url), _primary);
      stdout.writeln('Same peer restart: ${timer.elapsedMilliseconds}ms');
      final restarted = (await client.resources())!;
      expect(restarted.generation, isNot(baseline.generation));
      stdout.writeln(
        'New daemon CPU ${restarted.cpuUs}us, RSS ${restarted.rssBytes}',
      );

      // Characterise a separate outage. A local start alone cannot prove
      // payload delivery. Record the observed UI state and ranking metadata.
      final before = state.profiles
          .singleWhere((p) => p.name == 'primary')
          .connectedAt!;
      await primary.stop();
      final previousFailures = failedChecks;
      await crash();
      await _waitFor(
        () => state.status == CoreStatus.running && !state.reconnecting,
        state,
      );
      expect(await _get(url), isNull);
      await state.checkConnection();
      await state.checkConnection();
      expect(failedChecks - previousFailures, 2);
      final recorded = state.profiles.singleWhere((p) => p.name == 'primary');
      stdout.writeln(
        'Peer still down: status=${state.status.name}, '
        'profile=${state.activeProfile?.name}, updatedConnectedAt=${recorded.connectedAt?.isAfter(before)}, '
        'check=${state.checkState(recorded).name}, reconnecting=${state.reconnecting}, '
        'delay=${state.connectionDelayMs}, reason=${state.failoverReason}',
      );
      expect(state.connectionDelayMs, isNull);
      expect(state.smartConnectionUnconfirmed, isTrue);
      expect(recorded.connectedAt, before);
      expect(state.failoverReason, isNotNull);
      expect(await _get(url), isNull);

      final events = client.status.listen((s) {
        stdout.writeln(
          'Core ${timer.elapsedMilliseconds}ms ${s.name} '
          'active=${state.activeProfile?.name} retry=${state.reconnecting} '
          'planned=${state.effectiveProfile?.name}',
        );
      });
      addTearDown(events.cancel);
      // Force exactly one real restart error, then let the reserve start.
      timer.reset();
      await crash();
      final occupied = await ServerSocket.bind(
        InternetAddress.loopbackIPv4,
        _proxyPort,
      );
      try {
        await _waitFor(
          () => state.reconnecting && state.effectiveProfile?.name == 'reserve',
          state,
        );
        expect(state.lastError, contains('address already in use'));
      } finally {
        await occupied.close();
      }
      await _waitFor(
        () => state.status == CoreStatus.running && !state.reconnecting,
        state,
      );
      expect(
        state.activeProfile?.name,
        'reserve',
        reason: state.failoverReason,
      );
      expect(await _get(url), _reserve);
      stdout.writeln(
        'Failed restart to reserve: ${timer.elapsedMilliseconds}ms',
      );
      await state.checkConnection();
      expect(state.smartConnectionUnconfirmed, isFalse);
      expect(
        state.profiles.singleWhere((p) => p.name == 'reserve').connectedAt,
        isNotNull,
      );
      final switched = (await client.resources())!;
      expect(switched.generation, isNot(restarted.generation));
      stdout.writeln(
        'Reserve daemon CPU ${switched.cpuUs}us, RSS ${switched.rssBytes}',
      );
      // Port 1 has no listener. Only the health destination is down.
      Future<void> loseControlPage() async {
        final count = failedChecks;
        controlPort = 1;
        await state.checkConnection();
        expect(await _get(url), _reserve);
        await state.checkConnection();
        expect(failedChecks - count, 2);
        expect(state.connectionDelayMs, isNull);
        expect(await _get(url), _reserve);
        stdout.writeln(
          'Control unavailable, payload OK: ${state.settings.smartMode.name}, '
          'reconnecting=${state.reconnecting}',
        );
        expect(state.reconnecting, isFalse);
        expect(state.failoverReason, isNotNull);
        final current = state.diagnostics!;
        // Wait beyond the old two-second retry, without restoring the page.
        await Future<void>.delayed(const Duration(milliseconds: 2300));
        expect(state.diagnostics, same(current));
        expect(await _get(url), _reserve);
        controlPort = health.port;
        await state.checkConnection();
        expect(state.connectionDelayMs, isPositive);
        expect(state.failoverReason, isNull);
      }

      await loseControlPage();
      expect(hits, everyElement(isIn([_primary, _reserve])));
      await crash();
      expect(state.reconnecting, isTrue);
      await state.disconnect();
      await Future<void>.delayed(const Duration(milliseconds: 2300));
      expect(state.status, CoreStatus.stopped);
      expect(client.currentStatus, CoreStatus.stopped);
      expect(state.reconnecting, isFalse);
      expect(await _get(url), isNull);
      await events.cancel();
      await state.updateSettings(
        (s) => s.copyWith(smartMode: SmartConnectMode.manual),
      );
      await state.select(
        state.profiles.singleWhere((p) => p.name == 'reserve').id,
      );
      await state.connect();
      await state.checkConnection();
      expect(state.connectionDelayMs, isPositive);
      final manualGeneration = (await client.resources())!.generation;
      await loseControlPage();
      expect((await client.resources())!.generation, manualGeneration);
      timer.reset();
      await crash();
      await _waitFor(
        () => state.status == CoreStatus.running && !state.reconnecting,
        state,
      );
      expect((await client.resources())!.generation, isNot(manualGeneration));
      expect(state.activeProfile?.name, 'reserve');
      expect(await _get(url), _reserve);
      stdout.writeln(
        'Manual recovery after crash: ${timer.elapsedMilliseconds}ms',
      );
      await state.disconnect();
      expect(client.currentStatus, CoreStatus.stopped);
    }, _RealHttp());
  }, timeout: const Timeout(Duration(seconds: 120)));
}
