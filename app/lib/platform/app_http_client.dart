import 'dart:io';

/// Port of the local mixed inbound while the app is connected in system proxy
/// mode, otherwise null. The app binds it once at startup.
int? Function()? _localProxyPortReader;

void bindAppLocalProxyPort(int? Function()? reader) {
  _localProxyPortReader = reader;
}

/// Local proxy port the app's own HTTP requests should use right now.
int? activeAppLocalProxyPort() {
  try {
    return _localProxyPortReader?.call();
  } catch (_) {
    return null;
  }
}

/// Proxy directive for an app request. In system proxy mode Dart's HttpClient
/// ignores the OS proxy settings, so without this the request (and its DNS
/// lookup) would go out directly.
String appHttpProxyDirective(int? localProxyPort) =>
    localProxyPort == null ? 'DIRECT' : 'PROXY 127.0.0.1:$localProxyPort';

/// HttpClient for the app's own requests: subscription updates, release checks
/// and rule-set downloads. While connected in system proxy mode they go through
/// the local proxy and therefore through the VPN. Disconnected or in TUN mode
/// the default behaviour is kept.
HttpClient createAppHttpClient({int? localProxyPort, bool useActiveProxy = true}) {
  final client = HttpClient();
  final port = localProxyPort ?? (useActiveProxy ? activeAppLocalProxyPort() : null);
  if (port != null) {
    client.findProxy = (_) => appHttpProxyDirective(port);
  }
  return client;
}
