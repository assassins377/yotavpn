import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'routed_connection.dart';

typedef TrafficSample = ({int upload, int download});

/// The API belongs to one running core. A new token is used for every start.
class CoreDiagnostics {
  CoreDiagnostics({required this.port, required this.secret});

  static final _random = Random.secure();
  static const _loopback = '127.0.0.1';
  static const listenAddress = '$_loopback:0';

  /// Independent captive-portal pages. One dead page is not a dead tunnel.
  /// The app asks the core to fetch them through the selected outbound.
  static const probeUrl = 'https://www.gstatic.com/generate_204';
  static const controlUrls = [
    probeUrl,
    'https://cp.cloudflare.com/generate_204',
    'https://captive.apple.com/hotspot-detect.html',
  ];

  /// Name resolved by the core DNS router, which on a live tunnel is the
  /// proxied resolver. This call does not use the device resolver.
  static const tunnelDnsName = 'dns.google';

  static String createSecret() => base64UrlEncode(List<int>.generate(32, (_) => _random.nextInt(256)));

  final int port;
  final String secret;

  HttpClient _client() => HttpClient()
    ..connectionTimeout = const Duration(seconds: 3)
    ..findProxy = (_) => 'DIRECT';

  Future<HttpClientResponse> _get(HttpClient client, String path, [Map<String, String>? query]) async {
    final request = await client.getUrl(
      Uri(scheme: 'http', host: _loopback, port: port, path: path, queryParameters: query),
    );
    request.followRedirects = false;
    request.headers.set(HttpHeaders.authorizationHeader, 'Bearer $secret');
    final response = await request.close().timeout(const Duration(seconds: 12));
    if (response.statusCode == HttpStatus.gatewayTimeout) {
      throw const ProbeHttpException.timeout();
    }
    if (response.statusCode != HttpStatus.ok) {
      throw const ProbeHttpException.unavailable();
    }
    return response;
  }

  /// Clash `/traffic` stays open. dart:io also reports a socket that closes
  /// before the headers through the current zone, including after the listen
  /// is cancelled. Read it in a guarded zone and forward that error once.
  Stream<TrafficSample> traffic() {
    late final StreamController<TrafficSample> controller;
    HttpClient? client;
    var reported = false;
    var cancelled = false;

    void report(Object error, StackTrace stack) {
      if (reported || cancelled || controller.isClosed || !controller.hasListener) return;
      reported = true;
      controller.addError(error, stack);
    }

    controller = StreamController<TrafficSample>(
      onListen: () {
        runZonedGuarded(() {
          final http = _client();
          client = http;
          unawaited(_readTraffic(http, controller, report, () => cancelled));
        }, report);
      },
      onCancel: () {
        cancelled = true;
        client?.close(force: true);
      },
    );
    return controller.stream;
  }

  Future<void> _readTraffic(
    HttpClient client,
    StreamController<TrafficSample> controller,
    void Function(Object error, StackTrace stack) report,
    bool Function() cancelled,
  ) async {
    try {
      final response = await _get(client, '/traffic');
      final lines = response.transform(utf8.decoder).transform(const LineSplitter());
      await for (final line in lines.timeout(const Duration(seconds: 5))) {
        if (cancelled() || controller.isClosed) return;
        final data = jsonDecode(line) as Map<String, dynamic>;
        controller.add((upload: data['up'] as int, download: data['down'] as int));
      }
      report(const HttpException('Clash API stream closed'), StackTrace.current);
    } catch (error, stack) {
      report(error, stack);
    } finally {
      client.close(force: true);
      if (!cancelled() && !controller.isClosed) await controller.close();
    }
  }

  Future<int> measureDelay({String tag = 'proxy', String? url, int timeoutMs = 8000}) async {
    final client = _client();
    try {
      final response = await _get(client, '/proxies/$tag/delay', {
        'url': url ?? probeUrl,
        'timeout': '$timeoutMs',
      });
      final body = await utf8.decoder.bind(response).join().timeout(const Duration(seconds: 3));
      return (jsonDecode(body) as Map<String, dynamic>)['delay'] as int;
    } finally {
      client.close(force: true);
    }
  }

  /// First answering control page wins. DNS is asked only when every page
  /// failed, and only through the core. [dnsProbe] stays off for an idle
  /// profile check: that config's resolver is local and must not be treated
  /// as the profile's DNS.
  Future<int> measureHealth({String tag = 'proxy', bool dnsProbe = true}) async {
    final outcomes = <ControlProbe>[];
    for (final url in controlUrls) {
      try {
        final delay = await measureDelay(tag: tag, url: url, timeoutMs: 4000);
        outcomes.add(ControlProbe(succeeded: delay > 0, timedOut: false));
        if (delay > 0) return delay;
      } on ProbeHttpException catch (error) {
        outcomes.add(ControlProbe(succeeded: false, timedOut: error.timedOut));
      } catch (_) {
        outcomes.add(const ControlProbe(succeeded: false, timedOut: true));
      }
    }
    final dnsResolved = dnsProbe ? await _dnsThroughTunnel() : true;
    throw TunnelProbeException(classifyTunnelProbes(outcomes, dnsResolved: dnsResolved));
  }

  Future<bool> _dnsThroughTunnel() async {
    final client = _client();
    try {
      final response = await _get(client, '/dns/query', {'name': tunnelDnsName, 'type': 'A'});
      final body = await utf8.decoder.bind(response).join().timeout(const Duration(seconds: 3));
      final decoded = jsonDecode(body);
      if (decoded is! Map) return false;
      final answers = decoded['Answer'];
      return answers is List && answers.isNotEmpty;
    } catch (_) {
      return false;
    } finally {
      client.close(force: true);
    }
  }

  Future<List<RoutedConnection>> connections() async {
    final client = _client();
    try {
      final response = await _get(client, '/connections');
      final body = await utf8.decoder.bind(response).join().timeout(const Duration(seconds: 3));
      return RoutedConnection.decodeSnapshot(body);
    } finally {
      client.close(force: true);
    }
  }
}

enum TunnelProbeKind { reachable, controlUnreachable, dnsFailed, timedOut }

class ControlProbe {
  const ControlProbe({required this.succeeded, this.timedOut = false});

  final bool succeeded;
  final bool timedOut;
}

class ProbeHttpException implements Exception {
  const ProbeHttpException.timeout() : timedOut = true;
  const ProbeHttpException.unavailable() : timedOut = false;

  final bool timedOut;
}

class TunnelProbeException implements Exception {
  const TunnelProbeException(this.kind);

  final TunnelProbeKind kind;
}

/// One successful page means the tunnel answered. DNS is consulted only when
/// no page answered, so a single dead site stays [TunnelProbeKind.reachable].
TunnelProbeKind classifyTunnelProbes(List<ControlProbe> probes, {required bool dnsResolved}) {
  if (probes.any((probe) => probe.succeeded)) return TunnelProbeKind.reachable;
  if (!dnsResolved) return TunnelProbeKind.dnsFailed;
  if (probes.isNotEmpty && probes.every((probe) => probe.timedOut)) return TunnelProbeKind.timedOut;
  return TunnelProbeKind.controlUnreachable;
}
