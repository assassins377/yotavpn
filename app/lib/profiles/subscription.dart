import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import '../platform/app_http_client.dart';
import 'link_parser.dart';
import 'profile.dart';

enum SubscriptionInterval {
  off,
  hourly,
  every6Hours,
  every12Hours,
  daily,
  every3Days,
  provider;

  static SubscriptionInterval parse(String? name) {
    for (final value in values) {
      if (value.name == name) return value;
    }
    return SubscriptionInterval.off;
  }

  String get label => switch (this) {
    SubscriptionInterval.off => 'Выключено',
    SubscriptionInterval.hourly => 'Каждый час',
    SubscriptionInterval.every6Hours => 'Каждые 6 часов',
    SubscriptionInterval.every12Hours => 'Каждые 12 часов',
    SubscriptionInterval.daily => 'Каждые 24 часа',
    SubscriptionInterval.every3Days => 'Каждые 3 дня',
    SubscriptionInterval.provider => 'По рекомендации поставщика',
  };

  Duration duration(int? providerHours) {
    switch (this) {
      case SubscriptionInterval.off:
        return Duration.zero;
      case SubscriptionInterval.hourly:
        return const Duration(hours: 1);
      case SubscriptionInterval.every6Hours:
        return const Duration(hours: 6);
      case SubscriptionInterval.every12Hours:
        return const Duration(hours: 12);
      case SubscriptionInterval.daily:
        return const Duration(hours: 24);
      case SubscriptionInterval.every3Days:
        return const Duration(days: 3);
      case SubscriptionInterval.provider:
        final hours = (providerHours ?? 24).clamp(1, 24 * 30).toInt();
        return Duration(hours: hours);
    }
  }
}

/// Account data from the subscription response. External links are stored only.
class SubscriptionNotice {
  const SubscriptionNotice({
    this.title,
    this.uploadBytes,
    this.downloadBytes,
    this.totalBytes,
    this.expireAt,
    this.updateIntervalHours,
    this.supportUrl,
    this.webPageUrl,
  });

  final String? title;
  final int? uploadBytes;
  final int? downloadBytes;
  final int? totalBytes;
  final DateTime? expireAt;
  final int? updateIntervalHours;
  final String? supportUrl;
  final String? webPageUrl;

  int? get usedBytes {
    if (uploadBytes == null && downloadBytes == null) return null;
    return (uploadBytes ?? 0) + (downloadBytes ?? 0);
  }

  /// Null when the server did not send a positive limit.
  int? get remainingBytes {
    final total = totalBytes;
    final used = usedBytes;
    if (total == null || total <= 0 || used == null) return null;
    final left = total - used;
    return left < 0 ? 0 : left;
  }
}

class SubscriptionDocument {
  const SubscriptionDocument(this.body, {this.notice = const SubscriptionNotice()});

  final String body;
  final SubscriptionNotice notice;
}

class ProfileSubscription {
  ProfileSubscription({
    required this.id,
    required this.host,
    bool autoRefresh = false,
    SubscriptionInterval? refreshInterval,
    this.lastUpdated,
    this.lastAttempt,
    this.consecutiveFailures = 0,
    this.title,
    this.uploadBytes,
    this.downloadBytes,
    this.totalBytes,
    this.expireAt,
    this.providerIntervalHours,
    this.supportUrl,
    this.webPageUrl,
  }) : refreshInterval =
           refreshInterval ?? (autoRefresh ? SubscriptionInterval.daily : SubscriptionInterval.off);

  final String id;
  final String host;
  final SubscriptionInterval refreshInterval;
  final DateTime? lastUpdated;
  final DateTime? lastAttempt;
  final int consecutiveFailures;
  final String? title;
  final int? uploadBytes;
  final int? downloadBytes;
  final int? totalBytes;
  final DateTime? expireAt;
  final int? providerIntervalHours;
  final String? supportUrl;
  final String? webPageUrl;

  bool get autoRefresh => refreshInterval != SubscriptionInterval.off;

  String get displayName {
    final value = title?.trim();
    return value == null || value.isEmpty ? host : value;
  }

