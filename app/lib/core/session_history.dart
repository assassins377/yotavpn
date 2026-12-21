import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../profiles/profile.dart';

class SessionEntry {
  const SessionEntry(
    this.start,
    this.seconds,
    this.protocol,
    this.tun,
    this.down,
    this.up,
  );
  final DateTime start;
  final int seconds;
  final ProfileType protocol;
  final bool tun;
  final int? down;
  final int? up;

  List<Object?> toJson() => [
    start.millisecondsSinceEpoch,
    seconds,
    protocol.name,
    tun,
    down,
    up,
  ];
  factory SessionEntry.decode(List row) {
    if (row.length != 6 ||
        (row[1] as int) < 0 ||
        (row[4] == null) != (row[5] == null) ||
        (row[4] != null && ((row[4] as int) < 0 || (row[5] as int) < 0))) {
      throw const FormatException();
    }
    return SessionEntry(
      DateTime.fromMillisecondsSinceEpoch(row[0] as int),
      row[1] as int,
      ProfileType.values.byName(row[2] as String),
      row[3] as bool,
      row[4] as int?,
      row[5] as int?,
    );
  }
}

/// One bounded list per app instance. No profile identifier, URL, host or secret.
class SessionHistory extends ChangeNotifier {
  static const key = 'sessionHistory.v1';
  static const limit = 50;
  final _items = <SessionEntry>[];
  List<SessionEntry> get entries => List.unmodifiable(_items);
  DateTime? _start;
  ProfileType? _protocol;
  bool _tun = false;
  bool _closed = false;
  bool _persist = false;
  bool get persist => _persist;
  bool _unreadable = false;
  String? _error;
  String? get error => _error;
  Future<void>? _load;
  Future<void> _tail = Future.value();
  Future<void> get flushed => _tail;
  void _changed() {
    if (!_closed) notifyListeners();
  }

  Future<void> load() => _load ??= _read();
  Future<void> _read() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final raw = prefs.get(key);
      if (raw == null) return;
      if (raw is! String || raw.length > 32768) throw const FormatException();
      final rows = jsonDecode(raw) as List;
      if (rows.length > limit) throw const FormatException();
      final saved = rows.map((r) => SessionEntry.decode(r as List)).toList();
      _items.addAll(saved.take(limit - _items.length));
      _persist = true;
    } catch (_) {
      _unreadable = true;
      _error = 'История не прочитана. Сохранение приостановлено до очистки.';
    } finally {
      _changed();
    }
  }

  void begin(DateTime now, ProfileType protocol, bool tun) {
    if (_start != null) return;
    _start = now;
    _protocol = protocol;
    _tun = tun;
  }

  void finish(DateTime now, int? down, int? up) {
    final start = _start;
    if (start == null) return;
    _start = null;
    final seconds = now.difference(start).inSeconds;
    _items.insert(
      0,
      SessionEntry(
        start,
        seconds < 0 ? 0 : seconds,
        _protocol!,
        _tun,
        down,
        up,
      ),
    );
    if (_items.length > limit) _items.removeLast();
    _changed();
    unawaited(_queue());
  }

  Future<void> setPersist(bool value) => _queue(enabled: value);
  Future<void> clear() => _queue(clear: true);

  Future<void> _queue({bool? enabled, bool clear = false}) {
    return _tail = _tail.then((_) async {
      await load();
      if (_unreadable && !clear && enabled != false) return;
      if (enabled != null) _persist = enabled;
      if (clear) _items.clear();
      if (!_persist && enabled == null && !clear) return;
      try {
        final prefs = await SharedPreferences.getInstance();
        final ok = _persist
            ? await prefs.setString(key, jsonEncode(_items))
            : await prefs.remove(key);
        if (!ok) throw StateError('write');
        _error = null;
        _unreadable = false;
      } catch (_) {
        _error =
            'Не удалось изменить историю на устройстве. Повторите попытку.';
      }
      _changed();
    });
  }

  @override
  void dispose() {
    _closed = true;
    super.dispose();
  }
}
