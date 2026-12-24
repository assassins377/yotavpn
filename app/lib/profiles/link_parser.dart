import 'dart:convert';

import 'profile.dart';
import 'xhttp_ranges.dart';

/// One rejected link with a human readable (Russian) reason.
class LinkError {
  LinkError(this.index, this.preview, this.reason);

  /// 1-based number of the link in the pasted text.
  final int index;

  /// Link with secrets (uuid / password / keys) hidden.
  final String preview;
  final String reason;

  @override
  String toString() => 'Ссылка №$index ($preview): $reason';
}

/// Result of parsing a paste / subscription body.
class ParseResult {
  ParseResult(this.profiles, this.errors);
  final List<Profile> profiles;
  final List<LinkError> errors;
}

class LinkParseException extends FormatException {
  const LinkParseException(super.message, [super.source]);
}

const _schemes =
    'vless|vmess|trojan|ss|ssr|hysteria2|hysteria|hy2|hy|tuic|anytls|wireguard|wg|socks5|socks|mieru|naive\\+https';
final _schemeRe = RegExp('(?<![A-Za-z0-9])(?:$_schemes)://', caseSensitive: false);
final _anySchemeRe = RegExp(r'^([A-Za-z][A-Za-z0-9+.\-]*)://');

// ---------------------------------------------------------------- helpers

/// Percent-decoding that never throws: invalid sequences stay as they are.
String _decode(String s) {
  if (!s.contains('%')) return s;
  return s.replaceAllMapped(RegExp(r'(?:%[0-9A-Fa-f]{2})+'), (m) {
    final hex = m[0]!;
    final bytes = <int>[];
    for (var i = 0; i < hex.length; i += 3) {
      bytes.add(int.parse(hex.substring(i + 1, i + 3), radix: 16));
    }
    return utf8.decode(bytes, allowMalformed: true);
  });
}

String _norm(String key) => key.toLowerCase().replaceAll('-', '_');

class _Link {
  _Link(this.scheme, this.userInfo, this.host, this.portSpec, this.query, this.fragment);
  final String scheme;

  /// Percent-decoded user info ("" when absent).
  final String userInfo;
  final String host;
  final String? portSpec;

  /// Keys are normalised: lower-case, '-' -> '_'.
  final Map<String, String> query;
  final String fragment;

  String q(String key, [String alt1 = '', String alt2 = '', String alt3 = '']) {
    for (final k in [key, alt1, alt2, alt3]) {
      if (k.isEmpty) continue;
      final v = query[_norm(k)];
      if (v != null && v.isNotEmpty) return v;
    }
    return '';
  }

  bool flag(String key, [String alt1 = '', String alt2 = '']) {
    final v = q(key, alt1, alt2).toLowerCase();
    return v == '1' || v == 'true' || v == 'yes';
  }
}

Map<String, String> _parseQuery(String qs) {
  final m = <String, String>{};
  if (qs.isEmpty) return m;
  for (final part in qs.split('&')) {
    if (part.isEmpty) continue;
    final eq = part.indexOf('=');
    final k = eq < 0 ? part : part.substring(0, eq);
    final v = eq < 0 ? '' : part.substring(eq + 1);
    m[_norm(_decode(k).trim())] = _decode(v).trim();
  }
  return m;
}

