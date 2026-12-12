import 'dart:convert';

import 'package:shared_preferences/shared_preferences.dart';

import '../config/app_settings.dart';
import 'profile.dart';
import 'secret_store.dart';
import 'subscription.dart';

/// Persists profiles, the selected profile and settings.
///
/// Profile metadata lives in shared_preferences WITHOUT credentials; `uuid`,
/// `password` and `obfsPassword` live in the [SecretStore] (platform secure
/// storage), one JSON entry per profile under [secretKey].
class ProfileStore {
  ProfileStore({SecretStore? secrets}) : secrets = secrets ?? PlatformSecretStore();

  static const _kProfiles = 'profiles.v1';
  static const _kSelected = 'selected.v1';
  static const _kSettings = 'settings.v1';
  static const _kSubscriptions = 'subscriptions.v1';

  final SecretStore secrets;

  /// Profiles whose credentials could not be read from the secret store; their
  /// stored credentials must not be deleted just because memory has none.
  final Set<String> _unhydrated = {};

  /// Legacy profiles whose plaintext credentials could not be moved yet.
  final Set<String> _legacyPending = {};
  String _loadError = '';

  /// Set by the last save when credentials had to stay unencrypted in prefs.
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
    final prefs = await SharedPreferences.getInstance();
    final raw = prefs.getString(_kSubscriptions);
    if (raw == null) return [];
    return (jsonDecode(raw) as List).cast<Map<String, dynamic>>().map(ProfileSubscription.fromJson).toList();
  }

  Future<void> saveSubscriptions(List<ProfileSubscription> subscriptions) async {
    final prefs = await SharedPreferences.getInstance();
    await _saveString(prefs, _kSubscriptions, jsonEncode(subscriptions.map((item) => item.toJson()).toList()));
  }

  String _subscriptionKey(String id) => 'yotavpn.subscription.url.$id';

  Future<String?> readSubscriptionUrl(String id) => secrets.read(_subscriptionKey(id));

  Future<void> writeSubscriptionUrl(String id, String url) => secrets.write(_subscriptionKey(id), url);

  Future<void> deleteSubscriptionUrl(String id) => secrets.delete(_subscriptionKey(id));

  Future<void> _saveString(SharedPreferences prefs, String key, String value) async {
    if (!await prefs.setString(key, value)) {
      await prefs.reload();
      throw StateError('Не удалось сохранить данные приложения.');
    }
  }

  Future<List<Profile>> loadProfiles() async {
    final prefs = await SharedPreferences.getInstance();
    final raw = prefs.getString(_kProfiles);
    saveWarning = null;
    _unhydrated.clear();
    _legacyPending.clear();
    _loadError = '';
    if (raw == null) return [];
    final list = (jsonDecode(raw) as List).cast<Map<String, dynamic>>();
    final profiles = <Profile>[];
    final legacy = <Profile>[];
    for (final json in list) {
      var p = Profile.fromJson(json);
      if (p.hasSecrets) {
        legacy.add(p); // plaintext credentials from v0.1.6 or earlier
      } else {
        try {
          final stored = await secrets.read(secretKey(p.id));
          if (stored != null && stored.isNotEmpty) {
            p = p.withSecrets(jsonDecode(stored) as Map<String, dynamic>);
          }
        } catch (e) {
          _unhydrated.add(p.id);
          _loadError = _brief(e);
        }
      }
      profiles.add(p);
    }
    if (legacy.isNotEmpty) await _migrate(legacy, profiles);
    return profiles;
  }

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
  }

  Future<void> saveProfiles(List<Profile> profiles) async {
    final prefs = await SharedPreferences.getInstance();
    final previousIds = _storedIds(prefs.getString(_kProfiles));
    final currentIds = profiles.map((p) => p.id).toSet();
    saveWarning = null;
    final inline = <String>{}; // profiles whose credentials stay in prefs (storage broken)

    // 1) credentials first
    for (final p in profiles) {
      try {
        if (p.hasSecrets) {
          await secrets.write(secretKey(p.id), jsonEncode(p.secretsJson()));
          _unhydrated.remove(p.id);
          _legacyPending.remove(p.id);
        } else if (!_unhydrated.contains(p.id)) {
          await secrets.delete(secretKey(p.id));
        }
      } catch (e) {
        if (p.hasSecrets) inline.add(p.id);
        saveWarning = 'Защищённое хранилище недоступно, пароли сохранены без шифрования: ${_brief(e)}';
      }
    }
    // 2) then metadata (without credentials, except the degraded case above)
    await _saveString(
      prefs,
      _kProfiles,
      jsonEncode(profiles.map((p) => inline.contains(p.id) ? p.toJson() : p.toPublicJson()).toList()),
    );
    // 3) finally forget credentials of deleted profiles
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

  Future<void> _writePublic(List<Profile> profiles) async {
    final prefs = await SharedPreferences.getInstance();
    await _saveString(prefs, _kProfiles, jsonEncode(profiles.map((p) => p.toPublicJson()).toList()));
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

  Future<String?> loadSelectedId() async => (await SharedPreferences.getInstance()).getString(_kSelected);

  Future<void> saveSelectedId(String? id) async {
    final prefs = await SharedPreferences.getInstance();
    if (id == null) {
      await prefs.remove(_kSelected);
    } else {
      await prefs.setString(_kSelected, id);
    }
  }

  Future<AppSettings> loadSettings() async {
    final raw = (await SharedPreferences.getInstance()).getString(_kSettings);
    if (raw == null) return const AppSettings();
    return AppSettings.fromJson(jsonDecode(raw) as Map<String, dynamic>);
  }

  Future<void> saveSettings(AppSettings s) async {
    await (await SharedPreferences.getInstance()).setString(_kSettings, jsonEncode(s.toJson()));
  }
}
