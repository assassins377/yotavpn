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

  List<Profile> _profiles = [];
  bool _statsApplied = false;
  List<Profile> get profiles => _profiles;

  set profiles(List<Profile> value) {
    _profiles = value;
    // A replacement may change credentials anywhere in a detour chain.
    _statsApplied = false;
  }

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

  void useLoadedProfiles(List<Profile> value, {bool statsApplied = false}) {
    _profiles = value;
    _statsApplied = statsApplied;
    profilesLoadError = null;
  }

  /// Shows measured fields without rewriting the stored profile catalog.
  void showMeasured(Set<String> changed, Profile Function(Profile) apply) {
    _profiles = [
      for (final profile in _profiles)
        if (!_statsApplied || changed.contains(profile.id)) apply(profile) else profile,
    ];
    _statsApplied = true;
    publish();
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

  Future<void> updateProfile(
    String id, {
    String? name,
    String? customGroup,
    bool? favorite,
    int? delayMs,
    bool clearDelay = false,
    DateTime? checkedAt,
    bool clearCheckedAt = false,
    DateTime? connectedAt,
    bool clearConnectedAt = false,
    int? consecutiveErrors,
  }) => gate.run(() async {
    requireLoaded();
    final next = [
      for (final profile in profiles)
        if (profile.id != id)
          profile
        else
          profile.copyWith(
            name: name,
            importedName: name != null && name != profile.name && profile.subscriptionId != null && profile.importedName == null
                ? profile.name
                : null,
            customGroup: customGroup,
            favorite: favorite,
            delayMs: delayMs,
            clearDelay: clearDelay,
            checkedAt: checkedAt,
            clearCheckedAt: clearCheckedAt,
            connectedAt: connectedAt,
            clearConnectedAt: clearConnectedAt,
            consecutiveErrors: consecutiveErrors,
          ),
    ];
    await _saveProfiles(next, nextSelection: selectedId);
  });

  /// Independent copy. It leaves the subscription, so a later refresh cannot
  /// delete it or merge it back.
  Future<void> copyProfile(String id) => gate.run(() async {
    requireLoaded();
    final source = profiles.where((profile) => profile.id == id).firstOrNull;
    if (source == null) return;
    final copy = Profile.fromJson(source.toJson()..['id'] = Profile.newId()..['name'] = _copyName(source.name))
        .copyWith(clearSubscription: true, clearDetour: true);
    await _saveProfiles([...profiles, copy], nextSelection: selectedId);
  });

  Future<void> deleteProfiles(Iterable<String> ids) => gate.run(() async {
    requireLoaded();
    final drop = ids.toSet();
    if (drop.isEmpty) return;
    final next = profiles
        .where((profile) => !drop.contains(profile.id))
        .map(
          (profile) => profile.detourId != null && drop.contains(profile.detourId)
              ? profile.copyWith(clearDetour: true)
              : profile,
        )
        .toList();
    await _saveProfiles(
      next,
      nextSelection: drop.contains(selectedId) ? next.firstOrNull?.id : selectedId,
    );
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
    // A subscription refresh can remove the row while a selection is queued.
    if (!profiles.any((profile) => profile.id == id)) return;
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

  String _copyName(String name) {
    final base = name.trim().isEmpty ? 'Профиль' : name.trim();
    final next = '$base (копия)';
    return next.length > 120 ? next.substring(0, 120) : next;
  }

  /// Writes the list first. A failed selection write keeps the new list and
  /// reports that the server choice was not stored.
  Future<void> _saveProfiles(
    List<Profile> next, {
    required String? nextSelection,
  }) async {
    try {
      await store.saveProfiles(next);
    } on ProfileStorageException {
      syncWarning();
      publish();
      rethrow;
    }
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
