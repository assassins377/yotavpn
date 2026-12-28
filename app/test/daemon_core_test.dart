import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:yotavpn/core/core_service.dart';
import 'package:yotavpn/core/core_factory.dart';
import 'package:yotavpn/core/desktop_core_service.dart';
import 'package:yotavpn/core/fake_core_service.dart';
import 'package:yotavpn/core/daemon_core_service.dart';
import 'package:yotavpn/core/daemon_transport.dart';
import 'package:yotavpn/core/windows_pipe_transport.dart';

class _Bundled extends FakeCoreService {
  _Bundled([this.build = '1.14.9-yotavpn.2']);
  final String build;
  @override
  Future<String> version() async => build;
}

void main() {
  test('resource probes never start a link or poll a legacy daemon', () async {
    final daemon = ScriptedDaemon();
    final transport = ScriptedTransport(daemon);
    final core = _client(transport);
    addTearDown(core.dispose);
    expect(await core.resources(), isNull);
    expect(transport.connects, 0);
    await core.observe();
    expect(await core.resources(), isNull);
    expect(daemon.resourceReads, 0);
  });

  test('a timed-out resource probe leaves the running link intact', () async {
    final daemon = ScriptedDaemon()
      ..state = 'running'
      ..metrics = {'cpuUs': 150, 'rssBytes': 12345};
    final transport = ScriptedTransport(daemon);
    final core = _client(transport);
    addTearDown(core.dispose);
    await core.observe();
    final first = await core.resources();
    expect(first?.cpuUs, 150);
    expect(first?.rssBytes, 12345);
    daemon.metrics = null;
    expect(await core.resources(timeout: const Duration(milliseconds: 10)), isNull);
    expect(core.currentStatus, CoreStatus.running);
    daemon.metrics = {'cpuUs': 'wrong', 'rssBytes': -1};
    final next = await core.resources();
    expect(next?.cpuUs, isNull);
    expect(next?.rssBytes, isNull);
    expect(next?.generation, first?.generation);
    expect(daemon.resourceReads, 3);
    expect(transport.connects, 1);
    expect(daemon.stops, 0);
  });

  final library = Platform.environment['YOTACORE_LIB'];
  test('bundled core accepts XHTTP after finding a legacy Windows daemon', () async {
    final daemon = ScriptedDaemon();
    final selected = await selectWindowsCore(
      _client(ScriptedTransport(daemon)),
      openBundled: () => DesktopCoreService(libraryPath: library!),
    );
    addTearDown(selected.dispose);
    expect(selected, isA<DesktopCoreService>());
    await selected.start(jsonEncode({
      'outbounds': [
        {
          'type': 'vless',
          'server': '127.0.0.1',
          'server_port': 443,
          'uuid': '11111111-2222-4333-8444-555555555555',
          'transport': {'type': 'xhttp', 'mode': 'packet-up', 'path': '/'},
        },
      ],
    }));
    expect(selected.currentStatus, CoreStatus.running);
    await selected.stop();
    expect(daemon.requests, isEmpty);
  }, skip: library == null);

  const xhttp = '{"outbounds":[{"type":"direct"},{"transport":{"type":"xhttp"}}]}';
  for (final fork in [null, '1.14.9-yotavpn.1']) {
    test('idle old Windows daemon ($fork) yields to the bundled DLL without start or stop', () async {
      final daemon = ScriptedDaemon()..coreFork = fork;
      final bundled = _Bundled();
      final selected = await selectWindowsCore(_client(ScriptedTransport(daemon)), openBundled: () => bundled);
      expect(selected, same(bundled));
      expect(selected.elevatesWindowsTun, isTrue);
      expect(daemon.requests, isEmpty);
      expect(daemon.stops, 0);
      await selected.dispose();
    });
  }

  for (final state in ['running', 'starting', 'stopping', 'unknown']) {
    test('never replace a Windows daemon with state $state', () async {
      final daemon = ScriptedDaemon()..state = state;
      final core = _client(ScriptedTransport(daemon));
      var opened = false;
      final selected = await selectWindowsCore(core, openBundled: () {
        opened = true;
        return _Bundled();
      });
      expect(selected, same(core));
      expect(opened, isFalse);
      expect(daemon.stops, 0);
      await core.dispose();
    });
  }

  test('compatible Windows daemon receives XHTTP', () async {
    final daemon = ScriptedDaemon()..coreFork = '1.14.9-yotavpn.2';
    final core = _client(ScriptedTransport(daemon));
    expect(await selectWindowsCore(core, openBundled: _Bundled.new), same(core));
    await core.start(xhttp);
    expect(daemon.requests, hasLength(1));
    await core.dispose();
  });

  test('mismatched DLL blocks XHTTP cascade before sending config, ordinary profile still works', () async {
    final daemon = ScriptedDaemon();
    final core = _client(ScriptedTransport(daemon));
    expect(await selectWindowsCore(core, openBundled: () => _Bundled('1.14.9')), same(core));
    await expectLater(core.start(xhttp), throwsA(isA<IncompatibleCore>()));
    expect(daemon.requests, isEmpty);
    await core.start('{}');
    expect(daemon.requests, hasLength(1));
    await core.dispose();
  });

  for (final missing in [true, false]) {
    test('fallback only on missing pipe, not access errors (missing=$missing)', () async {
      final transport = ScriptedTransport(ScriptedDaemon(), refuse: true)..pipeMissing = missing;
      final core = _client(transport);
      final selected = await selectWindowsCore(core, openBundled: _Bundled.new);
      expect(selected is _Bundled, missing);
      await selected.dispose();
    });
  }

  for (final status in ['running', 'starting', 'stopping', 'unknown', 'stopped']) {
    test('recheck a pipe that appeared while opening the Windows DLL ($status)', () async {
      final daemon = ScriptedDaemon()
        ..state = status
        ..coreFork = status == 'stopped' ? '1.14.9-yotavpn.2' : '1.14.9-yotavpn.1';
      final transport = ScriptedTransport(daemon, refuse: true)..pipeMissing = true;
      final core = _client(transport);
      final selected = await selectWindowsCore(core, openBundled: () {
        transport.refuse = false;
        return _Bundled();
      });
      addTearDown(selected.dispose);
      expect(selected, same(core));
      expect(daemon.requests, isEmpty);
      expect(daemon.stops, 0);
      if (status == 'running') expect(core.currentStatus, CoreStatus.running);
    });
  }

  test('missing pipe followed by access denied must not start a second core', () async {
    final transport = ScriptedTransport(ScriptedDaemon(), refuse: true)..pipeMissing = true;
    final core = _client(transport);
    final selected = await selectWindowsCore(core, openBundled: () {
      transport.pipeMissing = false;
      return _Bundled();
    });
    addTearDown(selected.dispose);
    expect(selected, same(core));
    expect(transport.connects, 2);
  });

  test('missing daemon: error, Russian message, never running', () async {
    final transport = ScriptedTransport(ScriptedDaemon(), refuse: true);
    final core = _client(transport);
    final statuses = <CoreStatus>[];
    final logs = <String>[];
    final statusSub = core.status.listen(statuses.add);
    final logSub = core.logs.listen((line) => logs.add(line.message));

    await expectLater(
      core.start('{}'),
      throwsA(predicate((e) => '$e'.contains(daemonMissingMessage))),
    );
    expect(core.currentStatus, CoreStatus.error);
    expect(statuses, [CoreStatus.error]);
    expect(statuses, isNot(contains(CoreStatus.running)));
    expect(logs, contains(daemonMissingMessage));
    expect(transport.connects, 1);

    await expectLater(
      core.version(),
      throwsA(predicate((e) => '$e'.contains(daemonMissingMessage))),
    );
    expect(transport.connects, 2);

    await statusSub.cancel();
    await logSub.cancel();
    await core.dispose();
  });

  test('observe reads a tunnel the daemon already holds and ignores a missing daemon', () async {
    final running = ScriptedDaemon()
      ..state = 'running'
      ..port = 53211;
    final live = _client(ScriptedTransport(running));
    final logs = <String>[];
    final logSub = live.logs.listen((line) => logs.add(line.message));

    expect(await live.observe(), CoreStatus.running);
    expect(live.currentStatus, CoreStatus.running);
    expect(live.diagnosticsPort, 53211);
    expect(running.requests, isEmpty);
    expect(logs, isEmpty);

    final absent = _client(ScriptedTransport(ScriptedDaemon(), refuse: true));
    final absentLogs = <String>[];
    final absentSub = absent.logs.listen(
      (line) => absentLogs.add(line.message),
    );
    expect(await absent.observe(), isNull);
    expect(absent.currentStatus, CoreStatus.stopped);
    expect(absentLogs, isEmpty);

    await logSub.cancel();
    await absentSub.cancel();
    await live.dispose();
    await absent.dispose();
  });

  test(
    'broken config is rejected before a connection and is not logged',
    () async {
      final transport = ScriptedTransport(ScriptedDaemon());
      final core = _client(transport);
      final logs = <String>[];
      final sub = core.logs.listen((line) => logs.add(line.message));
      await expectLater(
        core.start('not-json'),
        throwsA(predicate((e) => '$e'.contains('Некорректный конфиг.'))),
      );
      expect(transport.connects, 0);
      expect(logs, isEmpty);
      expect(core.currentStatus, CoreStatus.stopped);
      await sub.cancel();
      await core.dispose();
    },
  );

  test('start, stop, logs and version follow the daemon snapshot', () async {
    final daemon = ScriptedDaemon();
    final transport = ScriptedTransport(daemon);
    final core = _client(transport);
    final statuses = <CoreStatus>[];
    final logs = <String>[];
    final statusSub = core.status.listen(statuses.add);
    final logSub = core.logs.listen(
      (line) => logs.add('${line.level}:${line.message}'),
    );
    const secret = 'super-secret-token';

    await core.start('{"secret":"$secret","log":{"level":"error"}}');
    expect(core.currentStatus, CoreStatus.running);
    expect(core.diagnosticsPort, 53211);
    expect(statuses, containsAll([CoreStatus.starting, CoreStatus.running]));
    expect(statuses, isNot(contains(CoreStatus.stopping)));
    final start = daemon.requests.single;
    expect(start['mode'], 'connect');
    expect(start['config'], isA<Map>());
    expect(start['config'], isNot(isA<String>()));
    expect(logs.join('\n'), isNot(contains(secret)));

    daemon.emitLog('warn', 'туннель поднят');
    await Future<void>.delayed(Duration.zero);
    expect(logs, contains('warn:туннель поднят'));

    expect(await core.version(), '1.14.9');
    daemon.coreFork = '1.14.9-yotavpn.2';
    expect(await core.version(), '1.14.9-yotavpn.2');

    await core.reconnect('{"secret":"$secret"}');
    expect(daemon.requests.last['mode'], 'reconnect');
    expect(core.currentStatus, CoreStatus.running);
    expect(logs.join('\n'), isNot(contains(secret)));

    await core.stop();
    expect(core.currentStatus, CoreStatus.stopped);
    expect(core.diagnosticsPort, isNull);
    expect(statuses, contains(CoreStatus.stopping));
    expect(daemon.stops, 1);

    await statusSub.cancel();
    await logSub.cancel();
    await core.dispose();
    expect(daemon.stops, 1);
  });

  test('invalid config leaves a running session up', () async {
    final daemon = ScriptedDaemon();
    final core = _client(ScriptedTransport(daemon));
    await core.start('{}');
    daemon.invalidConfig = true;
    await expectLater(
      core.start('{"secret":"super-secret-token"}'),
      throwsA(
        predicate(
          (e) =>
              '$e'.contains('слушает не loopback') &&
              !'$e'.contains('super-secret-token'),
        ),
      ),
    );
    expect(core.currentStatus, CoreStatus.running);
    expect(core.diagnosticsPort, 53211);
    await core.dispose();
  });

  test('start failure publishes error and the daemon message', () async {
    final daemon = ScriptedDaemon()..failStart = true;
    final core = _client(ScriptedTransport(daemon));
    await expectLater(
      core.start('{}'),
      throwsA(predicate((e) => '$e'.contains('ядро не запустилось'))),
    );
    expect(core.currentStatus, CoreStatus.error);
    expect(core.diagnosticsPort, isNull);
    await core.dispose();
  });

  test(
    'a live drop stays quiet during grace, then reports the daemon missing',
    () async {
      final daemon = ScriptedDaemon();
      final transport = ScriptedTransport(daemon);
      final core = _client(
        transport,
        grace: const Duration(milliseconds: 250),
        backoff: const [Duration(milliseconds: 40)],
      );
      final statuses = <CoreStatus>[];
      final sub = core.status.listen(statuses.add);
      await core.start('{}');
      statuses.clear();
      transport.refuse = true;
      await daemon.links.last.close();
      await Future<void>.delayed(const Duration(milliseconds: 80));
      expect(core.currentStatus, CoreStatus.running);
      expect(statuses, isNot(contains(CoreStatus.error)));

      await Future<void>.delayed(const Duration(milliseconds: 250));
      expect(core.currentStatus, CoreStatus.error);
      expect(statuses, contains(CoreStatus.error));
      await sub.cancel();
      await core.dispose();
    },
  );

  test(
    'hello during grace restores the running snapshot and resets backoff',
    () async {
      final daemon = ScriptedDaemon();
      final transport = ScriptedTransport(daemon);
      final core = _client(
        transport,
        grace: const Duration(seconds: 2),
        backoff: const [Duration(milliseconds: 30)],
      );
      final statuses = <CoreStatus>[];
      final sub = core.status.listen(statuses.add);
      await core.start('{}');
      final connects = transport.connects;
      await daemon.links.last.close();
      await Future<void>.delayed(const Duration(milliseconds: 200));
      expect(core.currentStatus, CoreStatus.running);
      expect(core.diagnosticsPort, 53211);
      expect(transport.connects, greaterThan(connects));
      expect(statuses, isNot(contains(CoreStatus.error)));
      await sub.cancel();
      await core.dispose();
    },
  );

  test(
    'dispose closes the socket, cancels retry, and does not stop the daemon',
    () async {
      final daemon = ScriptedDaemon();
      final transport = ScriptedTransport(daemon);
      final core = _client(
        transport,
        grace: const Duration(milliseconds: 400),
        backoff: const [Duration(milliseconds: 50)],
      );
      await core.start('{}');
      await daemon.links.last.close();
      final connects = transport.connects;
      await core.dispose();
      await Future<void>.delayed(const Duration(milliseconds: 200));
      expect(transport.connects, connects);
      expect(daemon.stops, 0);
      expect(core.currentStatus, CoreStatus.running);
    },
  );

  test('a corrupt frame drops the channel without logging the bytes', () async {
    final daemon = ScriptedDaemon();
    final transport = ScriptedTransport(daemon);
    final core = _client(
      transport,
      grace: const Duration(milliseconds: 300),
      backoff: const [Duration(milliseconds: 40)],
    );
    final logs = <String>[];
    final sub = core.logs.listen((line) => logs.add(line.message));
    await core.start('{}');
    transport.refuse = true;
    daemon.links.last.push(utf8.encode('not json\r\n'));
    await Future<void>.delayed(const Duration(milliseconds: 80));
    expect(core.currentStatus, CoreStatus.running);
    expect(logs.join('\n'), isNot(contains('not json')));
    await Future<void>.delayed(const Duration(milliseconds: 300));
    expect(core.currentStatus, CoreStatus.error);
    await sub.cancel();
    await core.dispose();
  });

  test('Windows CreateFileW fails cleanly when the pipe is absent', () async {
    if (!Platform.isWindows) return;
    final transport = WindowsPipeTransport(
      pipeName: r'\\.\pipe\yotavpn-core-test-missing',
    );
    await expectLater(
      transport.connect(),
      throwsA(isA<DaemonTransportException>()),
    );
  });
}

