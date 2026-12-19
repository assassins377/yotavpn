/// This process must stay inside the tunnel: its sockets are protected, and
/// excluding it sends the TUN stack's own replies around the VPN.
const yotaVpnAndroidPackage = 'io.yotavpn.yotavpn';

final _androidPackage = RegExp(
  r'^[a-zA-Z][a-zA-Z0-9_]*(\.[a-zA-Z][a-zA-Z0-9_]*)+$',
);

bool isAndroidPackageName(String name) =>
    name != yotaVpnAndroidPackage &&
    name.length <= 200 &&
    _androidPackage.hasMatch(name);

/// Accept local or UNC Windows executable paths. Reject relative paths and
/// wildcard input so a saved rule always identifies one executable.
bool isWindowsExecutablePath(String path) {
  final absolute = RegExp(r'^(?:[A-Za-z]:\\|\\\\[^\\]+\\[^\\]+\\)');
  return absolute.hasMatch(path) &&
      path.toLowerCase().endsWith('.exe') &&
      !RegExp(r'[<>|?*"\x00-\x1f]').hasMatch(path);
}

/// Absolute Linux executable path. The value is a match string, not a file
/// the app opens. `..` and control characters are rejected.
bool isLinuxExecutablePath(String path) {
  if (path.length < 2 || path.length > 4096 || !path.startsWith('/')) return false;
  if (path.contains('//') || path.endsWith('/')) return false;
  if (RegExp(r'[\x00-\x1f]').hasMatch(path)) return false;
  return !path.split('/').contains('..');
}
