import 'dart:convert';

import 'core_service.dart';

/// In-memory core for tests and UI development; validates that the config is JSON.
class FakeCoreService extends CoreServiceBase {
  FakeCoreService({this.failStart = false, this.delay = const Duration(milliseconds: 300)});
  final bool failStart;
  final Duration delay;
  String? lastConfig;

  @override
  Future<void> start(String configJson) async {
    setStatus(CoreStatus.starting);
    jsonDecode(configJson);
    lastConfig = configJson;
    await Future<void>.delayed(delay);
    if (failStart) {
      setStatus(CoreStatus.error);
      addLog('error', 'fake: start failed');
      throw StateError('fake: start failed');
    }
    addLog('info', 'fake: started');
    setStatus(CoreStatus.running);
  }

  @override
  Future<void> stop() async {
    setStatus(CoreStatus.stopping);
    await Future<void>.delayed(delay);
    addLog('info', 'fake: stopped');
    setStatus(CoreStatus.stopped);
  }

  @override
  Future<String> version() async => 'fake';
}
