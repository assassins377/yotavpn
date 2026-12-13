import 'dart:async';
import 'dart:io';

Future<String?> maskedServerIp(
  String server, {
  bool resolveName = true,
  Future<List<InternetAddress>> Function(String)? lookup,
}) async {
  final literal = InternetAddress.tryParse(server);
  if (literal != null) return _mask(literal);
  if (!resolveName || server.isEmpty) return null;

  try {
    final addresses = await (lookup ?? InternetAddress.lookup)(server).timeout(const Duration(seconds: 4));
    return addresses.isEmpty ? null : _mask(addresses.first);
  } on SocketException {
    return null;
  } on TimeoutException {
    return null;
  } on ArgumentError {
    return null;
  }
}

String maskServerInLabel(String label, String server) {
  final literal = InternetAddress.tryParse(server);
  if (literal == null) return label;
  return label.replaceAll(RegExp(RegExp.escape(server), caseSensitive: false), _mask(literal));
}

String _mask(InternetAddress address) {
  final bytes = address.rawAddress;
  final mapped =
      bytes.length == 16 && bytes.take(10).every((byte) => byte == 0) && bytes[10] == 0xff && bytes[11] == 0xff;
  if (bytes.length == 4 || mapped) {
    final start = bytes.length - 4;
    return '${bytes[start]}.${bytes[start + 1]}.***.***';
  }
  final first = (bytes[0] * 256 + bytes[1]).toRadixString(16);
  final second = (bytes[2] * 256 + bytes[3]).toRadixString(16);
  return '$first:$second:****';
}
