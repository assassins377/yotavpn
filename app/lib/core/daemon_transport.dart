import 'dart:io';

/// Failure to open the daemon socket or pipe.
///
/// The message is intentionally empty of paths and Win32 codes. [DaemonCoreService]
/// turns every connect failure into «Служба YotaVPN не запущена».
class DaemonTransportException implements Exception {
  const DaemonTransportException({this.pipeMissing = false});
  final bool pipeMissing;

  @override
  String toString() => 'DaemonTransportException';
}

/// One accepted byte stream to yotavpnd. Closing it does not stop the VPN session.
abstract class DaemonLink {
  Stream<List<int>> get inbound;
  void add(List<int> data);
  Future<void> close();
}

/// Opens a privileged-daemon control connection. There is no TCP control channel.
abstract class DaemonTransport {
  Future<DaemonLink> connect();
}

/// Unix socket at [path]. The default matches the daemon: `$XDG_RUNTIME_DIR/yotavpn/control.sock`.
class UnixSocketTransport implements DaemonTransport {
  UnixSocketTransport({String? path})
    : path = path ?? defaultLinuxControlSocket();

  final String path;

  @override
  Future<DaemonLink> connect() async {
    try {
      final socket = await Socket.connect(
        InternetAddress(path, type: InternetAddressType.unix),
        0,
      );
      return _SocketLink(socket);
    } catch (_) {
      throw const DaemonTransportException();
    }
  }
}

/// Same path the daemon listens on. UID comes from `/proc/self/status` when XDG is unset.
String defaultLinuxControlSocket() {
  final xdg = Platform.environment['XDG_RUNTIME_DIR'];
  if (xdg != null && xdg.isNotEmpty) {
    final dir = xdg.replaceAll(RegExp(r'[/\\]+$'), '');
    return '$dir/yotavpn/control.sock';
  }
  return '/run/user/${_linuxUid()}/yotavpn/control.sock';
}

int _linuxUid() {
  try {
    final status = File('/proc/self/status').readAsStringSync();
    final match = RegExp(r'^Uid:\s+(\d+)', multiLine: true).firstMatch(status);
    if (match != null) return int.parse(match.group(1)!);
  } catch (_) {}
  return -1;
}

class _SocketLink implements DaemonLink {
  _SocketLink(this._socket);

  final Socket _socket;
  var _closed = false;

  @override
  Stream<List<int>> get inbound => _socket;

  @override
  void add(List<int> data) => _socket.add(data);

  @override
  Future<void> close() async {
    if (_closed) return;
    _closed = true;
    _socket.destroy();
  }
}
