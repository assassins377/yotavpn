import 'dart:async';

import 'package:flutter/services.dart';

import 'core_diagnostics.dart';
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
  int? _diagnosticsPort;
  String? _probeId;

  @override
  Future<int> startProbe(String configJson) async {
    if (_probeId != null) throw const ProbeUnavailable();
    final id = CoreDiagnostics.createSecret();
    _probeId = id;
    try {
      final port = await _method
          .invokeMethod<int>('startProbe', {'id': id, 'config': configJson})
          .timeout(const Duration(seconds: 15));
      if (port == null || port < 1 || port > 65535) throw const ProbeUnavailable();
      return port;
    } catch (_) {
      // Even if startup timed out, queue a token-scoped stop behind it.
      try {
        await stopProbe();
      } catch (_) {
        addLog('warn', 'Не удалось подтвердить остановку проверки.');
      }
      throw const ProbeUnavailable();
    }
  }

  @override
  Future<void> stopProbe() async {
    final id = _probeId;
    if (id == null) return;
    _probeId = null;
    await _method.invokeMethod<void>('stopProbe', {'id': id}).timeout(const Duration(seconds: 5));
  }

  @override
  int? get diagnosticsPort => currentStatus == CoreStatus.running ? _diagnosticsPort : null;

  void _onEvent(dynamic event) {
    if (event is! Map) return;
    switch (event['type']) {
      case 'status':
        final next = parseCoreStatus(event['value'] as String? ?? 'stopped');
        final port = event['diagnosticsPort'];
        _diagnosticsPort = next == CoreStatus.running && port is int && port > 0 && port <= 65535 ? port : null;
        setStatus(next);
        break;
      case 'log':
        addLog(event['level'] as String? ?? 'info', event['message'] as String? ?? '');
        break;
    }
  }

  @override
  Future<void> start(String configJson) => _start(configJson, automatic: false);

  @override
  Future<void> reconnect(String configJson) => _start(configJson, automatic: true);

  Future<void> _start(String configJson, {required bool automatic}) async {
    setStatus(CoreStatus.starting);
    try {
      if (!automatic) {
        final granted = await _method.invokeMethod<bool>('prepare') ?? false;
        if (!granted) throw StateError('Разрешение на VPN не выдано');
      }
      await _method.invokeMethod<void>('start', {'config': configJson, if (automatic) 'automatic': true});
    } catch (e) {
      setStatus(CoreStatus.error);
      if (e is PlatformException && e.code == 'VPN_PERMISSION_REQUIRED') {
        throw const VpnPermissionRequired();
      }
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