/// Splits scheme://[userinfo@]host[:ports][/][?query][#fragment] without
/// Uri.parse, which rejects port ranges and several characters seen in the wild.
_Link _split(String link, String link0) {
  final m = RegExp(r'^([A-Za-z][A-Za-z0-9+.\-]*)://(.*)$', dotAll: true).firstMatch(link);
  if (m == null) throw LinkParseException('Некорректная ссылка', link0);
  var rest = m[2]!;
  var fragment = '';
  final h = rest.indexOf('#');
  if (h >= 0) {
    fragment = _decode(rest.substring(h + 1)).trim();
    rest = rest.substring(0, h);
  }
  var qs = '';
  final qi = rest.indexOf('?');
  if (qi >= 0) {
    qs = rest.substring(qi + 1);
    rest = rest.substring(0, qi);
  }
  final slash = rest.indexOf('/');
  if (slash >= 0) rest = rest.substring(0, slash);
  var userInfo = '';
  final at = rest.lastIndexOf('@');
  if (at >= 0) {
    userInfo = _decode(rest.substring(0, at));
    rest = rest.substring(at + 1);
  }
  String host;
  String? ports;
  if (rest.startsWith('[')) {
    final close = rest.indexOf(']');
    if (close < 0) throw LinkParseException('Некорректный IPv6-адрес. Заключите адрес в квадратные скобки.', link0);
    host = rest.substring(1, close);
    final tail = rest.substring(close + 1);
    if (tail.startsWith(':')) ports = tail.substring(1);
  } else if (':'.allMatches(rest).length > 1) {
    host = rest; // bare IPv6 without a port
  } else {
    final c = rest.lastIndexOf(':');
    if (c >= 0) {
      host = rest.substring(0, c);
      ports = rest.substring(c + 1);
    } else {
      host = rest;
    }
  }
  return _Link(m[1]!.toLowerCase(), userInfo, host.trim(), ports, _parseQuery(qs), fragment);
}

class _Ports {
  _Ports(this.single, this.ranges);
  final int? single;

  /// sing-box notation "from:to".
  final List<String> ranges;
}

int _checkPort(String s, String link) {
  final p = int.tryParse(s.trim());
  if (p == null || p <= 0 || p > 65535) throw LinkParseException('Некорректный порт. Укажите число от 1 до 65535.', link);
  return p;
}

/// Parses "443", "20000-30000", "443,20000-30000", "20000:30000".
///
/// A list of only single ports collapses to [ _Ports.single ] unless
/// [keepSingleRanges] is set. Hysteria2 uses that to hop across 443,8443
/// as well as across a real range.
_Ports _parsePorts(String? spec, String link, {bool keepSingleRanges = false}) {
  if (spec == null || spec.trim().isEmpty) return _Ports(null, const []);
  int? single;
  final ranges = <String>[];
  for (final tok in spec.split(',')) {
    final t = tok.trim();
    if (t.isEmpty) continue;
    final sep = t.contains('-') ? '-' : (t.contains(':') ? ':' : '');
    if (sep.isEmpty) {
      final p = _checkPort(t, link);
      single ??= p;
      ranges.add('$p:$p');
    } else {
      final parts = t.split(sep);
      if (parts.length != 2) throw LinkParseException('Некорректный диапазон портов "$t"', link);
      final a = _checkPort(parts[0], link);
      final b = _checkPort(parts[1], link);
      if (a > b) throw LinkParseException('Некорректный диапазон портов "$t"', link);
      ranges.add('$a:$b');
    }
  }
  final onlySingles = ranges.every((r) => r.split(':')[0] == r.split(':')[1]);
  return _Ports(single, !keepSingleRanges && onlySingles ? const [] : ranges);
}

String _hostOf(_Link l, String link) {
  if (l.host.isEmpty) throw LinkParseException('Не указан адрес сервера', link);
  return l.host;
}

int _portOf(_Link l, String link) {
  final p = _parsePorts(l.portSpec, link);
  if (p.single != null) return p.single!;
  if (p.ranges.isNotEmpty) return int.parse(p.ranges.first.split(':').first);
  return 443;
}

String _nameOf(_Link l) => l.fragment.isEmpty ? l.host : l.fragment;

List<String> _alpnOf(String v) => v.split(',').map((e) => e.trim()).where((e) => e.isNotEmpty).toList();

/// Certificate pinning parameters (Hysteria2 `pinSHA256`, Xray `pcs`).
/// The pinned core (sing-box) cannot verify a certificate by its SHA-256 hash,
/// so a link that asks for pinning is rejected instead of silently connecting
/// without it (e.g. with `insecure=1`, which would disable verification).
const _certPinKeys = {'pinsha256', 'pin_sha256', 'pcs'};

