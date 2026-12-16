import 'package:flutter/foundation.dart';

import '../config/app_settings.dart';
import '../profiles/profile_store.dart';
import 'mutation_gate.dart';
import 'profiles_controller.dart';

/// Stored connection settings. A failed load blocks writes so defaults cannot
/// replace values the app could not read.
class SettingsController extends ChangeNotifier {
  SettingsController({
    required this.store,
    required this.gate,
    required this.isAndroid,
    required this.isDisposed,
    required this.onAutoReconnect,
  });

  final ProfileStore store;
  final MutationGate gate;
  final bool isAndroid;
  final bool Function() isDisposed;
  final void Function(bool enabled) onAutoReconnect;

  AppSettings settings = const AppSettings();
  String? settingsLoadError;

  void useLoaded(AppSettings value) {
    settings = value;
    settingsLoadError = null;
  }

  void failLoad(Object error) => settingsLoadError = '$error';

  void publish() {
    if (!isDisposed()) notifyListeners();
  }

  /// Applies [update] to the current settings once loading is done, so a change
  /// built before the load finished cannot overwrite loaded values.
  Future<void> update(AppSettings Function(AppSettings current) update) =>
      gate.run(() async {
        final error = settingsLoadError;
        if (error != null) {
          throw ProfilesUnavailableException(
            'Настройки не загружены, изменения отключены: $error',
          );
        }
        final next = update(settings).normalizedFor(android: isAndroid);
        await store.saveSettings(next);
        final recoveryChanged = settings.autoReconnect != next.autoReconnect;
        settings = next;
        if (!isDisposed()) {
          if (recoveryChanged) onAutoReconnect(next.autoReconnect);
          notifyListeners();
        }
      });
}