DaemonCoreService _client(
  ScriptedTransport transport, {
  Duration grace = const Duration(milliseconds: 200),
  List<Duration> backoff = const [Duration(milliseconds: 20)],
}) {
  return DaemonCoreService(
    transport: transport,
    helloTimeout: const Duration(seconds: 2),
    controlTimeout: const Duration(seconds: 2),
    grace: grace,
    backoff: backoff,
  );
}

class ScriptedTransport implements DaemonTransport {
  ScriptedTransport(this.daemon, {this.refuse = false});

  final ScriptedDaemon daemon;
  bool refuse;
  bool pipeMissing = false;
  var connects = 0;

  @override
  Future<DaemonLink> connect() async {
    connects++;
    if (refuse) throw DaemonTransportException(pipeMissing: pipeMissing);
    final link = FakeDaemonLink();
    daemon.bind(link);
    return link;
  }
}

class ScriptedDaemon {
  Map<String, Object?>? metrics;
  int resourceReads = 0;
  var state = 'stopped';
  int? port;
  String? lastError;
  String? coreFork;
  var failStart = false;
  var invalidConfig = false;
  var stops = 0;
  final requests = <Map<String, Object?>>[];
  final links = <FakeDaemonLink>[];

  void bind(FakeDaemonLink link) {
    links.add(link);
    var hello = false;
    link.onLine = (line) {
      final request = jsonDecode(line) as Map<String, dynamic>;
      final id = request['id'];
      final method = request['method'];
      final params =
          (request['params'] as Map?)?.cast<String, Object?>() ??
          <String, Object?>{};
      if (!hello && method != 'hello') {
        link.send({
          'id': id,
          'error': {'code': 'handshake_required', 'message': 'Сначала hello.'},
        });
        return;
      }
      switch (method) {
        case 'hello':
          hello = true;
          final snap = snapshot();
          link.send({'id': id, 'result': snap});
          link.send({'event': 'status', 'data': snap});
        case 'start':
          requests.add(params);
          if (invalidConfig) {
            link.send({
              'id': id,
              'error': {
                'code': 'invalid_config',
                'message': 'inbound mixed-in слушает не loopback',
              },
            });
            return;
          }
          state = 'starting';
          link.send({'event': 'status', 'data': snapshot()});
          if (failStart) {
            state = 'error';
            lastError = 'ядро не запустилось';
            port = null;
            link.send({
              'id': id,
              'error': {'code': 'start_failed', 'message': lastError},
            });
            link.send({'event': 'status', 'data': snapshot()});
            return;
          }
          state = 'running';
          port = 53211;
          lastError = null;
          final snap = snapshot();
          link.send({'id': id, 'result': snap});
          link.send({'event': 'status', 'data': snap});
        case 'stop':
          stops++;
          state = 'stopping';
          link.send({'event': 'status', 'data': snapshot()});
          state = 'stopped';
          port = null;
          link.send({
            'id': id,
            'result': {'state': 'stopped'},
          });
          link.send({'event': 'status', 'data': snapshot()});
        case 'resources':
          resourceReads++;
          if (metrics != null) link.send({'id': id, 'result': metrics});
        case 'version':
          link.send({
            'id': id,
            'result': {'daemon': '0.1.21', 'core': '1.14.9', 'protocol': 1, if (coreFork != null) 'coreFork': coreFork},
          });
        default:
          link.send({
            'id': id,
            'error': {
              'code': 'unknown_method',
              'message': 'Неизвестный метод.',
            },
          });
      }
    };
  }

