import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import '../platform/app_http_client.dart';
import 'app_settings.dart';
import 'route_build.dart';
import 'route_catalog.dart';

const ruleSetMaxBytes = 2 * 1024 * 1024;

/// Largest geosite/geoip file used here is about 50 KiB compressed.
/// 2 MiB leaves headroom for a bigger list and stops a download early.
/// 8 MiB is the cap after zlib, so a tiny compressed bomb cannot expand
/// without bound. Both limits are also enforced by the sing-box parser.
const ruleSetMaxDecodedBytes = 8 * 1024 * 1024;
const ruleSetFreshness = Duration(hours: 24);

/// The database could not be used. Callers must leave the tunnel as it is.
class RuleSetUnavailable implements Exception {
  RuleSetUnavailable(this.message);
  final String message;
  @override
  String toString() => message;
}

class RuleSetPrepareResult {
  const RuleSetPrepareResult({
    required this.files,
    this.warnings = const [],
    this.updatedAt = const {},
  });

  final Map<String, String> files;
  final List<String> warnings;
  final Map<String, DateTime> updatedAt;
}

typedef PrepareRuleSets = Future<RuleSetPrepareResult> Function(
  AppSettings settings, {
  required bool force,
});

/// Directory for checked `.srs` files. Null when the platform has no home.
String? defaultRuleSetDirectory({String? androidFilesDir}) {
  if (androidFilesDir != null && androidFilesDir.isNotEmpty) {
    final separator = androidFilesDir.contains('\\') ? '\\' : '/';
    return '$androidFilesDir${separator}sing-box${separator}rules';
  }
  if (Platform.isWindows) {
    final programData = Platform.environment['ProgramData'];
    if (programData != null && programData.isNotEmpty) return '$programData\\YotaVPN\\rules';
    final profile = Platform.environment['USERPROFILE'];
    if (profile == null || profile.isEmpty) return null;
    return '$profile\\AppData\\Local\\YotaVPN\\rules';
  }
  final cache = Platform.environment['XDG_CACHE_HOME'];
  if (cache != null && cache.isNotEmpty) return '$cache/yotavpn/rules';
  final home = Platform.environment['HOME'];
  if (home == null || home.isEmpty) return null;
  return '$home/.cache/yotavpn/rules';
}

/// True when [bytes] is a sing-box binary rule-set: `SRS`, version 1…5,
/// and the zlib body is non-empty and within [ruleSetMaxDecodedBytes].
bool srsBytesOk(List<int> bytes) {
  final decoded = decodeRuleSet(bytes);
  return decoded != null && decoded.isNotEmpty;
}

/// Header and a size-capped inflate. A non-null result is not yet a parsed
/// rule list; the sing-box parser checks that when an inspector is set.
List<int>? decodeRuleSet(List<int> bytes) {
  if (bytes.length < 6 || bytes.length > ruleSetMaxBytes) return null;
  if (bytes[0] != 0x53 || bytes[1] != 0x52 || bytes[2] != 0x53) return null;
  final version = bytes[3];
  if (version < 1 || version > 5) return null;
  try {
    return _inflateLimited(bytes.sublist(4), ruleSetMaxDecodedBytes);
  } catch (_) {
    return null;
  }
}

List<int>? _inflateLimited(List<int> input, int max) {
  final sink = _LimitedSink(max);
  try {
    zlib.decoder.startChunkedConversion(sink)
      ..add(input)
      ..close();
  } on StateError {
    return null;
  } catch (_) {
    return null;
  }
  if (sink.total == 0 || sink.total > max) return null;
  return sink.builder.takeBytes();
}

class _LimitedSink implements Sink<List<int>> {
  _LimitedSink(this.max);

  final int max;
  final builder = BytesBuilder(copy: false);
  var total = 0;

  @override
  void add(List<int> data) {
    total += data.length;
    if (total > max) throw StateError('decoded rule-set is too large');
    builder.add(data);
  }

