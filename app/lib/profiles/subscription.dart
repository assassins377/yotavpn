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

Future<String> downloadSubscription(Uri uri) async {
  final client = HttpClient()..connectionTimeout = const Duration(seconds: 8);
  try {
    return await _readSubscription(client, subscriptionUri(uri.toString())).timeout(const Duration(seconds: 20));
  } on SubscriptionException {
    rethrow;
  } catch (_) {
    throw const SubscriptionException('Не удалось загрузить подписку.');
  } finally {
    client.close(force: true);
  }
}

Future<String> _readSubscription(HttpClient client, Uri uri) async {
  const maxBytes = 2 * 1024 * 1024;
  for (var redirects = 0; redirects <= 3; redirects++) {
    final request = await client.getUrl(uri);
    request.followRedirects = false;
    final response = await request.close();
    final status = response.statusCode;
    if (const [301, 302, 303, 307, 308].contains(status)) {
      final location = response.headers.value(HttpHeaders.locationHeader);
      if (location == null) break;
      await response.listen(null).cancel();
      uri = subscriptionUri(uri.resolve(location).toString());
      continue;
    }
    if (status != HttpStatus.ok) {
      throw SubscriptionException('Сервер подписки вернул HTTP $status.');
    }
    if (response.contentLength > maxBytes) {
      throw const SubscriptionException('Список подписки превышает 2 МиБ.');
    }
    final bytes = BytesBuilder(copy: false);
    await for (final chunk in response) {
      if (chunk.length > maxBytes - bytes.length) {
        throw const SubscriptionException('Список подписки превышает 2 МиБ.');
      }
      bytes.add(chunk);
    }
    return utf8.decode(bytes.takeBytes());
  }
  throw const SubscriptionException('Слишком много перенаправлений подписки.');
}

/// Replaces one source and keeps IDs, cascade links and manually added profiles.
List<Profile> replaceSubscriptionProfiles(String sourceId, List<Profile> profiles, String body) {
  final parsed = parseMany(body);
  if (parsed.profiles.isEmpty || parsed.errors.isNotEmpty) {
    throw const SubscriptionException('Подписка пуста или содержит неподдерживаемые ссылки.');
  }

  String connectionKey(Profile profile) => jsonEncode(
    profile.toJson()
      ..remove('id')
      ..remove('name')
      ..remove('detourId')
      ..remove('subscriptionId'),
  );

  final previous = {
    for (final profile in profiles)
      if (profile.subscriptionId == sourceId) connectionKey(profile): profile,
  };
  final seen = <String>{};
  final replacement = <Profile>[];
  for (final incoming in parsed.profiles) {
    final key = connectionKey(incoming);
    if (!seen.add(key)) continue;
    final old = previous[key];
    replacement.add(
      Profile.fromJson({
        ...incoming.toJson(),
        'id': old?.id ?? incoming.id,
        'subscriptionId': sourceId,
        if (old?.detourId case final detourId?) 'detourId': detourId,
      }),
    );
  }

  final first = profiles.indexWhere((profile) => profile.subscriptionId == sourceId);
  final next = [...profiles.where((profile) => profile.subscriptionId != sourceId)];
  next.insertAll(first < 0 ? next.length : first, replacement);
  return removeMissingDetours(next);
}

List<Profile> removeMissingDetours(List<Profile> profiles) {
  final ids = profiles.map((profile) => profile.id).toSet();
  return [
    for (final profile in profiles)
      if (profile.detourId != null && !ids.contains(profile.detourId)) profile.copyWith(clearDetour: true) else profile,
  ];
}
