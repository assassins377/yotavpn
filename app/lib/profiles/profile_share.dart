import 'dart:convert';

import 'profile.dart';

/// Share link for a profile. The result contains the profile secret.
String profileShareLink(Profile profile) {
  switch (profile.type) {
    case ProfileType.hysteria2:
      return _link('hy2', profile.password, profile, {
        if (profile.obfs.isNotEmpty) 'obfs': profile.obfs,
        if (profile.obfsPassword.isNotEmpty) 'obfs-password': profile.obfsPassword,
        if (profile.sni.isNotEmpty) 'sni': profile.sni,
        if (profile.insecure) 'insecure': '1',
        if (profile.alpn.isNotEmpty) 'alpn': profile.alpn.join(','),
        if (profile.hopInterval.isNotEmpty) 'hop-interval': profile.hopInterval,
        if (profile.serverPorts.isNotEmpty) 'mport': profile.serverPorts.join(','),
        if (profile.upMbps != null) 'upmbps': '${profile.upMbps}',
        if (profile.downMbps != null) 'downmbps': '${profile.downMbps}',
      });
    case ProfileType.vless:
      return _link('vless', profile.uuid, profile, {
        'encryption': 'none',
        'type': profile.transport,
        if (profile.flow.isNotEmpty) 'flow': profile.flow,
        ..._transportQuery(profile),
      });
    case ProfileType.trojan:
      return _link('trojan', profile.password, profile, {'type': profile.transport, ..._transportQuery(profile)});
    case ProfileType.tuic:
      final user = '${Uri.encodeComponent(profile.uuid)}:${Uri.encodeComponent(profile.password)}';
      return _link(
        'tuic',
        '',
        profile,
        {
          if (profile.sni.isNotEmpty) 'sni': profile.sni,
          if (profile.alpn.isNotEmpty) 'alpn': profile.alpn.join(','),
          if (profile.congestion.isNotEmpty) 'congestion_control': profile.congestion,
          if (profile.udpRelayMode.isNotEmpty) 'udp_relay_mode': profile.udpRelayMode,
          if (profile.insecure) 'allow_insecure': '1',
        },
        user: user,
      );
    case ProfileType.shadowsocks:
      return _link('ss', '${profile.method}:${profile.password}', profile, {
        if (profile.plugin.isNotEmpty)
          'plugin': profile.pluginOpts.isEmpty ? profile.plugin : '${profile.plugin};${profile.pluginOpts}',
      });
    case ProfileType.vmess:
      return _link('vmess', profile.uuid, profile, {
        'type': profile.transport,
        if (profile.cipher.isNotEmpty) 'encryption': profile.cipher,
        if (profile.alterId != 0) 'aid': '${profile.alterId}',
        ..._transportQuery(profile),
      });
  }
}

Map<String, String> _transportQuery(Profile profile) => {
  'security': profile.security,
  if (profile.sni.isNotEmpty) 'sni': profile.sni,
  if (profile.fingerprint.isNotEmpty) 'fp': profile.fingerprint,
  if (profile.publicKey.isNotEmpty) 'pbk': profile.publicKey,
  if (profile.shortId.isNotEmpty) 'sid': profile.shortId,
  if (profile.alpn.isNotEmpty) 'alpn': profile.alpn.join(','),
  if (profile.serviceName.isNotEmpty) 'serviceName': profile.serviceName,
  if (profile.path.isNotEmpty) 'path': profile.path,
  if (profile.hostHeader.isNotEmpty) 'host': profile.hostHeader,
  if (profile.insecure) 'allowInsecure': '1',
  if (profile.transport == 'xhttp') 'mode': profile.xhttpMode.isEmpty ? 'auto' : profile.xhttpMode,
  if (profile.transport == 'xhttp' && _xhttpExtra(profile).isNotEmpty) 'extra': _xhttpExtra(profile),
};

String _xhttpExtra(Profile profile) {
  final body = <String, String>{
    if (profile.xPaddingBytes.isNotEmpty) 'xPaddingBytes': profile.xPaddingBytes,
    if (profile.scMaxEachPostBytes.isNotEmpty) 'scMaxEachPostBytes': profile.scMaxEachPostBytes,
    if (profile.scMinPostsIntervalMs.isNotEmpty) 'scMinPostsIntervalMs': profile.scMinPostsIntervalMs,
  };
  if (body.isEmpty) return '';
  return base64Url.encode(utf8.encode(jsonEncode(body)));
}

String _link(String scheme, String secret, Profile profile, Map<String, String> query, {String? user}) {
  final encodedUser = user ?? Uri.encodeComponent(secret);
  final host = profile.server.contains(':') ? '[${profile.server}]' : profile.server;
  final auth = encodedUser.isEmpty ? '$host:${profile.port}' : '$encodedUser@$host:${profile.port}';
  final pairs = [
    for (final entry in query.entries)
      if (entry.value.isNotEmpty) '${entry.key}=${Uri.encodeQueryComponent(entry.value)}',
  ];
  final suffix = pairs.isEmpty ? '' : '?${pairs.join('&')}';
  return '$scheme://$auth$suffix#${Uri.encodeComponent(profile.name)}';
}
