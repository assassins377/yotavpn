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
  static const probeUrl = 'https://www.gstatic.com/generate_204';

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
    if (response.statusCode != HttpStatus.ok) {
      throw const HttpException('Clash API request failed');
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

  Future<int> measureDelay({String tag = 'proxy'}) async {
    final client = _client();
    try {
      final response = await _get(client, '/proxies/$tag/delay', {'url': probeUrl, 'timeout': '8000'});
      final body = await utf8.decoder.bind(response).join().timeout(const Duration(seconds: 3));
      return (jsonDecode(body) as Map<String, dynamic>)['delay'] as int;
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
