import 'dart:convert';
import 'dart:io';

import 'app_http_client.dart';

import 'package:crypto/crypto.dart';

const appVersion = '0.1.42';
const releasesUrl = 'https://github.com/assassins377/yotavpn/releases';
const _limit = 160 * 1024 * 1024;

int compareVersions(String a, String b) {
  final left = a.split('.').map(int.parse).toList();
  final right = b.split('.').map(int.parse).toList();
  for (var i = 0; i < 3; i++) {
    final n = left[i].compareTo(right[i]);
    if (n != 0) return n;
  }
  return 0;
}

enum UpdateChannel { stable, preview }

class Release {
  Release._(
    this.version,
    this.size,
    this.hash,
    this.android,
    this.preview,
    this.notes,
  );
  final bool android;
  final bool preview;
  final String notes;
  final String version;
  final int? size;
  final String? hash;
  String get filename => android
      ? 'yotavpn-$version-arm64-v8a.apk'
      : 'yotavpn-$version-windows-x64-setup.exe';
  Uri get installer => Uri.parse('$releasesUrl/download/v$version/$filename');
  bool get newer => compareVersions(version, appVersion) > 0;

  static Release latest(
    Object? json, {
    bool android = false,
    UpdateChannel channel = UpdateChannel.preview,
  }) {
    if (json is! List) throw const FormatException();
    Release? best;
    for (final item in json) {
      if (item is! Map || item['draft'] != false) continue;
      if (channel == UpdateChannel.stable && item['prerelease'] != false) {
        continue;
      }
      final tag = item['tag_name'];
      if (tag is! String ||
          !RegExp(r'^v[0-9]{1,6}\.[0-9]{1,6}\.[0-9]{1,6}$').hasMatch(tag)) {
        continue;
      }
      final v = tag.substring(1);
      if (best != null && compareVersions(v, best.version) <= 0) continue;
      final preview = item['prerelease'] == true;
      final body = item['body'];
      // Show plain text only. Never follow links embedded in release notes.
      final notes = body is String ? _plainText(body) : '';
      final candidate = Release._(v, null, null, android, preview, notes);
      best = candidate;
      final assets = item['assets'];
      if (assets is! List) continue;
      for (final asset in assets) {
        if (asset is! Map ||
            asset['name'] != candidate.filename ||
            asset['browser_download_url'] != candidate.installer.toString()) {
          continue;
        }
        final digest = asset['digest'];
        final size = asset['size'];
        if (digest is String &&
            RegExp(r'^sha256:[a-f0-9]{64}$').hasMatch(digest) &&
            size is int &&
            size > 0 &&
            size <= _limit) {
          best = Release._(
            v,
            size,
            digest.substring(7),
            android,
            preview,
            notes,
          );
          break;
        }
      }
    }
    return best ?? (throw const FormatException());
  }

  static String _plainText(String body) {
    final text = body
        .substring(0, body.length.clamp(0, 8000))
        .replaceAll('\r', '')
        .split('\n| Платформа |')
        .first
        .replaceFirst(RegExp(r'^## YotaVPN [^\n]*\n'), '')
        .replaceAll(RegExp(r'^#{1,6} +', multiLine: true), '')
        .replaceAllMapped(RegExp(r'\[([^\]\n]+)\]\([^\)\n]+\)'), (m) => m[1]!)
        .replaceAll('**', '')
        .replaceAll('`', '')
        .trim();
    return text.length > 3000 ? '${text.substring(0, 3000)}…' : text;
  }

  Future<File> save(
    Stream<List<int>> body,
    Directory directory,
    void Function(double) progress,
  ) async {
    if (hash == null || size == null) throw const FormatException();
    final target = File('${directory.path}${Platform.pathSeparator}$filename');
    final partial = File('${target.path}.part');
    await partial.create(exclusive: true);
    try {
      final sink = await partial.open(mode: FileMode.writeOnly);
      try {
        var count = 0;
        await for (final chunk in body) {
          count += chunk.length;
          if (count > size!) throw const FormatException();
          await sink.writeFrom(chunk);
          progress(count / size!);
        }
        if (count != size) throw const FormatException();
      } finally {
        await sink.close();
      }
      final digest = await sha256.bind(partial.openRead()).first;
      if (digest.toString() != hash || await target.exists()) {
        throw const FormatException();
      }
      return await partial.rename(target.path);
    } finally {
      if (await partial.exists()) await partial.delete();
    }
  }
}

class ReleaseClient {
  final _client = createAppHttpClient()
    ..connectionTimeout = const Duration(seconds: 10)
    ..userAgent = 'YotaVPN/$appVersion';
  void close() => _client.close(force: true);

  Future<HttpClientResponse> _request(
    Uri uri, {
    bool download = false,
    bool allowMissing = false,
  }) async {
    for (var i = 0; i < 4; i++) {
      final request = await _client
          .getUrl(uri)
          .timeout(const Duration(seconds: 15));
      request.followRedirects = false;
      final response = await request.close().timeout(
        const Duration(seconds: 20),
      );
      if (response.statusCode == 200 ||
          (allowMissing && response.statusCode == 404)) {
        return response;
      }
      final location = response.headers.value('location');
      if (!download || !response.isRedirect || location == null) {
        throw HttpException('HTTP ${response.statusCode}');
      }
      uri = uri.resolve(location);
      if (uri.scheme != 'https' ||
          uri.port != 443 ||
          uri.userInfo.isNotEmpty ||
          !const {
            'release-assets.githubusercontent.com',
            'objects.githubusercontent.com',
          }.contains(uri.host)) {
        throw const FormatException();
      }
      await response.drain<void>().timeout(const Duration(seconds: 8));
    }
    throw const FormatException();
  }

  Future<Release?> check(UpdateChannel channel) async {
    const path = '/repos/assassins377/yotavpn/releases';
    final stable = channel == UpdateChannel.stable;
    // GitHub excludes pre-releases from /latest even when many previews follow a stable release.
    final response = await _request(
      stable
          ? Uri.https('api.github.com', '$path/latest')
          : Uri.https('api.github.com', path, {'per_page': '20'}),
      allowMissing: stable,
    );
    if (response.statusCode == 404) return null;
    final data = <int>[];
    await for (final chunk in response.timeout(const Duration(seconds: 15))) {
      if (data.length + chunk.length > 2 * 1024 * 1024) {
        throw const FormatException();
      }
      data.addAll(chunk);
    }
    final decoded = jsonDecode(utf8.decode(data));
    return Release.latest(
      stable ? [decoded] : decoded,
      android: Platform.isAndroid,
      channel: channel,
    );
  }

  Future<File> download(
    Release release,
    void Function(double) progress, {
    Directory? androidCache,
  }) async {
    final supported = release.android
        ? Platform.isAndroid && androidCache != null
        : Platform.isWindows;
    if (!supported || release.hash == null || !release.newer) {
      throw const FormatException();
    }
    final response = await _request(release.installer, download: true);
    final parent = release.android ? androidCache! : Directory.systemTemp;
    final dir = await parent.createTemp('YotaVPN-update-');
    try {
      return await release.save(
        response.timeout(const Duration(seconds: 30)),
        dir,
        progress,
      );
    } catch (_) {
      if (await dir.list().isEmpty) await dir.delete();
      rethrow;
    }
  }
}
