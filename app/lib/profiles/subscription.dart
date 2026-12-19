import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'link_parser.dart';
import 'profile.dart';

class ProfileSubscription {
  const ProfileSubscription({required this.id, required this.host, this.autoRefresh = false, this.lastUpdated});

  final String id;
  final String host;
  final bool autoRefresh;
  final DateTime? lastUpdated;

  ProfileSubscription copyWith({bool? autoRefresh, DateTime? lastUpdated}) => ProfileSubscription(
    id: id,
    host: host,
    autoRefresh: autoRefresh ?? this.autoRefresh,
    lastUpdated: lastUpdated ?? this.lastUpdated,
  );

  factory ProfileSubscription.fromJson(Map<String, dynamic> json) => ProfileSubscription(
    id: json['id'] as String,
    host: json['host'] as String,
    autoRefresh: json['autoRefresh'] == true,
    lastUpdated: DateTime.tryParse(json['lastUpdated'] as String? ?? ''),
  );

  Map<String, dynamic> toJson() => {
    'id': id,
    'host': host,
    'autoRefresh': autoRefresh,
    if (lastUpdated != null) 'lastUpdated': lastUpdated!.toUtc().toIso8601String(),
  };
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

Future<String> downloadSubscription(Uri uri) async {
  final client = HttpClient()..connectionTimeout = subscriptionConnectTimeout;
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

Future<String> _readSubscription(HttpClient client, Uri uri) async {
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
    return readBoundedBody(response, contentLength: response.contentLength);
  }
  throw const SubscriptionException('Слишком много перенаправлений подписки.');
}

/// Upper bound for one subscription. A larger body is refused whole.
const maxSubscriptionProfiles = 4096;

/// Counts for one parse of a subscription body, plus the list that would be
/// saved if the caller applies it. [profiles] is the full saved list, not only
/// the rows from this source.
class SubscriptionImport {
  const SubscriptionImport({
    required this.profiles,
    required this.processed,
    required this.added,
    required this.updated,
    required this.unsupported,
    required this.damaged,
    required this.duplicates,
    required this.errors,
  });

  final List<Profile> profiles;
  final int processed;
  final int added;
  final int updated;
  final int unsupported;
  final int damaged;
  final int duplicates;
  final List<LinkError> errors;

  /// A usable list that also contains rejected links.
  bool get partial => unsupported > 0 || damaged > 0;

  String get summary =>
      'Обработано: $processed. Добавлено: $added. Обновлено: $updated. '
      'Неподдерживаемых: $unsupported. Повреждённых: $damaged. Дубликатов: $duplicates.';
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
SubscriptionImport planSubscriptionImport(String sourceId, List<Profile> profiles, String body) {
  final parsed = parseMany(body);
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
