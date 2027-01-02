import 'dart:convert';

import 'package:shared_preferences/shared_preferences.dart';

import '../config/app_settings.dart';
import 'profile.dart';
import 'secret_store.dart';
import 'profile_stats.dart';
import 'subscription.dart';

class ProfileStorageException implements Exception {
  const ProfileStorageException(this.message);

  final String message;

  @override
  String toString() => message;
}

/// Persists profiles, the selected profile and settings.
///
/// Profile metadata lives in shared_preferences WITHOUT credentials; `uuid`,
/// `password` and `obfsPassword` live in the [SecretStore] (platform secure
/// storage), one JSON entry per profile under [secretKey].
class ProfileStore {
  ProfileStore({SecretStore? secrets, Future<SharedPreferences> Function()? loadPreferences})
    : secrets = secrets ?? platformSecretStore(),
      _loadPreferences = loadPreferences ?? SharedPreferences.getInstance;

  static const _kProfiles = 'profiles.v1';
  static const _kSelected = 'selected.v1';
  static const _kSettings = 'settings.v1';
  static const _kSubscriptions = 'subscriptions.v1';
  static const _kStats = 'profile-stats.v1';
  static const _writeError = ProfileStorageException('Не удалось сохранить данные приложения.');

  final SecretStore secrets;
  final Future<SharedPreferences> Function() _loadPreferences;

  /// Profiles whose credentials could not be read from the secret store; their
  /// stored credentials must not be deleted just because memory has none.
  final Set<String> _unhydrated = {};

  /// Legacy profiles whose plaintext credentials could not be moved yet.
  final Set<String> _legacyPending = {};
  String _loadError = '';

  // Snapshot of the credentials read or committed in this session. Values
  // reference the same immutable strings as the in-memory profiles.
  final _secured = <String, ProfileCredentials>{};

  /// A failed secure write blocks the change. Never fall back to plaintext.
  String? saveWarning;

  /// Persists while profiles are in memory without their credentials (read
  /// failed) or still hold plaintext legacy credentials. Saving ANOTHER
  /// profile does not clear it; a successful reload, deleting the affected
  /// profiles or saving their credentials does.
  String? get loadWarning {
    if (_unhydrated.isNotEmpty) return 'Защищённое хранилище недоступно, пароли не прочитаны: $_loadError';
    if (_legacyPending.isNotEmpty) {
      return 'Защищённое хранилище недоступно, пароли пока остаются в настройках приложения: $_loadError';
    }
    return null;
  }

  /// Everything the user must know about secure storage right now (load and
  /// save problems combined), or null.
  String? get warning {
    final all = [loadWarning, saveWarning].whereType<String>();
    return all.isEmpty ? null : all.join('\n');
  }

  static String secretKey(String profileId) => 'yotavpn.profile.secrets.$profileId';

  Future<List<ProfileSubscription>> loadSubscriptions() async {
    final prefs = await _loadPreferences();
    final raw = prefs.getString(_kSubscriptions);
    if (raw == null) return [];
    return (jsonDecode(raw) as List).cast<Map<String, dynamic>>().map(ProfileSubscription.fromJson).toList();
  }

  Future<Map<String, ProfileStat>> loadStats() async {
    try {
      final prefs = await _loadPreferences();
      final raw = prefs.getString(_kStats);
      if (raw == null || raw.isEmpty) return {};
      return statsFromJson(jsonDecode(raw));
    } catch (_) {
      return {};
    }
  }

  /// One write for the whole compact map. Profile secrets are not part of it.
  Future<void> saveStats(Map<String, ProfileStat> stats) async {
    final prefs = await _preferencesForWrite();
    await _saveString(prefs, _kStats, jsonEncode(statsToJson(stats)));
  }

  Future<void> saveSubscriptions(List<ProfileSubscription> subscriptions) async {
    final prefs = await _preferencesForWrite();
    await _saveString(prefs, _kSubscriptions, jsonEncode(subscriptions.map((item) => item.toJson()).toList()));
  }

