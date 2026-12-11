import 'core_service.dart';

/// Used when the native desktop core (yotacore.dll / libyotacore.so) cannot be
/// loaded, or the platform has no core. It never reports `running`: start()
/// fails with «Не удалось загрузить ядро …», so the UI shows an error instead
/// of a fake connection (and the system proxy is never enabled).
class UnavailableCoreService extends CoreServiceBase {
  UnavailableCoreService(this.reason);
  final String reason;

  String get message => 'Не удалось загрузить ядро: $reason';

  @override
  Future<void> start(String configJson) async {
    setStatus(CoreStatus.error);
    addLog('error', message);
    throw StateError(message);
  }

  @override
  Future<void> stop() async {
    setStatus(CoreStatus.error);
  }

  @override
  Future<String> version() async => 'ядро недоступно';
}