void _rejectCertPin(_Link l, String link) {
  for (final e in l.query.entries) {
    if (_certPinKeys.contains(e.key) && e.value.trim().isNotEmpty) {
      throw LinkParseException(
        'Проверка сертификата по отпечатку (pinSHA256) пока не поддерживается. '
        'Ссылка отклонена, чтобы подключение не работало без проверки сертификата сервера; '
        'используйте ссылку без pinSHA256',
        link,
      );
    }
  }
}

/// Fields shared by VLESS / Trojan / VMess (TLS + transport).
class _Common {
  String security = 'none';
  String sni = '';
  String fp = '';
  String pbk = '';
  String sid = '';
  List<String> alpn = const [];
  String transport = 'tcp';
  String serviceName = '';
  String path = '';
  String host = '';
  bool insecure = false;
  String xhttpMode = '';
  String xPaddingBytes = '';
  String scMaxEachPostBytes = '';
  String scMinPostsIntervalMs = '';
}

_Common _common(_Link l, String link, {required String defaultSecurity}) {
  _rejectCertPin(l, link);
  final c = _Common();
  var type = l.q('type', 'net', 'network').toLowerCase();
  // Absent type means plain TCP (Xray default).
  if (type.isEmpty || type == 'raw' || type == 'tcp') {
    type = 'tcp';
    final header = l.q('headerType', 'header_type').toLowerCase();
    if (header.isNotEmpty && header != 'none') {
      throw LinkParseException('TCP с HTTP-обфускацией (headerType=$header) не поддерживается', link);
    }
  }
  switch (type) {
    case 'xhttp':
    case 'splithttp':
      c.transport = 'xhttp';
      _readXhttp(c, l, link);
    case 'tcp':
    case 'ws':
    case 'grpc':
    case 'httpupgrade':
      c.transport = type;
    case 'h2':
    case 'http':
      c.transport = 'http';
    case 'websocket':
      c.transport = 'ws';
    case 'gun':
      c.transport = 'grpc';
    default:
      throw LinkParseException('Транспорт "$type" не поддерживается ядром sing-box', link);
  }
  var security = l.q('security', 'tls').toLowerCase();
  if (security == '1' || security == 'true') security = 'tls';
  if (security.isEmpty) security = defaultSecurity;
  if (security == 'xtls') security = 'tls';
  if (!const ['none', 'tls', 'reality'].contains(security)) {
    throw LinkParseException('Неизвестный security "$security"', link);
  }
  c.security = security;
  c.sni = l.q('sni', 'peer', 'servername', 'server_name');
  c.fp = l.q('fp', 'fingerprint');
  c.pbk = l.q('pbk', 'publickey', 'public_key');
  c.sid = l.q('sid', 'shortid', 'short_id');
  c.alpn = _alpnOf(l.q('alpn'));
  c.serviceName = l.q('serviceName', 'service_name');
  c.path = l.q('path');
  c.host = l.q('host');
  c.insecure = l.flag('allowInsecure', 'insecure', 'skip_cert_verify');
  if (security == 'reality' && c.pbk.isEmpty) {
    throw LinkParseException('Для Reality не указан pbk (публичный ключ). Запросите полную ссылку у поставщика.', link);
  }
  if (c.transport == 'grpc' && c.serviceName.isEmpty && c.path.isNotEmpty && !c.path.startsWith('/')) {
    c.serviceName = c.path;
  }
  if (c.transport == 'xhttp' && c.alpn.length == 1 && c.alpn.single.toLowerCase() == 'h3') {
    throw LinkParseException('XHTTP поверх HTTP/3 не поддерживается', link);
  }
  if (c.transport == 'xhttp' && c.xhttpMode == 'stream-one' && c.security != 'tls' && c.security != 'reality') {
    throw LinkParseException('Режим XHTTP stream-one требует TLS или Reality', link);
  }
  return c;
}