  Duration get retryAfter {
    final base = refreshInterval.duration(providerIntervalHours);
    if (consecutiveFailures <= 0 || base == Duration.zero) return base;
    var scale = 1;
    final steps = consecutiveFailures > 5 ? 5 : consecutiveFailures;
    for (var i = 0; i < steps; i++) {
      scale *= 2;
    }
    final grown = base * scale;
    const cap = Duration(days: 7);
    return grown > cap ? cap : grown;
  }

  DateTime? get nextUpdateAt {
    if (!autoRefresh) return null;
    final stamp = lastAttempt ?? lastUpdated;
    if (stamp == null) return null;
    return stamp.add(retryAfter);
  }

  int? get usedBytes => SubscriptionNotice(uploadBytes: uploadBytes, downloadBytes: downloadBytes).usedBytes;

  int? get remainingBytes => SubscriptionNotice(
    uploadBytes: uploadBytes,
    downloadBytes: downloadBytes,
    totalBytes: totalBytes,
  ).remainingBytes;

  ProfileSubscription copyWith({
    bool? autoRefresh,
    SubscriptionInterval? refreshInterval,
    DateTime? lastUpdated,
    DateTime? lastAttempt,
    int? consecutiveFailures,
    SubscriptionNotice? notice,
    bool applyNotice = false,
  }) {
    final interval =
        refreshInterval ??
        (autoRefresh == null
            ? this.refreshInterval
            : (autoRefresh ? SubscriptionInterval.daily : SubscriptionInterval.off));
    return ProfileSubscription(
      id: id,
      host: host,
      refreshInterval: interval,
      lastUpdated: lastUpdated ?? this.lastUpdated,
      lastAttempt: lastAttempt ?? this.lastAttempt,
      consecutiveFailures: consecutiveFailures ?? this.consecutiveFailures,
      title: applyNotice ? notice?.title : title,
      uploadBytes: applyNotice ? notice?.uploadBytes : uploadBytes,
      downloadBytes: applyNotice ? notice?.downloadBytes : downloadBytes,
      totalBytes: applyNotice ? notice?.totalBytes : totalBytes,
      expireAt: applyNotice ? notice?.expireAt : expireAt,
      providerIntervalHours: applyNotice ? notice?.updateIntervalHours : providerIntervalHours,
      supportUrl: applyNotice ? notice?.supportUrl : supportUrl,
      webPageUrl: applyNotice ? notice?.webPageUrl : webPageUrl,
    );
  }

  factory ProfileSubscription.fromJson(Map<String, dynamic> json) {
    final named = json['refreshInterval'] as String?;
    return ProfileSubscription(
      id: json['id'] as String,
      host: json['host'] as String,
      refreshInterval: named == null
          ? (json['autoRefresh'] == true ? SubscriptionInterval.daily : SubscriptionInterval.off)
          : SubscriptionInterval.parse(named),
      lastUpdated: DateTime.tryParse(json['lastUpdated'] as String? ?? ''),
      lastAttempt: DateTime.tryParse(json['lastAttempt'] as String? ?? ''),
      consecutiveFailures: _headerInt(json['consecutiveFailures']) ?? 0,
      title: json['title'] as String?,
      uploadBytes: _headerInt(json['uploadBytes']),
      downloadBytes: _headerInt(json['downloadBytes']),
      totalBytes: _headerInt(json['totalBytes']),
      expireAt: DateTime.tryParse(json['expireAt'] as String? ?? ''),
      providerIntervalHours: _hours(json['providerIntervalHours']?.toString()),
      supportUrl: _httpsUrl(json['supportUrl'] as String?),
      webPageUrl: _httpsUrl(json['webPageUrl'] as String?),
    );
  }

  Map<String, dynamic> toJson() => {
    'id': id,
    'host': host,
    'autoRefresh': autoRefresh,
    'refreshInterval': refreshInterval.name,
    if (lastUpdated != null) 'lastUpdated': lastUpdated!.toUtc().toIso8601String(),
    if (lastAttempt != null) 'lastAttempt': lastAttempt!.toUtc().toIso8601String(),
    if (consecutiveFailures != 0) 'consecutiveFailures': consecutiveFailures,
    if (title != null) 'title': title,
    if (uploadBytes != null) 'uploadBytes': uploadBytes,
    if (downloadBytes != null) 'downloadBytes': downloadBytes,
    if (totalBytes != null) 'totalBytes': totalBytes,
    if (expireAt != null) 'expireAt': expireAt!.toUtc().toIso8601String(),
    if (providerIntervalHours != null) 'providerIntervalHours': providerIntervalHours,
    if (supportUrl != null) 'supportUrl': supportUrl,
    if (webPageUrl != null) 'webPageUrl': webPageUrl,
  };
}

