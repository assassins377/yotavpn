import 'dart:convert';

import 'profile.dart';

/// Result of parsing a paste / subscription body.
class ParseResult {
  ParseResult(this.profiles, this.errors);
  final List<Profile> profiles;

  /// Human readable errors, one per rejected line.
  final List<String> errors;
}

class LinkParseException extends FormatException {
  const LinkParseException(super.message, [super.source]);
}

/// Parses a single `vless://` or `hy2://` / `hysteria2://` link.
Profile parseLink(String input) {
  final link = input.trim();
  final lower = link.toLowerCase();
  if (lower.startsWith('vless://')) return parseVless(link);
  if (lower.startsWith('hy2://') || lower.startsWith('hysteria2://')) {
    return parseHysteria2(link);
  }
  throw LinkParseException('Неподдерживаемая ссылка', link);
}

Uri _parseUri(String link) {
  try {
    return Uri.parse(link);
  } on FormatException catch (e) {
    throw LinkParseException('Некорректная ссылка: ${e.message}', link);
  }
}

String _decode(String s) {
  try {
    return Uri.decodeComponent(s);
  } catch (_) {
    return s;
  }
}

int _port(Uri uri, String link) {
  if (!uri.hasPort) return 443;
  final p = uri.port;
  if (p <= 0 || p > 65535) throw LinkParseException('Некорректный порт', link);
  return p;
}

String _host(Uri uri, String link) {
  final h = uri.host;
  if (h.isEmpty) throw LinkParseException('Не указан адрес сервера', link);
  return h;
}

String _name(Uri uri, String fallback) {
  final f = uri.fragment;
  if (f.isEmpty) return fallback;
  return _decode(f).trim();
}

bool _truthy(String? v) => v != null && (v == '1' || v.toLowerCase() == 'true');

Profile parseVless(String link) {
  final uri = _parseUri(link);
  final uuid = _decode(uri.userInfo);
  if (uuid.isEmpty) throw LinkParseException('Не указан UUID', link);
  final host = _host(uri, link);
  final port = _port(uri, link);
  final q = uri.queryParameters;

  var transport = (q['type'] ?? 'tcp').toLowerCase();
  if (transport == 'raw') transport = 'tcp';
  if (transport == 'xhttp' || transport == 'splithttp') {
    throw LinkParseException('XHTTP не поддерживается ядром sing-box', link);
  }
  if (!const ['tcp', 'grpc', 'ws'].contains(transport)) {
    throw LinkParseException('Транспорт "$transport" пока не поддерживается', link);
  }
  final security = (q['security'] ?? 'none').toLowerCase();
  if (!const ['none', 'tls', 'reality'].contains(security)) {
    throw LinkParseException('Неизвестный security "$security"', link);
  }
  final pbk = q['pbk'] ?? '';
  if (security == 'reality' && pbk.isEmpty) {
    throw LinkParseException('Для Reality нужен pbk (публичный ключ)', link);
  }
  final alpn = (q['alpn'] ?? '').split(',').map((e) => e.trim()).where((e) => e.isNotEmpty).toList();

  return Profile(
    name: _name(uri, host),
    type: ProfileType.vless,
    server: host,
    port: port,
    uuid: uuid,
    flow: q['flow'] ?? '',
    security: security,
    sni: q['sni'] ?? q['peer'] ?? '',
    fingerprint: q['fp'] ?? '',
    publicKey: pbk,
    shortId: q['sid'] ?? '',
    alpn: alpn,
    transport: transport,
    serviceName: q['serviceName'] ?? '',
    path: q['path'] ?? '',
    hostHeader: q['host'] ?? '',
  );
}

Profile parseHysteria2(String link) {
  final uri = _parseUri(link);
  final password = _decode(uri.userInfo);
  if (password.isEmpty) throw LinkParseException('Не указан пароль', link);
  final host = _host(uri, link);
  final port = _port(uri, link);
  final q = uri.queryParameters;
  final obfs = (q['obfs'] ?? '').toLowerCase();
  if (obfs.isNotEmpty && obfs != 'salamander') {
    throw LinkParseException('Неизвестный obfs "$obfs"', link);
  }
  final obfsPassword = q['obfs-password'] ?? '';
  if (obfs == 'salamander' && obfsPassword.isEmpty) {
    throw LinkParseException('Для salamander нужен obfs-password', link);
  }
  return Profile(
    name: _name(uri, host),
    type: ProfileType.hysteria2,
    server: host,
    port: port,
    password: password,
    sni: q['sni'] ?? q['peer'] ?? '',
    obfs: obfs,
    obfsPassword: obfsPassword,
    insecure: _truthy(q['insecure']) || _truthy(q['allowInsecure']),
    alpn: (q['alpn'] ?? '').split(',').where((e) => e.isNotEmpty).toList(),
  );
}

/// Tries to decode a base64 (standard or URL-safe, padded or not) body.
String? tryDecodeBase64(String body) {
  final compact = body.replaceAll(RegExp(r'\s'), '');
  if (compact.isEmpty || compact.contains('://')) return null;
  if (!RegExp(r'^[A-Za-z0-9+/=_-]+$').hasMatch(compact)) return null;
  var normalized = compact.replaceAll('-', '+').replaceAll('_', '/').replaceAll('=', '');
  normalized = normalized.padRight((normalized.length + 3) ~/ 4 * 4, '=');
  try {
    return utf8.decode(base64.decode(normalized));
  } catch (_) {
    return null;
  }
}

/// Parses a multi-line paste or a (possibly base64 encoded) subscription body.
/// Unknown / broken lines are reported in [ParseResult.errors].
ParseResult parseMany(String text) {
  final decoded = tryDecodeBase64(text) ?? text;
  final profiles = <Profile>[];
  final errors = <String>[];
  for (final raw in decoded.split(RegExp(r'[\r\n]+'))) {
    final line = raw.trim();
    if (line.isEmpty || line.startsWith('#') || line.startsWith('//')) continue;
    try {
      profiles.add(parseLink(line));
    } on FormatException catch (e) {
      errors.add('${e.message}: ${_shorten(line)}');
    }
  }
  return ParseResult(profiles, errors);
}

String _shorten(String s) => s.length > 40 ? '${s.substring(0, 40)}…' : s;