const _xhttpModes = {'auto', 'packet-up', 'stream-up', 'stream-one'};
const _xhttpExtraKeys = {'xPaddingBytes', 'scMaxEachPostBytes', 'scMinPostsIntervalMs'};

void _readXhttp(_Common c, _Link l, String link) {
  var mode = l.q('mode').toLowerCase();
  if (mode.isEmpty) mode = 'auto';
  if (!_xhttpModes.contains(mode)) {
    throw LinkParseException('Неизвестный режим XHTTP "$mode"', link);
  }
  c.xhttpMode = mode;
  final raw = l.q('extra');
  if (raw.isEmpty) return;
  final text = _decodeExtra(raw);
  if (text == null) {
    throw LinkParseException('Поле extra ссылки XHTTP не разбирается', link);
  }
  final Object? decoded;
  try {
    decoded = jsonDecode(text);
  } on FormatException {
    throw LinkParseException('Поле extra ссылки XHTTP не разбирается', link);
  }
  if (decoded is! Map) {
    throw LinkParseException('Поле extra ссылки XHTTP не разбирается', link);
  }
  if (decoded.containsKey('downloadSettings')) {
    throw LinkParseException('Раздельные адреса загрузки и отдачи XHTTP не поддерживаются', link);
  }
  for (final key in decoded.keys) {
    if (!_xhttpExtraKeys.contains(key)) {
      throw LinkParseException('Параметр XHTTP «$key» не поддерживается', link);
    }
  }
  final Map fields = decoded;
  String read(String key) {
    if (!fields.containsKey(key)) return '';
    final value = _extraRange(fields[key]);
    if (value.isEmpty) throw LinkParseException('Некорректное поле XHTTP $key', link);
    return value;
  }
  c.xPaddingBytes = read('xPaddingBytes');
  c.scMaxEachPostBytes = read('scMaxEachPostBytes');
  c.scMinPostsIntervalMs = read('scMinPostsIntervalMs');
  final error = xhttpRangeError(c.xPaddingBytes, c.scMaxEachPostBytes, c.scMinPostsIntervalMs);
  if (error != null) throw LinkParseException(error, link);
}

String? _decodeExtra(String raw) {
  final pad = (4 - raw.length % 4) % 4;
  final padded = raw.padRight(raw.length + pad, '=');
  for (final codec in [base64Url, base64]) {
    try {
      return utf8.decode(codec.decode(padded));
    } on FormatException {
      continue;
    }
  }
  return null;
}

String _extraRange(Object? value) {
  if (value is Map) {
    final from = value['from'] ?? value['From'];
    final to = value['to'] ?? value['To'];
    if (from != null && to != null) return '$from-$to';
  }
  if (value is String) return value;
  if (value is num) return value.toString();
  return '';
}

Profile _applyCommon(
  ProfileType type,
  _Link l,
  String link,
  _Common c, {
  String uuid = '',
  String flow = '',
  String password = '',
  String name = '',
  String cipher = '',
  int alterId = 0,
}) => Profile(
  name: name.isEmpty ? _nameOf(l) : name,
  type: type,
  server: _hostOf(l, link),
  port: _portOf(l, link),
  uuid: uuid,
  flow: flow,
  password: password,
  security: c.security,
  sni: c.sni,
  fingerprint: c.fp,
  publicKey: c.pbk,
  shortId: c.sid,
  alpn: c.alpn,
  transport: c.transport,
  serviceName: c.serviceName,
  path: c.path,
  hostHeader: c.host,
  xhttpMode: c.xhttpMode,
  xPaddingBytes: c.xPaddingBytes,
  scMaxEachPostBytes: c.scMaxEachPostBytes,
  scMinPostsIntervalMs: c.scMinPostsIntervalMs,
  insecure: c.insecure,
  cipher: cipher,
  alterId: alterId,
);

// ---------------------------------------------------------------- protocols