  String _subscriptionKey(String id) => 'yotavpn.subscription.url.$id';

  Future<String?> readSubscriptionUrl(String id) => secrets.read(_subscriptionKey(id));

  Future<void> writeSubscriptionUrl(String id, String url) => secrets.write(_subscriptionKey(id), url);

  Future<void> deleteSubscriptionUrl(String id) => secrets.delete(_subscriptionKey(id));

  Future<SharedPreferences> _preferencesForWrite() async {
    try {
      return await _loadPreferences();
    } catch (_) {
      throw _writeError;
    }
  }

  Future<void> _saveString(SharedPreferences prefs, String key, String value) =>
      _writePreference(prefs, () => prefs.setString(key, value));

  Future<void> _writePreference(SharedPreferences prefs, Future<bool> Function() write) async {
    try {
      if (await write()) return;
    } catch (_) {
      // A platform write can throw after SharedPreferences has updated its cache.
    }
    try {
      await prefs.reload();
    } catch (_) {
      // Report the write failure even if the storage is still unavailable.
    }
    throw _writeError;
  }

  Future<List<Profile>> loadProfiles() async {
    final prefs = await _loadPreferences();
    final raw = prefs.getString(_kProfiles);
    saveWarning = null;
    _secured.clear();
    _unhydrated.clear();
    _legacyPending.clear();
    _loadError = '';
    if (raw == null) return [];
    // Release the decoded JSON maps before the first platform store await.
    final profiles = _decodeProfiles(raw);
    final legacy = <Profile>[];
    Map<String, String>? batch;
    final backend = secrets;
    if (backend is BatchSecretStore) {
      final keys = profiles.where((p) => !p.hasSecrets).map((p) => secretKey(p.id));
      if (keys.take(2).length == 2) {
        try {
          batch = await backend.readMany(keys);
        } catch (error) {
          // A locked keyring is not an empty keyring. Preserve the same
          // write protection as a failed individual read, without retrying
          // the locked store for every profile.
          _loadError = _brief(error);
          for (final p in profiles) {
            if (!p.hasSecrets) _unhydrated.add(p.id);
          }
          batch = const {};
        }
      }
    }
    for (var i = 0; i < profiles.length; i++) {
      var p = profiles[i];
      if (p.hasSecrets) {
        legacy.add(p); // Earlier versions also used plaintext on keyring failure.
      } else if (!_unhydrated.contains(p.id)) {
        try {
          final key = secretKey(p.id);
          final stored = batch == null ? await secrets.read(key) : batch[key];
          if (stored != null && stored.isNotEmpty) {
            p = p.withSecrets(jsonDecode(stored) as Map<String, dynamic>);
          }
          _secured[p.id] = p.credentials;
        } catch (e) {
          _unhydrated.add(p.id);
          _loadError = _brief(e);
        }
      }
      profiles[i] = p;
    }
    if (legacy.isNotEmpty) await _migrate(legacy, profiles);
    return profiles;
  }

  static List<Profile> _decodeProfiles(String raw) => [
    for (final item in jsonDecode(raw) as List) Profile.fromJson(item as Map<String, dynamic>),
  ];

  /// Moves inline credentials into the secret store. Writes to the secret
  /// store first and rewrites shared_preferences only after every write
  /// succeeded, so a failing secure storage never loses credentials.
  Future<void> _migrate(List<Profile> legacy, List<Profile> all) async {
    try {
      for (final p in legacy) {
        await secrets.write(secretKey(p.id), jsonEncode(p.secretsJson()));
      }
    } catch (e) {
      _legacyPending.addAll(legacy.map((p) => p.id));
      _loadError = _brief(e);
      return;
    }
    await _writePublic(all);
    for (final p in legacy) {
      _secured[p.id] = p.credentials;
    }
  }

