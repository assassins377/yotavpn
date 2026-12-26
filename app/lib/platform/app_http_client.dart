import 'dart:io';

int? Function()? _localProxyPortReader;

void bindAppLocalProxyPort(int? Function()? reader) {
  _localProxyPortReader = reader;
}

void unbindAppLocalProxyPort(int? Function() reader) {
  if (_localProxyPortReader == reader) _localProxyPortReader = null;
}

int? activeAppLocalProxyPort() => _localProxyPortReader?.call();

String appHttpProxyDirective(int? localProxyPort) =>
    localProxyPort == null ? 'DIRECT' : 'PROXY 127.0.0.1:$localProxyPort';

/// One client per operation. Recheck the mixed port on every HTTP request,
/// including redirects. Never retry a proxied operation over a direct socket.
HttpClient createAppHttpClient() {
  int? pinnedPort;
  return HttpClient()
    ..findProxy = (uri) {
      final current = activeAppLocalProxyPort();
      if (pinnedPort != null && current != pinnedPort) {
        throw const HttpException('За время загрузки изменился локальный прокси.');
      }
      if (current == null) return HttpClient.findProxyFromEnvironment(uri);
      if (current < 1 || current > 65535) throw const HttpException('Недопустимый порт прокси.');
      pinnedPort = current;
      return appHttpProxyDirective(current);
    };
}