  @override
  void close() {}
}

/// Downloads only the rule-sets the settings need and keeps the last good file.
class RuleSetStore {
  RuleSetStore({required this.directory, this.fetch, this.inspect, DateTime Function()? now}) : _now = now ?? DateTime.now;

  final String directory;
  final Future<List<int>> Function(Uri url)? fetch;

  /// Optional sing-box parse. A throw keeps the previous file.
  final Future<void> Function(List<int> bytes)? inspect;
  final DateTime Function() _now;
  Future<void> _tail = Future<void>.value();

  Future<T> _exclusive<T>(Future<T> Function() action) {
    final previous = _tail;
    final done = Completer<void>();
    _tail = done.future;
    // A failed prepare must not cancel the next one waiting on this lock.
    return previous.then((_) => action(), onError: (Object _, StackTrace _) => action()).whenComplete(done.complete);
  }

  Future<Map<String, DateTime>> readTimes() async {
    final manifest = await _readManifest();
    final times = <String, DateTime>{};
    for (final entry in manifest.entries) {
      final file = File(_child('${entry.key}.srs'));
      if (!await file.exists()) continue;
      final bytes = await file.readAsBytes();
      if (!srsBytesOk(bytes)) continue;
      final raw = entry.value['updatedAt'];
      final parsed = raw is String ? DateTime.tryParse(raw) : null;
      if (parsed != null) times[entry.key] = parsed.toLocal();
    }
    return times;
  }

  Future<RuleSetPrepareResult> prepare(AppSettings settings, {required bool force}) => _exclusive(() async {
    final needed = requiredRuleSets(settings);
    if (needed.isEmpty) {
      return RuleSetPrepareResult(files: const {}, updatedAt: await readTimes());
    }
    try {
      await Directory(directory).create(recursive: true);
    } catch (error) {
      throw RuleSetUnavailable('Не удалось подготовить каталог списков: $error');
    }
    final files = <String, String>{};
    final warnings = <String>[];
    for (final source in needed) {
      files[source.tag] = await _ensure(source, force: force, warnings: warnings);
    }
    return RuleSetPrepareResult(files: files, warnings: warnings, updatedAt: await readTimes());
  });

  Future<String> _ensure(RuleSetSource source, {required bool force, required List<String> warnings}) async {
    final target = File(_child('${source.tag}.srs'));
    await _restoreBackup(target);
    final fresh = await _fresh(source.tag, target);
    if (!force && fresh) return target.path;
    try {
      final bytes = await _download(source);
      await _replace(target, bytes);
      await _remember(source, bytes.length);
      return target.path;
    } on RuleSetUnavailable catch (error) {
      if (await _valid(target)) {
        warnings.add('Источник «${source.tag}» недоступен. Оставлена прошлая копия. ${error.message}');
        return target.path;
      }
      throw RuleSetUnavailable(
        'Список «${source.tag}» не скачан. Маршрут не заменён на «напрямую», подключение не запущено.',
      );
    }
  }

  Future<bool> _fresh(String tag, File target) async {
    if (!await _valid(target)) return false;
    final manifest = await _readManifest();
    final raw = manifest[tag]?['updatedAt'];
    final parsed = raw is String ? DateTime.tryParse(raw) : null;
    if (parsed == null) return false;
    return _now().difference(parsed.toLocal()).abs() < ruleSetFreshness;
  }

  Future<bool> _valid(File target) async {
    if (!await target.exists()) return false;
    try {
      return srsBytesOk(await target.readAsBytes());
    } catch (_) {
      return false;
    }
  }