Profile parseVless(String link) {
  final l = _split(link, link);
  if (l.userInfo.isEmpty) throw LinkParseException('Не указан UUID', link);
  final enc = l.q('encryption').toLowerCase();
  if (enc.isNotEmpty && enc != 'none') {
    throw LinkParseException('VLESS encryption ($enc) не поддерживается ядром sing-box', link);
  }
  final c = _common(l, link, defaultSecurity: 'none');
  final flow = l.q('flow');
  if (c.transport == 'xhttp' && flow.toLowerCase().contains('vision')) {
    throw LinkParseException('XHTTP не совмещается с flow xtls-rprx-vision', link);
  }
  return _applyCommon(ProfileType.vless, l, link, c, uuid: l.userInfo, flow: flow);
}

Profile parseTrojan(String link) {
  final l = _split(link, link);
  if (l.userInfo.isEmpty) throw LinkParseException('Не указан пароль', link);
  final c = _common(l, link, defaultSecurity: 'tls');
  return _applyCommon(ProfileType.trojan, l, link, c, password: l.userInfo);
}

Profile parseHysteria2(String link) {
  final l = _split(link, link);
  _rejectCertPin(l, link);
  // Password is the whole userinfo ("user:pass" stays intact); `auth` is an alias.
  final password = l.userInfo.isNotEmpty ? l.userInfo : l.q('auth', 'password');
  final host = _hostOf(l, link);
  final ports = _parsePorts(l.portSpec, link, keepSingleRanges: true);
  final extra = _parsePorts(
    [l.q('mport', 'ports'), ''].where((e) => e.isNotEmpty).join(','),
    link,
    keepSingleRanges: true,
  );
  final seen = <String>{};
  final ranges = <String>[
    for (final range in [...ports.ranges, ...extra.ranges])
      if (seen.add(range)) range,
  ];
  final hopping = ranges.length > 1 || ranges.any((range) {
    final bounds = range.split(':');
    return bounds.length != 2 || bounds[0] != bounds[1];
  });
  final port = ports.single ?? (ranges.isNotEmpty ? int.parse(ranges.first.split(':').first) : 443);
  var obfs = l.q('obfs').toLowerCase();
  if (obfs == 'none') obfs = '';
  if (obfs.isNotEmpty && obfs != 'salamander') {
    throw LinkParseException('Неизвестный obfs "$obfs" (поддерживается только salamander)', link);
  }
  final obfsPassword = l.q('obfs_password', 'obfspassword');
  if (obfs == 'salamander' && obfsPassword.isEmpty) {
    throw LinkParseException('Для salamander не указан obfs-password', link);
  }
  var hop = l.q('hop_interval', 'hopinterval');
  if (RegExp(r'^\d+$').hasMatch(hop)) hop = '${hop}s';
  return Profile(
    name: _nameOf(l),
    type: ProfileType.hysteria2,
    server: host,
    port: port,
    password: password,
    sni: l.q('sni', 'peer', 'servername'),
    obfs: obfs,
    obfsPassword: obfsPassword,
    insecure: l.flag('insecure', 'allowInsecure', 'skip_cert_verify'),
    alpn: _alpnOf(l.q('alpn')),
    serverPorts: hopping ? ranges : const [],
    hopInterval: hop,
    upMbps: parseMbps(l.q('upmbps', 'up')),
    downMbps: parseMbps(l.q('downmbps', 'down')),
  );
}

/// Parses a bandwidth value like `50`, `50mbps`, `50 Mbps`, `100m`, `1gbps`
/// into Mbit/s. Returns null for empty, zero, negative or unparsable values.
int? parseMbps(String raw) {
  final m = RegExp(
    r'^\s*(\d+(?:\.\d+)?)\s*(m|mb|mbps|mbit|mbit/s|mb/s|g|gb|gbps|gbit|gbit/s|gb/s)?\s*$',
    caseSensitive: false,
  ).firstMatch(raw);
  if (m == null) return null;
  var v = double.parse(m[1]!);
  if ((m[2] ?? '').toLowerCase().startsWith('g')) v *= 1000;
  final n = v.round();
  return n > 0 ? n : null;
}