int? _headerInt(Object? raw) {
  final value = raw is int ? raw : int.tryParse('${raw ?? ''}');
  if (value == null || value < 0) return null;
  return value;
}

int? _hours(String? raw) {
  final value = int.tryParse(raw?.trim() ?? '');
  if (value == null || value < 1 || value > 24 * 30) return null;
  return value;
}

String? _httpsUrl(String? raw) {
  final text = raw?.trim() ?? '';
  if (text.isEmpty || text.length > 500) return null;
  final uri = Uri.tryParse(text);
  if (uri == null || uri.scheme != 'https' || uri.host.isEmpty || uri.userInfo.isNotEmpty) return null;
  return uri.toString();
}

String? _headerTitle(String? raw) {
  if (raw == null) return null;
  final cleaned = raw.replaceAll(RegExp(r'[\u0000-\u001F\u007F]'), ' ').replaceAll(RegExp(r'\s+'), ' ').trim();
  if (cleaned.isEmpty) return null;
  return cleaned.length > 80 ? cleaned.substring(0, 80) : cleaned;
}

DateTime? _headerExpire(int? raw) {
  if (raw == null || raw <= 0) return null;
  final millis = raw > 100000000000 ? raw : raw * 1000;
  final date = DateTime.fromMillisecondsSinceEpoch(millis, isUtc: true);
  if (date.year < 2000 || date.year > 2100) return null;
  return date;
}

/// Reads the common subscription headers. Invalid fields are dropped.
SubscriptionNotice parseSubscriptionHeaders(Map<String, String> headers) {
  final folded = <String, String>{};
  for (final entry in headers.entries) {
    folded[entry.key.toLowerCase().trim()] = entry.value.trim();
  }
  final user = _userinfo(folded['subscription-userinfo']);
  return SubscriptionNotice(
    title: _headerTitle(folded['profile-title']),
    uploadBytes: user.$1,
    downloadBytes: user.$2,
    totalBytes: user.$3,
    expireAt: _headerExpire(user.$4),
    updateIntervalHours: _hours(folded['profile-update-interval']),
    supportUrl: _httpsUrl(folded['support-url']),
    webPageUrl: _httpsUrl(folded['profile-web-page-url']),
  );
}

(int?, int?, int?, int?) _userinfo(String? header) {
  int? upload;
  int? download;
  int? total;
  int? expire;
  if (header == null || header.isEmpty) return (upload, download, total, expire);
  for (final part in header.split(';')) {
    final eq = part.indexOf('=');
    if (eq <= 0) continue;
    final key = part.substring(0, eq).trim().toLowerCase();
    final value = _headerInt(part.substring(eq + 1).trim());
    if (key == 'upload') upload = value;
    if (key == 'download') download = value;
    if (key == 'total') total = value;
    if (key == 'expire') expire = value;
  }
  return (upload, download, total, expire);
}

String formatTraffic(int bytes) {
  const units = ['Б', 'КиБ', 'МиБ', 'ГиБ', 'ТиБ'];
  var value = bytes.toDouble();
  var unit = 0;
  while (value >= 1024 && unit < units.length - 1) {
    value /= 1024;
    unit++;
  }
  final digits = unit == 0 || value >= 100 ? 0 : 1;
  return '${value.toStringAsFixed(digits)} ${units[unit]}';
}

class SubscriptionException implements Exception {
  const SubscriptionException(this.message);
  final String message;
  @override
  String toString() => message;
}

Uri subscriptionUri(String text) {
  final uri = Uri.tryParse(text.trim());
  if (uri == null || uri.scheme != 'https' || uri.host.isEmpty || uri.userInfo.isNotEmpty || uri.hasFragment) {
    throw const SubscriptionException('Укажите HTTPS-ссылку на подписку.');
  }
  return uri;
}

