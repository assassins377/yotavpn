import 'package:flutter/foundation.dart';

import '../core/core_service.dart';
import '../profiles/link_parser.dart';
import '../profiles/profile.dart';
import '../profiles/profile_store.dart';
import 'logs_controller.dart';
import 'mutation_gate.dart';

/// Raised when a change is refused because the stored data could not be loaded
/// (saving would overwrite it).
class ProfilesUnavailableException extends ProfileStorageException {
  const ProfilesUnavailableException(super.message);
}

/// Profiles, the selection, and the secure-storage warning.
class ProfilesController extends ChangeNotifier {
  ProfilesController({
    required this.store,
    required this.gate,
    required this.logs,
    required this.isDisposed,
  });

  final ProfileStore store;
  final MutationGate gate;
  final LogsController logs;
  final bool Function() isDisposed;

  List<Profile> profiles = [];
  String? selectedId;
  bool isLoadingProfiles = false;
  String? profilesLoadError;
  String? _loggedWarning;

  bool get hasProfilesLoadError => profilesLoadError != null;
  String? get storageWarning => store.warning;
  String? get saveWarning => store.saveWarning;

  Profile? get selected {
    for (final profile in profiles) {
      if (profile.id == selectedId) return profile;
    }
    return profiles.isEmpty ? null : profiles.first;
  }

  void beginLoading() => isLoadingProfiles = true;

  void finishLoading() => isLoadingProfiles = false;

  void useLoadedProfiles(List<Profile> value) {
    profiles = value;
    profilesLoadError = null;
  }

  void failProfiles(Object error) => profilesLoadError = '$error';

  void useSelected(String? id) => selectedId = id;

  void publish() {
    if (!isDisposed()) notifyListeners();
  }

  void syncWarning() {
    final warning = store.warning;
    if (warning != null && warning != _loggedWarning) {
      logs.add(CoreLogLine('warn', warning));
    }
    _loggedWarning = warning;
  }

  void requireLoaded() {
    final error = profilesLoadError;
    if (error != null) {
      throw ProfilesUnavailableException(
        'Профили не загружены, изменения отключены: $error',
      );
    }
  }

  /// Imports links / subscription text. Returns the parse result for UI feedback.
  /// Throws [ProfileStorageException] if the data could not be loaded or saved.
  Future<ParseResult> importText(String text) => gate.run(() async {
    requireLoaded();
    final result = parseMany(text);
    if (result.profiles.isNotEmpty) {
      await _saveProfiles([
        ...profiles,
        ...result.profiles,
      ], nextSelection: selectedId ?? result.profiles.first.id);
    }
    return result;
  });

  Future<void> deleteProfile(String id) => gate.run(() async {
    requireLoaded();
    final next = profiles
        .where((profile) => profile.id != id)
        .map(
          (profile) => profile.detourId == id
              ? profile.copyWith(clearDetour: true)
              : profile,
        )
        .toList();
    await _saveProfiles(
      next,
      nextSelection: selectedId == id ? next.firstOrNull?.id : selectedId,
    );
  });

  Future<void> setDetour(String id, String? detourId) => gate.run(() async {
    requireLoaded();
    final next = profiles
        .map(
          (profile) => profile.id == id
              ? profile.copyWith(
                  detourId: detourId,
                  clearDetour: detourId == null,
                )
              : profile,
        )
        .toList();
    await _saveProfiles(next, nextSelection: selectedId);
  });

  Future<void> select(String id) => gate.run(() async {
    requireLoaded();
    await _saveSelectedId(id);
    publish();
  });

  /// Replaces the saved list after a subscription refresh or deletion.
  Future<void> replaceSaved(List<Profile> next) => _saveProfiles(
    next,
    nextSelection: next.any((profile) => profile.id == selectedId)
        ? selectedId
        : next.firstOrNull?.id,
  );

  Future<void> _saveSelectedId(String? id) async {
    await store.saveSelectedId(id);
    selectedId = id;
  }

  /// Writes the list first. A failed selection write keeps the new list and
  /// reports that the server choice was not stored.
  Future<void> _saveProfiles(
    List<Profile> next, {
    required String? nextSelection,
  }) async {
    await store.saveProfiles(next);
    profiles = next;
    syncWarning();
    try {
      if (nextSelection != selectedId) await _saveSelectedId(nextSelection);
    } on ProfileStorageException {
      throw const ProfileStorageException(
        'Список профилей сохранён. Не удалось сохранить выбор сервера.',
      );
    } finally {
      publish();
    }
  }
}
