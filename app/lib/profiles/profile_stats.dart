import 'dart:convert';

import 'profile.dart';

/// Result of a profile check. [stale] is derived from the clock and is not stored.
/// [checking] and [blocked] are transient and are not stored either.
enum ProfileCheckState {
  unchecked,
  checking,
  available,
  unavailable,
  timeout,
  badConfig,
  offline,
  stale,
  blocked,
}

const checkFreshness = Duration(hours: 6);

/// Compact record. [stamp] is a hash of the connection parameters, never the secret.
class ProfileStat {
  const ProfileStat({
    required this.stamp,
    required this.state,
    required this.startedAt,
    this.delayMs,
    this.checkedAt,
    this.connectedAt,
    this.consecutiveErrors = 0,
  });

  final String stamp;
  final ProfileCheckState state;
  final DateTime startedAt;
  final int? delayMs;
  final DateTime? checkedAt;
  final DateTime? connectedAt;
  final int consecutiveErrors;

  /// Keeps [current] when [incoming] was started before the result already stored.
  static ProfileStat prefer(ProfileStat? current, ProfileStat incoming) {
    if (current == null) return incoming;
    final checked = current.checkedAt;
    final mark = checked != null && checked.isAfter(current.startedAt) ? checked : current.startedAt;
    if (incoming.startedAt.isBefore(mark)) return current;
    return incoming;
  }

  Map<String, dynamic> toJson() => {
    'stamp': stamp,
    'state': state.name,
    'startedAt': startedAt.toUtc().toIso8601String(),
    if (delayMs != null) 'delayMs': delayMs,
    if (checkedAt != null) 'checkedAt': checkedAt!.toUtc().toIso8601String(),
    if (connectedAt != null) 'connectedAt': connectedAt!.toUtc().toIso8601String(),
    if (consecutiveErrors != 0) 'consecutiveErrors': consecutiveErrors,
  };

  factory ProfileStat.fromJson(Map<String, dynamic> json) {
    final named = json['state'] as String?;
    final state = ProfileCheckState.values.where((value) => value.name == named).firstOrNull;
    final started = DateTime.tryParse(json['startedAt'] as String? ?? '') ?? DateTime.utc(1970);
    return ProfileStat(
      stamp: json['stamp'] as String? ?? '',
      state: state == null || state == ProfileCheckState.checking || state == ProfileCheckState.blocked
          ? ProfileCheckState.unchecked
          : state,
      startedAt: started,
      delayMs: _nonNegative(json['delayMs']),
      checkedAt: DateTime.tryParse(json['checkedAt'] as String? ?? ''),
      connectedAt: DateTime.tryParse(json['connectedAt'] as String? ?? ''),
      consecutiveErrors: _nonNegative(json['consecutiveErrors']) ?? 0,
    );
  }
}

int? _nonNegative(Object? value) {
  final parsed = (value as num?)?.toInt();
  if (parsed == null || parsed < 0) return null;
  return parsed;
}

/// Fingerprint of the connection. A rename does not change it. A new password does.
String connectionStamp(Profile profile, {Map<String, Profile> byId = const {}}) {
  // Preserve existing single-server records. A cascade depends on each hop,
  // even when a subscription changes its credentials but keeps its id.
  var key = profile.connectionKey;
  if (profile.detourId != null) {
    final path = [key];
    final seen = {profile.id};
    var id = profile.detourId;
    while (id != null) {
      path.add(id);
      if (!seen.add(id)) break;
      final hop = byId[id];
      if (hop == null) break;
      path.add(hop.connectionKey);
      id = hop.detourId;
    }
    key = jsonEncode(path);
  }
  final bytes = utf8.encode(key);
  var hash = 0xcbf29ce484222325;
  for (final byte in bytes) {
    hash ^= byte;
    hash = (hash * 0x100000001b3) & 0xFFFFFFFFFFFFFFFF;
  }
  return hash.toRadixString(16).padLeft(16, '0');
}

ProfileCheckState effectiveCheckState(Profile profile, ProfileStat? stat, DateTime now, {bool checking = false, Map<String, Profile> byId = const {}}) {
  if (checking) return ProfileCheckState.checking;
  // A changed password, port or transport must not keep the previous verdict.
  if (stat != null && stat.stamp != connectionStamp(profile, byId: byId)) return ProfileCheckState.unchecked;
  final state =
      stat?.state ??
      (profile.delayMs != null && profile.checkedAt != null ? ProfileCheckState.available : ProfileCheckState.unchecked);
  if (state == ProfileCheckState.stale) return ProfileCheckState.stale;
  final checked = stat?.checkedAt ?? profile.checkedAt ?? stat?.connectedAt ?? profile.connectedAt;
  if (state == ProfileCheckState.available) {
    if (checked == null) return ProfileCheckState.stale;
    final age = now.difference(checked);
    // A timestamp in the future means the device clock moved. Do not treat it as fresh.
    if (age.isNegative || age > checkFreshness) return ProfileCheckState.stale;
  }
  return state;
}