const subscriptionConnectTimeout = Duration(seconds: 8);
const subscriptionTotalTimeout = Duration(seconds: 20);
const maxSubscriptionRedirects = 3;
const maxSubscriptionBytes = 2 * 1024 * 1024;

Future<SubscriptionDocument> downloadSubscription(Uri uri) async {
  final client = createAppHttpClient()..connectionTimeout = subscriptionConnectTimeout;
  try {
    return await _readSubscription(client, subscriptionUri(uri.toString())).timeout(subscriptionTotalTimeout);
  } on SubscriptionException {
    rethrow;
  } catch (_) {
    throw const SubscriptionException('Не удалось загрузить подписку.');
  } finally {
    client.close(force: true);
  }
}

/// Next hop of a subscription redirect. An HTTP target is rejected, including
/// when the current URL is HTTPS.
Uri followSubscriptionRedirect(Uri current, String location) => subscriptionUri(current.resolve(location).toString());

Future<String> readBoundedBody(Stream<List<int>> body, {int contentLength = -1}) async {
  if (contentLength > maxSubscriptionBytes) {
    throw const SubscriptionException('Список подписки превышает 2 МиБ.');
  }
  final bytes = BytesBuilder(copy: false);
  await for (final chunk in body) {
    if (chunk.length > maxSubscriptionBytes - bytes.length) {
      throw const SubscriptionException('Список подписки превышает 2 МиБ.');
    }
    bytes.add(chunk);
  }
  try {
    return utf8.decode(bytes.takeBytes());
  } on FormatException {
    throw const SubscriptionException('Подписка содержит повреждённый текст.');
  }
}

Future<SubscriptionDocument> _readSubscription(HttpClient client, Uri uri) async {
  for (var redirects = 0; redirects <= maxSubscriptionRedirects; redirects++) {
    final request = await client.getUrl(uri);
    request.followRedirects = false;
    final response = await request.close();
    final status = response.statusCode;
    if (const [301, 302, 303, 307, 308].contains(status)) {
      final location = response.headers.value(HttpHeaders.locationHeader);
      if (location == null) break;
      await response.listen(null).cancel();
      uri = followSubscriptionRedirect(uri, location);
      continue;
    }
    if (status != HttpStatus.ok) {
      throw SubscriptionException('Сервер подписки вернул HTTP $status.');
    }
    final body = await readBoundedBody(response, contentLength: response.contentLength);
    final headers = <String, String>{};
    response.headers.forEach((name, values) {
      if (values.isNotEmpty) headers[name] = values.first;
    });
    return SubscriptionDocument(body, notice: parseSubscriptionHeaders(headers));
  }
  throw const SubscriptionException('Слишком много перенаправлений подписки.');
}

/// Upper bound for one subscription. A larger body is refused whole.
const maxSubscriptionProfiles = 4096;

/// Keep only counters for a completed import. A plan includes credentials
/// for the full catalogue, including other subscriptions.
class SubscriptionCounts {
  const SubscriptionCounts({
    required this.processed,
    required this.added,
    required this.updated,
    required this.unsupported,
    required this.damaged,
    required this.duplicates,
  });

  final int processed;
  final int added;
  final int updated;
  final int unsupported;
  final int damaged;
  final int duplicates;

  /// A usable list that also contains rejected links.
  bool get partial => unsupported > 0 || damaged > 0;

  String get summary =>
      'Обработано: $processed. Добавлено: $added. Обновлено: $updated. '
      'Неподдерживаемых: $unsupported. Повреждённых: $damaged. Дубликатов: $duplicates.';
}

class SubscriptionImport extends SubscriptionCounts {
  const SubscriptionImport({
    required this.profiles,
    required super.processed,
    required super.added,
    required super.updated,
    required super.unsupported,
    required super.damaged,
    required super.duplicates,
    required this.errors,
  });

  final List<Profile> profiles;
  final List<LinkError> errors;

  SubscriptionCounts get counts => SubscriptionCounts(
    processed: processed,
    added: added,
    updated: updated,
    unsupported: unsupported,
    damaged: damaged,
    duplicates: duplicates,
  );
}

