import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'releases.dart';

/// One check shared by the foreground timer and the updates dialog.
/// Only the version hint survives a restart. Download metadata always comes from GitHub.
class UpdateController extends ChangeNotifier {
  UpdateController({
    DateTime Function()? clock,
    ReleaseClient Function()? client,
  }) : _clock = clock ?? DateTime.now,
       createClient = client ?? ReleaseClient.new;

  static const _key = 'appUpdates.v1';
  static const _interval = Duration(days: 1);
  final DateTime Function() _clock;
  final ReleaseClient Function() createClient;
  SharedPreferences? _prefs;
  Future<void>? _loading;
  ReleaseClient? _request;
  Timer? _timer;
  bool _closed = false;
  bool _foreground = false;
  bool _saving = false;
  DateTime? _lastAttempt;

  bool automatic = true;
  UpdateChannel channel = UpdateChannel.preview;
  Release? release;
  String? availableVersion;
  String? error;
  bool checked = false;
  bool get checking => _request != null;
  bool get busy => checking || _saving;
  bool get ready => _prefs != null;
  void Function(String)? onAvailable;

  Future<void> load() => _loading ??= _load();

  Future<void> _load() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final raw = prefs.getString(_key);
      if (raw != null) {
        final data = jsonDecode(raw) as Map<String, dynamic>;
        automatic = data['automatic'] as bool;
        channel = UpdateChannel.values.byName(data['channel'] as String);
        final last = data['attempt'] as int?;
        if (last != null) {
          _lastAttempt = DateTime.fromMillisecondsSinceEpoch(last);
        }
        final v = data['available'] as String?;
        if (v != null &&
            RegExp(r'^\d{1,6}\.\d{1,6}\.\d{1,6}$').hasMatch(v) &&
            compareVersions(v, appVersion) > 0) {
          availableVersion = v;
        }
      }
      _prefs = prefs;
    } catch (_) {
      automatic = false;
      error = 'Не удалось прочитать настройки обновлений. Доступна ручная проверка.';
    }
    if (!_closed) notifyListeners();
  }

  Future<bool> _save({bool? enabled, UpdateChannel? selected}) async {
    final reset = selected != null && selected != channel;
    final prefs = _prefs;
    if (prefs == null) return false;
    try {
      if (await prefs.setString(
        _key,
        jsonEncode({
          'automatic': enabled ?? automatic,
          'channel': (selected ?? channel).name,
          'attempt': reset ? null : _lastAttempt?.millisecondsSinceEpoch,
          'available': reset ? null : availableVersion,
        }),
      )) {
        return true;
      }
    } catch (_) {
      // A failed write must not appear to persist a new preference.
    }
    try {
      await prefs.reload();
    } catch (_) {}
    error = 'Не удалось сохранить настройки обновлений.';
    return false;
  }

  Future<void> configure({bool? enabled, UpdateChannel? selected}) async {
    if (_closed || busy || !ready) return;
    _saving = true;
    _timer?.cancel();
    error = null;
    notifyListeners();
    if (await _save(enabled: enabled, selected: selected)) {
      automatic = enabled ?? automatic;
      if (selected != null && channel != selected) {
        channel = selected;
        _lastAttempt = null;
        availableVersion = null;
        release = null;
        checked = false;
      }
    }
    _saving = false;
    if (_closed) return;
    notifyListeners();
    await _schedule();
  }

  Future<void> resume() async {
    _foreground = true;
    await load();
    await _schedule();
  }

  void pause() {
    _foreground = false;
    _timer?.cancel();
  }

  Future<void> _schedule() async {
    _timer?.cancel();
    if (_closed || !_foreground || busy || !automatic || !ready) return;
    final last = _lastAttempt;
    final age = last == null ? _interval : _clock().difference(last);
    if (age.isNegative || age >= _interval) {
      await check(manual: false);
    } else {
      _timer = Timer(_interval - age, _schedule);
    }
  }

  Future<void> check({bool manual = true}) async {
    if (busy || _closed) return;
    await load();
    if (busy || _closed || (!manual && (!_foreground || !automatic))) return;
    final client = _request = createClient();
    _timer?.cancel();
    _lastAttempt = _clock();
    error = null;
    release = null;
    checked = false;
    notifyListeners();
    final previous = availableVersion;
    // A restart during a slow request must not trigger a second automatic request.
    await _save();
    if (_closed) return;
    try {
      release = await client
          .check(channel)
          .timeout(const Duration(seconds: 35));
      checked = true;
      availableVersion = release?.newer == true ? release!.version : null;
    } catch (_) {
      error = 'Не удалось проверить обновления. Попробуйте позже.';
    } finally {
      client.close();
    }
    if (_closed) return;
    if (previous != availableVersion) await _save();
    if (_closed) return;
    _request = null;
    notifyListeners();
    if (!manual &&
        _foreground &&
        availableVersion != null &&
        availableVersion != previous) {
      onAvailable?.call(availableVersion!);
    }
    await _schedule();
  }

  @override
  void dispose() {
    _closed = true;
    pause();
    _request?.close();
    onAvailable = null;
    super.dispose();
  }
}
