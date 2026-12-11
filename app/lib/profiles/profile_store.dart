import 'dart:convert';

import 'package:shared_preferences/shared_preferences.dart';

import '../config/app_settings.dart';
import 'profile.dart';

/// Persists profiles, the selected profile and settings in shared_preferences.
class ProfileStore {
  static const _kProfiles = 'profiles.v1';
  static const _kSelected = 'selected.v1';
  static const _kSettings = 'settings.v1';

  Future<List<Profile>> loadProfiles() async {
    final prefs = await SharedPreferences.getInstance();
    final raw = prefs.getString(_kProfiles);
    if (raw == null) return [];
    final list = jsonDecode(raw) as List;
    return list.map((e) => Profile.fromJson(e as Map<String, dynamic>)).toList();
  }

  Future<void> saveProfiles(List<Profile> profiles) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(_kProfiles, jsonEncode(profiles.map((p) => p.toJson()).toList()));
  }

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