Profile parseTuic(String link) {
  final l = _split(link, link);
  final colon = l.userInfo.indexOf(':');
  final uuid = colon < 0 ? l.userInfo : l.userInfo.substring(0, colon);
  final password = colon < 0 ? '' : l.userInfo.substring(colon + 1);
  if (uuid.isEmpty) throw LinkParseException('Не указан UUID', link);
  _rejectCertPin(l, link);
  return Profile(
    name: _nameOf(l),
    type: ProfileType.tuic,
    server: _hostOf(l, link),
    port: _portOf(l, link),
    uuid: uuid,
    password: password,
    sni: l.q('sni', 'peer', 'servername'),
    alpn: _alpnOf(l.q('alpn')),
    congestion: l.q('congestion_control', 'congestion', 'cc'),
    udpRelayMode: l.q('udp_relay_mode', 'udp_relay'),
    insecure: l.flag('allow_insecure', 'allowInsecure', 'insecure'),
  );
}

const ssMethods = {
  '2022-blake3-aes-128-gcm',
  '2022-blake3-aes-256-gcm',
  '2022-blake3-chacha20-poly1305',
  'none',
  'aes-128-gcm',
  'aes-192-gcm',
  'aes-256-gcm',
  'chacha20-ietf-poly1305',
  'xchacha20-ietf-poly1305',
  'aes-128-ctr',
  'aes-192-ctr',
  'aes-256-ctr',
  'aes-128-cfb',
  'aes-192-cfb',
  'aes-256-cfb',
  'rc4-md5',
  'chacha20-ietf',
  'xchacha20',
};

Profile parseShadowsocks(String link) {
  final body = link.substring(link.indexOf('://') + 3);
  var main = body;
  var fragment = '';
  var qs = '';
  final h = main.indexOf('#');
  if (h >= 0) {
    fragment = main.substring(h);
    main = main.substring(0, h);
  }
  final qi = main.indexOf('?');
  if (qi >= 0) {
    qs = main.substring(qi);
    main = main.substring(0, qi);
  }
  _Link l;
  if (main.contains('@')) {
    // SIP002: ss://[base64(method:pass) | method:pass]@host:port/?plugin=..#name
    final raw = _split('ss://$main$qs$fragment', link);
    var cred = raw.userInfo;
    if (!cred.contains(':')) {
      final dec = tryDecodeBase64(cred, allowLink: true);
      if (dec == null || !dec.contains(':')) throw LinkParseException('Не удалось разобрать method:password', link);
      cred = dec;
    }
    l = _Link('ss', cred, raw.host, raw.portSpec, raw.query, raw.fragment);
  } else {
    // Legacy: ss://base64(method:pass@host:port)#name
    final dec = tryDecodeBase64(_decode(main), allowLink: true);
    if (dec == null || !dec.contains('@')) {
      throw LinkParseException('Не удалось декодировать base64 в ссылке ss://', link);
    }
    final raw = _split('ss://$dec$qs$fragment', link);
    l = raw;
  }
  final colon = l.userInfo.indexOf(':');
  if (colon <= 0) throw LinkParseException('Не указан метод шифрования или пароль', link);
  final method = l.userInfo.substring(0, colon).toLowerCase();
  final password = l.userInfo.substring(colon + 1);
  if (!ssMethods.contains(method)) {
    throw LinkParseException('Метод шифрования "$method" не поддерживается ядром sing-box', link);
  }
  var plugin = '';
  var pluginOpts = '';
  final pl = l.q('plugin');
  if (pl.isNotEmpty) {
    final semi = pl.indexOf(';');
    plugin = (semi < 0 ? pl : pl.substring(0, semi)).trim();
    pluginOpts = semi < 0 ? '' : pl.substring(semi + 1);
    if (plugin == 'simple-obfs') plugin = 'obfs-local';
    if (plugin != 'obfs-local' && plugin != 'v2ray-plugin') {
      throw LinkParseException('Плагин Shadowsocks "$plugin" не поддерживается', link);
    }
  }
  return Profile(
    name: _nameOf(l),
    type: ProfileType.shadowsocks,
    server: _hostOf(l, link),
    port: _portOf(l, link),
    method: method,
    password: password,
    plugin: plugin,
    pluginOpts: pluginOpts,
  );
}