/// A successful session. It clears the error streak and does not invent a delay.
ProfileStat recordConnection(Profile profile, ProfileStat? current, DateTime at, {Map<String, Profile> byId = const {}}) {
  final stamp = connectionStamp(profile, byId: byId);
  final base = current != null && current.stamp == stamp ? current : null;
  return ProfileStat(
    stamp: stamp,
    state: base?.state == ProfileCheckState.badConfig ? ProfileCheckState.badConfig : ProfileCheckState.available,
    startedAt: at,
    delayMs: base?.delayMs,
    checkedAt: base?.checkedAt,
    connectedAt: at,
    consecutiveErrors: 0,
  );
}

String checkStateLabel(ProfileCheckState state) => switch (state) {
  ProfileCheckState.unchecked => 'Не проверялся',
  ProfileCheckState.checking => 'Проверяется',
  ProfileCheckState.available => 'Доступен',
  ProfileCheckState.unavailable => 'Недоступен',
  ProfileCheckState.timeout => 'Превышено время ожидания',
  ProfileCheckState.badConfig => 'Ошибка конфигурации',
  ProfileCheckState.offline => 'Нет подключения к интернету',
  ProfileCheckState.stale => 'Результат устарел',
  ProfileCheckState.blocked => 'Туннель занят',
};

/// Applies a finished check. Cancellation, a blocked tunnel and a mismatched
/// connection do not change the stored record.
ProfileStat? nextStat({
  required Profile profile,
  required ProfileStat? current,
  required ProfileCheckState outcome,
  required DateTime startedAt,
  required DateTime finishedAt,
  int? delayMs,
  required String stampAtStart,
  bool confirmedSession = false,
  Map<String, Profile> byId = const {},
}) {
  if (outcome == ProfileCheckState.checking || outcome == ProfileCheckState.blocked) return current;
  if (stampAtStart != connectionStamp(profile, byId: byId)) return current;
  final base = current != null && current.stamp == stampAtStart ? current : null;
  // Only legacy profiles without a stats record can supply their own values.
  final keepDelay = current == null ? profile.delayMs : base?.delayMs;
  final keepConnected = current == null ? profile.connectedAt : base?.connectedAt;
  final errors = current == null ? profile.consecutiveErrors : (base?.consecutiveErrors ?? 0);
  final ProfileStat incoming;
  switch (outcome) {
    case ProfileCheckState.available:
      incoming = ProfileStat(
        stamp: stampAtStart,
        state: ProfileCheckState.available,
        startedAt: startedAt,
        delayMs: delayMs,
        checkedAt: finishedAt,
        connectedAt: confirmedSession ? finishedAt : keepConnected,
      );
    case ProfileCheckState.offline:
      incoming = ProfileStat(
        stamp: stampAtStart,
        state: ProfileCheckState.offline,
        startedAt: startedAt,
        delayMs: keepDelay,
        checkedAt: finishedAt,
        connectedAt: keepConnected,
        consecutiveErrors: errors,
      );
    case ProfileCheckState.unavailable:
    case ProfileCheckState.timeout:
    case ProfileCheckState.badConfig:
      incoming = ProfileStat(
        stamp: stampAtStart,
        state: outcome,
        startedAt: startedAt,
        delayMs: keepDelay,
        checkedAt: finishedAt,
        connectedAt: keepConnected,
        consecutiveErrors: errors + 1,
      );
    case ProfileCheckState.unchecked:
    case ProfileCheckState.checking:
    case ProfileCheckState.stale:
    case ProfileCheckState.blocked:
      return current;
  }
  return ProfileStat.prefer(base, incoming);
}

Profile applyStat(Profile profile, ProfileStat? stat, {Map<String, Profile> byId = const {}}) {
  if (stat == null) return profile;
  if (stat.stamp != connectionStamp(profile, byId: byId)) {
    return profile.copyWith(clearDelay: true, clearCheckedAt: true, clearConnectedAt: true, consecutiveErrors: 0);
  }
  return profile.copyWith(
    delayMs: stat.delayMs,
    clearDelay: stat.delayMs == null,
    checkedAt: stat.checkedAt,
    clearCheckedAt: stat.checkedAt == null,
    connectedAt: stat.connectedAt,
    clearConnectedAt: stat.connectedAt == null,
    consecutiveErrors: stat.consecutiveErrors,
  );
}

Map<String, dynamic> statsToJson(Map<String, ProfileStat> stats) => {
  for (final entry in stats.entries) entry.key: entry.value.toJson(),
};

Map<String, ProfileStat> statsFromJson(Object? raw) {
  if (raw is! Map) return {};
  final stats = <String, ProfileStat>{};
  for (final entry in raw.entries) {
    final key = entry.key;
    final value = entry.value;
    if (key is! String || value is! Map) continue;
    stats[key] = ProfileStat.fromJson(value.cast<String, dynamic>());
  }
  return stats;
}