/// A known scheme or transport the core does not implement, as opposed to a
/// broken line.
bool isUnsupportedLinkReason(String reason) {
  final text = reason.toLowerCase();
  return text.contains('не поддержива') || text.contains('неизвестн');
}

String manualImportSummary(ParseResult result) {
  final unsupported = result.errors.where((error) => isUnsupportedLinkReason(error.reason)).length;
  return 'Обработано: ${result.profiles.length}. Добавлено: ${result.profiles.length}. '
      'Обновлено: 0. Неподдерживаемых: $unsupported. '
      'Повреждённых: ${result.errors.length - unsupported}. Дубликатов: 0.';
}

/// Plans a replacement of one source. Keeps IDs, cascade links and profiles
/// that belong to other sources. Does not write anything.
///
/// An empty result throws, so a blank or fully rejected body cannot wipe a
/// working list. One bad link does not: the caller decides whether to apply
/// [SubscriptionImport.profiles].
SubscriptionImport planSubscriptionImport(String sourceId, List<Profile> profiles, String body) =>
    planParsedSubscription(sourceId, profiles, parseMany(body));

/// A confirmation dialog can outlive other subscriptions' updates. Reuse
/// only the parsed incoming links, never an old snapshot of the catalogue.
SubscriptionImport planParsedSubscription(String sourceId, List<Profile> profiles, ParseResult parsed) {
  final unsupported = parsed.errors.where((error) => isUnsupportedLinkReason(error.reason)).length;
  if (parsed.profiles.isEmpty) {
    throw const SubscriptionException('Подписка пуста или не содержит поддерживаемых профилей.');
  }

  final previous = <String, Profile>{};
  for (final profile in profiles) {
    if (profile.subscriptionId == sourceId) {
      previous.putIfAbsent(profile.connectionKey, () => profile);
    }
  }
  final seen = <String>{};
  final replacement = <Profile>[];
  var added = 0;
  var updated = 0;
  var duplicates = 0;
  for (final incoming in parsed.profiles) {
    if (!seen.add(incoming.connectionKey)) {
      duplicates++;
      continue;
    }
    final old = previous[incoming.connectionKey];
    if (old == null) {
      added++;
    } else {
      updated++;
    }
    replacement.add(_carrySubscriptionProfile(old, incoming, sourceId));
  }
  if (replacement.length > maxSubscriptionProfiles) {
    throw const SubscriptionException('В подписке больше 4096 профилей.');
  }

  final first = profiles.indexWhere((profile) => profile.subscriptionId == sourceId);
  final next = [...profiles.where((profile) => profile.subscriptionId != sourceId)];
  next.insertAll(first < 0 ? next.length : first, replacement);
  return SubscriptionImport(
    profiles: removeMissingDetours(next),
    processed: parsed.profiles.length,
    added: added,
    updated: updated,
    unsupported: unsupported,
    damaged: parsed.errors.length - unsupported,
    duplicates: duplicates,
    errors: parsed.errors,
  );
}

Profile _carrySubscriptionProfile(Profile? old, Profile incoming, String sourceId) {
  final renamed = old != null && old.importedName != null && old.name != old.importedName;
  return Profile.fromJson({
    ...incoming.toJson(),
    'id': old?.id ?? incoming.id,
    'name': renamed ? old.name : incoming.name,
    'subscriptionId': sourceId,
    'importedName': incoming.name,
    'detourId': ?old?.detourId,
    if (old?.favorite ?? false) 'favorite': true,
    if (old != null && old.customGroup.isNotEmpty) 'customGroup': old.customGroup,
    if (old?.delayMs != null) 'delayMs': old!.delayMs,
    if (old?.checkedAt != null) 'checkedAt': old!.checkedAt!.toUtc().toIso8601String(),
    if (old?.connectedAt != null) 'connectedAt': old!.connectedAt!.toUtc().toIso8601String(),
    if (old != null && old.consecutiveErrors != 0) 'consecutiveErrors': old.consecutiveErrors,
  });
}

List<Profile> removeMissingDetours(List<Profile> profiles) {
  final ids = profiles.map((profile) => profile.id).toSet();
  return [
    for (final profile in profiles)
      if (profile.detourId != null && !ids.contains(profile.detourId)) profile.copyWith(clearDetour: true) else profile,
  ];
}