Profile parseVmess(String link) {
  final body = link.substring(link.indexOf('://') + 3);
  final beforeQuery = body.split(RegExp('[?#]')).first;
  if (beforeQuery.contains('@')) {
    // Newer URI style: vmess://uuid@host:port?type=ws&security=tls...
    final l = _split(link, link);
    final c = _common(l, link, defaultSecurity: 'none');
    return _applyCommon(
      ProfileType.vmess,
      l,
      link,
      c,
      uuid: l.userInfo,
      cipher: l.q('encryption', 'scy'),
      alterId: int.tryParse(l.q('aid', 'alterid')) ?? 0,
    );
  }
  final h = body.indexOf('#');
  final payload = _decode(h >= 0 ? body.substring(0, h) : body);
  final frag = h >= 0 ? _decode(body.substring(h + 1)).trim() : '';
  final dec = tryDecodeBase64(payload, allowLink: true);
  if (dec == null) throw LinkParseException('Не удалось декодировать base64 в ссылке vmess://', link);
  Map<String, dynamic> j;
  try {
    j = jsonDecode(dec) as Map<String, dynamic>;
  } catch (_) {
    throw LinkParseException('Внутри vmess:// не JSON', link);
  }
  String s(String k) => (j[k] ?? '').toString().trim();
  final net = s('net').toLowerCase();
  final tlsOn = s('tls').toLowerCase();
  final query = <String, String>{
    'type': net.isEmpty ? 'tcp' : net,
    'security': (tlsOn == 'tls' || tlsOn == '1' || tlsOn == 'true') ? 'tls' : 'none',
    'sni': s('sni'),
    'host': s('host'),
    'path': s('path'),
    'alpn': s('alpn'),
    'fp': s('fp'),
    'headertype': s('type'),
    'allowinsecure': s('allowInsecure').isNotEmpty ? s('allowInsecure') : s('insecure'),
  };
  if (net == 'grpc') query['servicename'] = s('path');
  final host = s('add');
  if (host.isEmpty) throw LinkParseException('Не указан адрес сервера (add)', link);
  final id = s('id');
  if (id.isEmpty) throw LinkParseException('Не указан UUID (id)', link);
  final l = _Link('vmess', id, host, s('port'), query, s('ps'));
  final c = _common(l, link, defaultSecurity: 'none');
  return _applyCommon(
    ProfileType.vmess,
    l,
    link,
    c,
    uuid: id,
    name: s('ps').isEmpty ? frag : s('ps'),
    cipher: s('scy'),
    alterId: int.tryParse(s('aid')) ?? 0,
  );
}

// ---------------------------------------------------------------- entry points

/// Parses a single link of any supported protocol.
Profile parseLink(String input) {
  final link = _clean(input);
  final m = _anySchemeRe.firstMatch(link);
  if (m == null) {
    throw LinkParseException(
      'Не похоже на ссылку профиля (ожидается vless://, hy2://, tuic://, ss://, trojan://, vmess://)',
      link,
    );
  }
  switch (m[1]!.toLowerCase()) {
    case 'vless':
      return parseVless(link);
    case 'hy2':
    case 'hysteria2':
      return parseHysteria2(link);
    case 'tuic':
      return parseTuic(link);
    case 'ss':
      return parseShadowsocks(link);
    case 'trojan':
      return parseTrojan(link);
    case 'vmess':
      return parseVmess(link);
    case 'http':
      throw LinkParseException('Для подписок нужна HTTPS-ссылка. Добавьте её в разделе «Профили → Подписки».', link);
    case 'https':
      throw LinkParseException('Добавьте адрес подписки в разделе «Профили → Подписки».', link);
    case 'hysteria':
    case 'hy':
      throw LinkParseException('Hysteria 1 не поддерживается, нужна ссылка hy2:// (Hysteria2)', link);
    default:
      throw LinkParseException('Протокол "${m[1]}://" пока не поддерживается', link);
  }
}