  Future<void> saveProfiles(List<Profile> profiles) async {
    final prefs = await _preferencesForWrite();
    final previousIds = _storedIds(prefs.getString(_kProfiles));
    final currentIds = profiles.map((p) => p.id).toSet();
    final changed = <String, ProfileCredentials>{};
    final undo = <String, String?>{};
    try {
      for (final p in profiles) {
        if (!p.hasSecrets && _unhydrated.contains(p.id)) continue;
        final before = _secured[p.id];
        final after = p.credentials;
        if (before == after) continue;
        final key = secretKey(p.id);
        final old = before != null
            ? (before.isEmpty ? null : jsonEncode(before.toJson()))
            : previousIds.contains(p.id) ? await secrets.read(key) : null;
        // The platform may report a failure after committing the change.
        undo[p.id] = old;
        if (!after.isEmpty) {
          await secrets.write(key, jsonEncode(after.toJson()));
        } else if (old != null) {
          await secrets.delete(key);
        }
        changed[p.id] = after;
      }
      await _writePublic(profiles, prefs);
    } catch (error) {
      // If the metadata or a later secret failed, undo earlier writes. An
      // unavailable platform store can fail during reversal as well.
      var restored = true;
      for (final entry in undo.entries) {
        final key = secretKey(entry.key);
        try {
          if (await secrets.read(key) == entry.value) continue;
        } catch (_) {
          // A read failure must not prevent attempting the rollback.
        }
        try {
          if (entry.value == null) {
            await secrets.delete(key);
          } else {
            await secrets.write(key, entry.value!);
          }
        } catch (_) {
          _secured.remove(entry.key);
          restored = false;
        }
      }
      if (!restored) {
        saveWarning = 'Не удалось восстановить все данные. Проверьте защищённое хранилище и заново откройте приложение.';
        throw ProfileStorageException(saveWarning!);
      }
      if (error is ProfileStorageException) rethrow;
      saveWarning = 'Изменения не сохранены. Разблокируйте защищённое хранилище и повторите попытку.';
      throw ProfileStorageException(saveWarning!);
    }
    saveWarning = null;
    _secured.addAll(changed);
    _secured.removeWhere((id, _) => !currentIds.contains(id));
    _unhydrated.removeAll(changed.keys);
    _legacyPending.removeAll(changed.keys);
    // Deleted profiles are unreachable only after committing the catalogue.
    for (final id in previousIds.difference(currentIds)) {
      _unhydrated.remove(id);
      _legacyPending.remove(id);
      try {
        await secrets.delete(secretKey(id));
      } catch (_) {
        // The profile is gone from the list; a leftover entry is harmless and unreachable.
      }
    }
  }

  Future<void> _writePublic(List<Profile> profiles, [SharedPreferences? preferences]) async {
    final prefs = preferences ?? await _preferencesForWrite();
    // Encode one public map at a time. Never use Profile.toJson here.
    final raw = jsonEncode(profiles, toEncodable: (item) => (item as Profile).toPublicJson());
    await _saveString(prefs, _kProfiles, raw);
  }

  static Set<String> _storedIds(String? raw) {
    if (raw == null) return {};
    try {
      return (jsonDecode(raw) as List).map((e) => (e as Map)['id'] as String).toSet();
    } catch (_) {
      return {};
    }
  }

  /// Short error text without anything sensitive.
  static String _brief(Object e) => e.runtimeType.toString();

  Future<String?> loadSelectedId() async => (await _loadPreferences()).getString(_kSelected);

  Future<void> saveSelectedId(String? id) async {
    final prefs = await _preferencesForWrite();
    if (id == null) {
      await _writePreference(prefs, () => prefs.remove(_kSelected));
    } else {
      await _saveString(prefs, _kSelected, id);
    }
  }

  Future<AppSettings> loadSettings() async {
    final raw = (await _loadPreferences()).getString(_kSettings);
    if (raw == null) return const AppSettings();
    return AppSettings.fromJson(jsonDecode(raw) as Map<String, dynamic>);
  }

  Future<void> saveSettings(AppSettings s) async {
    final prefs = await _preferencesForWrite();
    await _saveString(prefs, _kSettings, jsonEncode(s.toJson()));
  }
}
