import 'dart:async';

import 'package:flutter/services.dart';

import 'core_service.dart';

/// Talks to YotaVpnService (Kotlin) via MethodChannel/EventChannel.
class AndroidCoreService extends CoreServiceBase {
  AndroidCoreService() {
    _sub = _events.receiveBroadcastStream().listen(
      _onEvent,
      onError: (Object e) {
        addLog('error', 'event channel: $e');
      },
    );
  }

  static const _method = MethodChannel('io.yotavpn/core');
  static const _events = EventChannel('io.yotavpn/core/events');
  StreamSubscription<dynamic>? _sub;

  void _onEvent(dynamic event) {
    if (event is! Map) return;
    switch (event['type']) {
      case 'status':
        setStatus(parseCoreStatus(event['value'] as String? ?? 'stopped'));
        break;
      case 'log':
        addLog(event['level'] as String? ?? 'info', event['message'] as String? ?? '');
        break;
    }
  }

  @override
  Future<void> start(String configJson) async {
    setStatus(CoreStatus.starting);
    try {
      // Shows the system VPN consent dialog on first use.
      final granted = await _method.invokeMethod<bool>('prepare') ?? false;
      if (!granted) throw StateError('Разрешение на VPN не выдано');
      await _method.invokeMethod<void>('start', {'config': configJson});
    } catch (e) {
      setStatus(CoreStatus.error);
      addLog('error', '$e');
      rethrow;
    }
  }

  @override
  Future<void> stop() async {
    setStatus(CoreStatus.stopping);
    await _method.invokeMethod<void>('stop');
  }

  @override
  Future<String> version() async => await _method.invokeMethod<String>('version') ?? '?';

  @override
  Future<void> dispose() async {
    await _sub?.cancel();
    await super.dispose();
  }
}