/// Removes invisible characters, HTML-escaped ampersands and surrounding noise
/// (Android clipboard, messengers).
String _clean(String s) {
  var t = s.replaceAll(RegExp('[\u200B-\u200F\u2060\uFEFF\u202A-\u202E]'), '').replaceAll('\u00A0', ' ');
  t = t.replaceAll('&amp;', '&').trim();
  while (t.length > 1 && '"\'`<>()'.contains(t[0]) && '"\'`<>()'.contains(t[t.length - 1])) {
    t = t.substring(1, t.length - 1).trim();
  }
  return t;
}

/// Tries to decode a base64 (standard or URL-safe, padded or not) string.
/// With [allowLink] false, text that looks like links is never decoded.
String? tryDecodeBase64(String body, {bool allowLink = false}) {
  final compact = body.replaceAll(RegExp(r'\s'), '');
  if (compact.isEmpty || (!allowLink && compact.contains('://'))) return null;
  if (!RegExp(r'^[A-Za-z0-9+/=_-]+$').hasMatch(compact)) return null;
  var normalized = compact.replaceAll('-', '+').replaceAll('_', '/').replaceAll('=', '');
  if (normalized.length % 4 == 1) return null;
  normalized = normalized.padRight((normalized.length + 3) ~/ 4 * 4, '=');
  try {
    return utf8.decode(base64.decode(normalized));
  } catch (_) {
    return null;
  }
}

String redact(String link) {
  final m = RegExp(r'^([A-Za-z][A-Za-z0-9+.\-]*)://([^?#]*)(?:\?[^#]*)?(?:#(.*))?$', dotAll: true).firstMatch(link);
  if (m == null) return link.length > 30 ? '${link.substring(0, 30)}…' : link;
  final scheme = m[1]!.toLowerCase();
  var auth = m[2]!;
  final at = auth.lastIndexOf('@');
  if (at >= 0) {
    auth = '***@${auth.substring(at + 1)}';
  } else if ((scheme == 'vmess' || scheme == 'ss') && auth.length > 8) {
    auth = '…';
  }
  final slash = auth.indexOf('/');
  if (slash > 0) auth = auth.substring(0, slash);
  final name = m[3] == null || m[3]!.isEmpty ? '' : ' #${_decode(m[3]!).trim()}';
  final out = '$scheme://$auth$name';
  return out.length > 70 ? '${out.substring(0, 70)}…' : out;
}

/// Parses a multi-line paste or a (possibly base64 encoded) subscription body.
/// Every rejected link produces a [LinkError] with a specific reason.
ParseResult parseMany(String text) {
  final cleaned = _clean(text);
  final decoded = tryDecodeBase64(cleaned) ?? cleaned;
  final profiles = <Profile>[];
  final errors = <LinkError>[];
  var index = 0;
  for (final rawLine in decoded.split(RegExp(r'[\r\n\u2028\u2029]+'))) {
    final line = _clean(rawLine);
    if (line.isEmpty) continue;
    final matches = _schemeRe.allMatches(line).toList();
    final items = <String>[];
    if (matches.isEmpty) {
      if (line.startsWith('#') || line.startsWith('//')) continue;
      items.add(line);
    } else {
      for (var i = 0; i < matches.length; i++) {
        final end = i + 1 < matches.length ? matches[i + 1].start : line.length;
        items.add(_clean(line.substring(matches[i].start, end)));
      }
    }
    for (final item in items) {
      index++;
      try {
        profiles.add(parseLink(item));
      } on FormatException catch (e) {
        errors.add(LinkError(index, redact(item), e.message));
      } catch (e) {
        errors.add(LinkError(index, redact(item), 'Внутренняя ошибка разбора: $e'));
      }
    }
  }
  return ParseResult(profiles, errors);
}