  Map<String, Object?> snapshot() => {
    'proto': 1,
    'daemon': '0.1.21',
    'core': '1.14.9',
    if (coreFork != null) 'coreFork': coreFork,
    'platform': 'windows',
    'capabilities': ['tun', if (metrics != null) 'resources'],
    'state': state,
    if (state == 'running' && port != null) 'diagnosticsPort': port,
    if (lastError != null && lastError!.isNotEmpty) 'lastError': lastError,
  };

  void emitLog(String level, String message) {
    links.last.send({
      'event': 'log',
      'data': {'level': level, 'message': message},
    });
  }
}

class FakeDaemonLink implements DaemonLink {
  final _inbound = StreamController<List<int>>();
  var carry = '';
  void Function(String line)? onLine;

  @override
  Stream<List<int>> get inbound => _inbound.stream;

  @override
  void add(List<int> data) {
    carry += utf8.decode(data);
    while (true) {
      final nl = carry.indexOf('\n');
      if (nl < 0) return;
      final line = carry.substring(0, nl);
      carry = carry.substring(nl + 1);
      if (line.isNotEmpty) onLine?.call(line);
    }
  }

  void send(Object value) => push(utf8.encode('${jsonEncode(value)}\n'));

  void push(List<int> data) {
    if (!_inbound.isClosed) _inbound.add(Uint8List.fromList(data));
  }

  @override
  Future<void> close() async {
    if (!_inbound.isClosed) await _inbound.close();
  }
}
