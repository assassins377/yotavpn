import 'dart:convert';

import 'package:shared_preferences/shared_preferences.dart';

import '../config/app_settings.dart';

/// Profile and settings of a tunnel the service may still be holding.
///
/// The diagnostics secret is the local Clash API token, not a profile password.
class StoredSession {
  const StoredSession({
    required this.profileId,
    required this.settings,
    this.diagnosticsSecret,
  });

  final String profileId;
  final AppSettings settings;
  final String? diagnosticsSecret;
}

/// Remembers the last successful connection so a new window can show a tunnel
/// the daemon kept after the previous window died.
class SessionMemory {
  SessionMemory({Future<SharedPreferences> Function()? preferences})
    : _preferences = preferences ?? SharedPreferences.getInstance;

  static const key = 'yotavpn.session.v1';

  final Future<SharedPreferences> Function() _preferences;

  Future<void> save(StoredSession session) async {
    try {
      final prefs = await _preferences();
      await prefs.setString(
        key,
        jsonEncode({
          'profileId': session.profileId,
          'settings': session.settings.toJson(),
          if (session.diagnosticsSecret != null)
            'diagnosticsSecret': session.diagnosticsSecret,
        }),
      );
    } catch (_) {}
  }

  Future<StoredSession?> load() async {
    try {
      final raw = (await _preferences()).getString(key);
      if (raw == null || raw.isEmpty) return null;
      final data = jsonDecode(raw);
      if (data is! Map) return null;
      final id = data['profileId'];
      final settings = data['settings'];
      if (id is! String || id.isEmpty || settings is! Map) return null;
      final secret = data['diagnosticsSecret'];
      return StoredSession(
        profileId: id,
        settings: AppSettings.fromJson(Map<String, dynamic>.from(settings)),
        diagnosticsSecret: secret is String && secret.isNotEmpty
            ? secret
            : null,
      );
    } catch (_) {
      return null;
    }
  }

  Future<void> clear() async {
    try {
      await (await _preferences()).remove(key);
    } catch (_) {}
  }
}
