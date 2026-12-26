import 'dart:io';

import 'package:flutter/foundation.dart';

import '../config/app_settings.dart';
import '../core/core_service.dart';
import 'system_proxy.dart';

enum _ProxyState { idle, rollbackPending, applied }

/// Owns the system proxy for a connection. The caller serializes apply/restore
/// with changes to the core, so the proxy always uses the session's own port.
class ProxyController {
  ProxyController(this._proxy, {required bool isAndroid, required this._onLog})
    : _supported = !isAndroid && !kIsWeb && (Platform.isWindows || Platform.isLinux);

  final SystemProxy _proxy;
  final bool _supported;
  final void Function(CoreLogLine) _onLog;
  Future<void>? _startupRecovery;
  // A failed enable can need rollback without ever owning a live session.
  _ProxyState _state = _ProxyState.idle;
  bool get applied => _state == _ProxyState.applied;

  Future<void> recoverStale() => _startupRecovery ??= _recoverStale().whenComplete(() {
    _startupRecovery = null;
  });

  Future<void> _recoverStale() async {
    try {
      if (await _proxy.recoverStale()) {
        _onLog(
          CoreLogLine('warn', 'Восстановлены настройки системного прокси, оставшиеся после некорректного завершения'),
        );
      }
    } catch (error) {
      _state = _ProxyState.rollbackPending;
      _onLog(CoreLogLine('error', 'Не удалось восстановить системный прокси после некорректного завершения: $error'));
    }
  }

  Future<void> apply(AppSettings settings) async {
    if (!_supported || settings.mode != ConnectionMode.systemProxy) {
      await restore();
      return;
    }
    await _startupRecovery;
    // A failed enable can already have changed the OS. Keep responsibility
    // for restoring the snapshot until disable actually succeeds.
    _state = _ProxyState.rollbackPending;
    try {
      await _proxy.enable('127.0.0.1', settings.proxyPort);
      _state = _ProxyState.applied;
    } catch (error) {
      try {
        await restore();
      } catch (rollbackError) {
        _onLog(CoreLogLine('error', 'Откат системного прокси не удался: $rollbackError'));
      }
      throw StateError('Не удалось включить системный прокси: $error');
    }
  }

  Future<void> restore() async {
    await _startupRecovery;
    if (_state == _ProxyState.idle) return;
    _state = _ProxyState.rollbackPending;
    await _proxy.disable();
    _state = _ProxyState.idle;
  }
}
