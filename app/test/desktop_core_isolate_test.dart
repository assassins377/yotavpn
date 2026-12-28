@TestOn('linux')
library;

import 'dart:ffi';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:yotavpn/config/app_settings.dart';
import 'package:yotavpn/config/config_generator.dart';
import 'package:yotavpn/config/rule_set_native.dart';
import 'package:yotavpn/config/rule_set_store.dart';
import 'package:yotavpn/core/core_service.dart';
import 'package:yotavpn/core/desktop_core_service.dart';
import 'package:yotavpn/profiles/link_parser.dart';

import 'support.dart';

/// DesktopCoreService runs start/stop in a separate isolate. The stub library
/// (test/stub/yotacore_stub.c, same C ABI as libyotacore) blocks about 1.2 s in
/// YotaStart and 0.8 s in YotaStop; built with gcc into a temp dir.
void main() {
  final dir = Directory.systemTemp.createTempSync('yotastub');
  final stub = '${dir.path}/libyotastub.so';
  final built = Process.runSync('gcc', ['-shared', '-fPIC', '-o', stub, 'test/stub/yotacore_stub.c']).exitCode == 0;
  final skip = built ? false : 'gcc not available to build the stub core';

  late int Function() starts;
  late int Function() stops;
  late int Function() polls;
  if (built) {
    final lib = DynamicLibrary.open(stub);
    starts = lib.lookupFunction<Int32 Function(), int Function()>('YotaStubStarts');
    polls = lib.lookupFunction<Int32 Function(), int Function()>('YotaStubPolls');
    stops = lib.lookupFunction<Int32 Function(), int Function()>('YotaStubStops');
  }
  tearDownAll(() => dir.deleteSync(recursive: true));

  /// Counts how often the calling isolate's event loop runs while [f] runs.
  Future<(int, Object?)> ticksDuring(Future<void> Function() f) async {
    var ticks = 0;
    final timer = Stream<void>.periodic(const Duration(milliseconds: 20)).listen((_) => ticks++);
    Object? error;
    try {
      await f();
    } catch (e) {
      error = e;
    }
    await timer.cancel();
    return (ticks, error);
  }

  test('start and stop run off the calling isolate, which stays responsive', () async {
    final core = DesktopCoreService(libraryPath: stub);
    final statuses = <CoreStatus>[];
    final sub = core.status.listen(statuses.add);
    final (startTicks, startError) = await ticksDuring(() => core.start('{}'));
    expect(startError, isNull);
    expect(core.currentStatus, CoreStatus.running);
    expect(startTicks, greaterThan(20)); // ~60 ticks in 1.2 s if not blocked

    final (stopTicks, stopError) = await ticksDuring(core.stop);
    expect(stopError, isNull);
    expect(core.currentStatus, CoreStatus.stopped);
    expect(stopTicks, greaterThan(15)); // ~40 ticks in 0.8 s
    await Future<void>.delayed(Duration.zero);
    expect(statuses, [CoreStatus.starting, CoreStatus.running, CoreStatus.stopping, CoreStatus.stopped]);
    await sub.cancel();
    await core.dispose();
  }, skip: skip);

  test('desktop rule-set parser opens on first use and still rejects bad data', () async {
    final path = '${dir.path}/late.so';
    final inspect = nativeRuleSetInspector(path);
    await Link(path).create(stub);
    await expectLater(inspect([0]), throwsA(isA<RuleSetUnavailable>()));
    await inspect([42]);
    await Link(path).delete();
    await expectLater(inspect([0]), throwsA(isA<RuleSetUnavailable>()));
  }, skip: skip);

  test('a missing optional desktop parser preserves the Dart-only fallback', () async {
    final inspect = nativeRuleSetInspector('${dir.path}/missing.so');
    await inspect([42]);
  });

  test('native polling sleeps before start and after stop, then resumes on restart', () async {
    final core = DesktopCoreService(libraryPath: stub);
    addTearDown(core.dispose);
    final before = polls();
    await Future<void>.delayed(const Duration(milliseconds: 650));
    expect(polls(), before);
    for (var cycle = 0; cycle < 2; cycle++) {
      await core.start('{}');
      final running = polls();
      await Future<void>.delayed(const Duration(milliseconds: 650));
      expect(polls(), greaterThan(running));
      await core.stop();
      final stopped = polls();
      await Future<void>.delayed(const Duration(milliseconds: 650));
      expect(polls(), stopped);
    }
  }, skip: skip);

  test('a native start error is propagated and leaves the error status', () async {
    final core = DesktopCoreService(libraryPath: stub);
    await expectLater(
      core.start('{"fail":true}'),
      throwsA(isA<StateError>().having((e) => e.message, 'm', contains('stub'))),
    );
    expect(core.currentStatus, CoreStatus.error);
    await core.stop();
    expect(core.currentStatus, CoreStatus.stopped);
    await core.dispose();
  }, skip: skip);

  test('stop requested while start is still running waits for it and stops the core', () async {
    final core = DesktopCoreService(libraryPath: stub);
    final before = stops();
    final start = core.start('{}');
    await Future<void>.delayed(const Duration(milliseconds: 100));
    final stop = core.stop();
    await Future.wait([start, stop]);
    expect(stops(), before + 1);
    expect(core.currentStatus, CoreStatus.stopped);
    // Give a late status poll a chance to overwrite the state.
    await Future<void>.delayed(const Duration(milliseconds: 600));
    expect(core.currentStatus, CoreStatus.stopped);
    await core.dispose();
  }, skip: skip);

  test('repeated starts are serialized and run one after another', () async {
    final core = DesktopCoreService(libraryPath: stub);
    final before = starts();
    await Future.wait([core.start('{}'), core.start('{}')]);
    expect(starts(), before + 2);
    expect(core.currentStatus, CoreStatus.running);
    await core.stop();
    await core.dispose();
  }, skip: skip);

  test('a failing call (e.g. the library cannot be loaded) surfaces as an error', () async {
    final core = DesktopCoreService(libraryPath: stub, startCall: (_, _) async => throw ArgumentError('cannot load'));
    await expectLater(core.start('{}'), throwsArgumentError);
    expect(core.currentStatus, CoreStatus.error);
    await core.dispose();
  }, skip: skip);

  test('injected calls receive the library path and config', () async {
    final seen = <String?>[];
    final core = DesktopCoreService(
      libraryPath: stub,
      startCall: (path, cfg) async {
        seen.addAll([path, cfg]);
        return (error: null);
      },
      stopCall: (path, cfg) async {
        seen.addAll([path, cfg]);
        return (error: null);
      },
    );
    await core.start('{"x":1}');
    expect(core.currentStatus, CoreStatus.running);
    await core.stop();
    expect(seen, [stub, '{"x":1}', stub, null]);
    await core.dispose();
  }, skip: skip);

  test('Linux TUN waits for the helper, reads diagnostics and stops on EOF', () async {
    final program = File('${dir.path}/tun-helper');
    await program.writeAsString(r'''#!/bin/sh
test "$#" -eq 0 || exit 1
IFS= read -r request || exit 1
case "$request" in
  *'"version":1'*'"type":"tun"'*) ;;
  *) exit 1 ;;
esac
printf '%s\n' '{"type":"log","level":"info","message":"stub TUN"}'
printf '%s\n' '{"type":"ready","version":1,"port":15999}'
cat >/dev/null
''');
    expect((await Process.run('chmod', ['0700', program.path])).exitCode, 0);
    final core = DesktopCoreService(libraryPath: stub, enableLinuxTun: true, linuxTunProgram: program.path);
    addTearDown(core.dispose);
    final before = starts();
    final logs = core.logs.first;
    await core.start('{"inbounds":[{"type":"tun"}]}');
    expect((await logs).message, 'stub TUN');
    expect(core.currentStatus, CoreStatus.running);
    expect(core.diagnosticsPort, 15999);
    await core.stop();
    expect(core.currentStatus, CoreStatus.stopped);
    expect(core.diagnosticsPort, isNull);
    expect(starts(), before);
  }, skip: skip);

  final real = Platform.environment['YOTACORE_LIB'] ?? 'native/linux/libyotacore.so';
  test('real core: start/stop through the isolate work', () async {
    final core = DesktopCoreService(libraryPath: real);
    final p = parseLink(linkA);
    const settings = AppSettings(mode: ConnectionMode.systemProxy, proxyPort: 28082);
    final (_, error) = await ticksDuring(() => core.start(const ConfigGenerator().generateJson(p, settings)));
    expect(error, isNull);
    expect(core.currentStatus, CoreStatus.running);
    await core.stop();
    expect(core.currentStatus, CoreStatus.stopped);
    await core.dispose();
  }, skip: File(real).existsSync() ? false : 'libyotacore.so not built');
}
