import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';

import '../config/app_settings.dart';
import '../config/config_generator.dart';
import '../core/core_service.dart';
import '../platform/system_proxy.dart';
import '../profiles/link_parser.dart';
import '../profiles/profile.dart';
import '../profiles/profile_store.dart';

class AppState extends ChangeNotifier {
  AppState({required this.core, ProfileStore? store, SystemProxy? systemProxy})
    : store = store ?? ProfileStore(),
      systemProxy = systemProxy ?? SystemProxy.forPlatform() {
    _statusSub = core.status.listen((s) {
      status = s;
      notifyListeners();
    });
    _logSub = core.logs.listen((l) {
      logs.add(l);
      if (logs.length > maxLogs) logs.removeRange(0, logs.length - maxLogs);
      notifyListeners();
    });
  }

  static const maxLogs = 1000;
  final CoreService core;
  final ProfileStore store;
  final SystemProxy systemProxy;
  final List<CoreLogLine> logs = [];
  List<Profile> profiles = [];
  String? selectedId;
  AppSettings settings = const AppSettings();
  CoreStatus status = CoreStatus.stopped;
  String? lastError;
  late final StreamSubscription<CoreStatus> _statusSub;
  late final StreamSubscription<CoreLogLine> _logSub;

  Profile? get selected {
    for (final p in profiles) {
      if (p.id == selectedId) return p;
    }
    return profiles.isEmpty ? null : profiles.first;
  }

  bool get isActive => status == CoreStatus.running || status == CoreStatus.starting;

  Future<void> load() async {
    profiles = await store.loadProfiles();
    selectedId = await store.loadSelectedId();
    settings = await store.loadSettings();
    notifyListeners();
  }

  /// Imports links / subscription text. Returns the parse result for UI feedback.
  Future<ParseResult> importText(String text) async {
    final result = parseMany(text);
    if (result.profiles.isNotEmpty) {
      profiles = [...profiles, ...result.profiles];
      selectedId ??= result.profiles.first.id;
      await store.saveProfiles(profiles);
      await store.saveSelectedId(selectedId);
      notifyListeners();
    }
    return result;
  }

  Future<void> deleteProfile(String id) async {
    profiles = profiles
        .where((p) => p.id != id)
        .map((p) => p.detourId == id ? p.copyWith(clearDetour: true) : p)
        .toList();
    if (selectedId == id) selectedId = profiles.isEmpty ? null : profiles.first.id;
    await store.saveProfiles(profiles);
    await store.saveSelectedId(selectedId);
    notifyListeners();
  }

  Future<void> setDetour(String id, String? detourId) async {
    profiles = profiles
        .map((p) => p.id == id ? p.copyWith(detourId: detourId, clearDetour: detourId == null) : p)
        .toList();
    await store.saveProfiles(profiles);
    notifyListeners();
  }

  Future<void> select(String id) async {
    selectedId = id;
    await store.saveSelectedId(id);
    notifyListeners();
  }

  Future<void> updateSettings(AppSettings s) async {
    settings = s;
    await store.saveSettings(s);
    notifyListeners();
  }

  bool get _usesSystemProxy =>
      settings.mode == ConnectionMode.systemProxy && !kIsWeb && (Platform.isWindows || Platform.isLinux);

  Future<void> toggle() async {
    lastError = null;
    try {
      if (isActive) {
        await core.stop();
        if (_usesSystemProxy) await systemProxy.disable();
      } else {
        final p = selected;
        if (p == null) throw StateError('Сначала добавьте профиль');
        final json = ConfigGenerator(android: Platform.isAndroid).generateJson(p, settings, all: profiles);
        await core.start(json);
        if (_usesSystemProxy) await systemProxy.enable('127.0.0.1', settings.proxyPort);
      }
    } catch (e) {
      lastError = '$e';
    }
    notifyListeners();
  }

  void clearLogs() {
    logs.clear();
    notifyListeners();
  }

  @override
  void dispose() {
    _statusSub.cancel();
    _logSub.cancel();
    super.dispose();
  }
}