  Future<List<int>> _download(RuleSetSource source) async {
    final url = Uri.tryParse(source.url);
    if (url == null || url.scheme != 'https') {
      throw RuleSetUnavailable('Список «${source.tag}» принимается только по HTTPS.');
    }
    Object? last;
    for (var attempt = 0; attempt < 2; attempt++) {
      try {
        final bytes = await (fetch ?? _httpGet)(url);
        if (bytes.length > ruleSetMaxBytes) {
          throw RuleSetUnavailable('Список «${source.tag}» больше 2 МиБ и не принят.');
        }
        if (!srsBytesOk(bytes)) {
          throw RuleSetUnavailable('Список «${source.tag}» не похож на базу sing-box .srs.');
        }
        final check = inspect;
        if (check != null) {
          try {
            await check(bytes);
          } on RuleSetUnavailable {
            rethrow;
          } catch (error) {
            throw RuleSetUnavailable('Список «${source.tag}» не принят парсером sing-box: $error');
          }
        }
        return bytes;
      } on RuleSetUnavailable {
        rethrow;
      } catch (error) {
        last = error;
      }
    }
    throw RuleSetUnavailable('Источник «${source.tag}» временно недоступен ($last).');
  }

  Future<List<int>> _httpGet(Uri url) async {
    final client = createAppHttpClient();
    try {
      final request = await client.getUrl(url).timeout(const Duration(seconds: 20));
      final response = await request.close().timeout(const Duration(seconds: 20));
      if (response.statusCode != 200) {
        throw RuleSetUnavailable('Источник ответил ${response.statusCode}.');
      }
      final builder = BytesBuilder(copy: false);
      var total = 0;
      await for (final chunk in response) {
        total += chunk.length;
        if (total > ruleSetMaxBytes) {
          throw RuleSetUnavailable('Список больше 2 МиБ и не принят.');
        }
        builder.add(chunk);
      }
      return builder.takeBytes();
    } finally {
      client.close(force: true);
    }
  }

  Future<void> _restoreBackup(File target) async {
    if (await _valid(target)) return;
    final backup = File('${target.path}.bak');
    if (!await _valid(backup)) return;
    try {
      if (await target.exists()) await target.delete();
      await backup.rename(target.path);
    } catch (_) {
      // The last good copy stays beside the target for the next attempt.
    }
  }

  Future<void> _replace(File target, List<int> bytes) async {
    final temporary = File('${target.path}.tmp');
    final backup = File('${target.path}.bak');
    try {
      await temporary.writeAsBytes(bytes, flush: true);
    } catch (error) {
      try {
        if (await temporary.exists()) await temporary.delete();
      } catch (_) {}
      throw RuleSetUnavailable('Не удалось записать список: $error');
    }
    if (await target.exists()) {
      if (await backup.exists()) await backup.delete();
      await target.rename(backup.path);
    }
    try {
      await temporary.rename(target.path);
    } catch (error) {
      if (await backup.exists() && !await target.exists()) {
        await backup.rename(target.path);
      }
      throw RuleSetUnavailable('Не удалось записать список: $error');
    }
  }

  Future<void> _remember(RuleSetSource source, int bytes) async {
    final manifest = await _readManifest();
    manifest[source.tag] = {
      'url': source.url,
      'bytes': bytes,
      'updatedAt': _now().toUtc().toIso8601String(),
    };
    final file = File(_child('manifest.json'));
    final temporary = File('${file.path}.tmp');
    await temporary.writeAsString(jsonEncode(manifest), flush: true);
    if (await file.exists()) await file.delete();
    await temporary.rename(file.path);
  }

  Future<Map<String, Map<String, Object?>>> _readManifest() async {
    final file = File(_child('manifest.json'));
    if (!await file.exists()) return {};
    try {
      final decoded = jsonDecode(await file.readAsString());
      if (decoded is! Map) return {};
      final manifest = <String, Map<String, Object?>>{};
      for (final entry in decoded.entries) {
        if (entry.value is Map) {
          manifest[entry.key.toString()] = (entry.value as Map).cast<String, Object?>();
        }
      }
      return manifest;
    } catch (_) {
      return {};
    }
  }

  String _child(String name) {
    final separator = directory.contains('\\') ? '\\' : '/';
    return directory.endsWith(separator) ? '$directory$name' : '$directory$separator$name';
  }
}
