import 'dart:async';
import 'dart:ffi';
import 'dart:isolate';
import 'dart:typed_data';

import 'package:ffi/ffi.dart';

import 'daemon_transport.dart';

/// `\\.\pipe\yotavpn-control`. The daemon rejects any other Windows path.
const windowsControlPipe = r'\\.\pipe\yotavpn-control';

const _genericRead = 0x80000000;
const _genericWrite = 0x40000000;
const _shareReadWrite = 0x00000003;
const _openExisting = 3;
const _fileAttributeNormal = 0x80;
const _invalidHandle = -1;

typedef _CreateFileW = IntPtr Function(
  Pointer<Utf16> name,
  Uint32 access,
  Uint32 share,
  Pointer<Void> security,
  Uint32 disposition,
  Uint32 flags,
  IntPtr template,
);
typedef _CreateFileWDart = int Function(
  Pointer<Utf16> name,
  int access,
  int share,
  Pointer<Void> security,
  int disposition,
  int flags,
  int template,
);
typedef _BoolPtr = Int32 Function(
  IntPtr handle,
  Pointer<Uint8> buf,
  Uint32 toMove,
  Pointer<Uint32> moved,
  Pointer<Void> overlapped,
);
typedef _BoolPtrDart = int Function(
  int handle,
  Pointer<Uint8> buf,
  int toMove,
  Pointer<Uint32> moved,
  Pointer<Void> overlapped,
);
typedef _Peek = Int32 Function(
  IntPtr handle,
  Pointer<Uint8> buf,
  Uint32 size,
  Pointer<Uint32> read,
  Pointer<Uint32> available,
  Pointer<Uint32> left,
);
typedef _PeekDart = int Function(
  int handle,
  Pointer<Uint8> buf,
  int size,
  Pointer<Uint32> read,
  Pointer<Uint32> available,
  Pointer<Uint32> left,
);
typedef _Close = Int32 Function(IntPtr handle);
typedef _CloseDart = int Function(int handle);

/// Named-pipe client. Reads and writes run in a helper isolate so the UI isolate never blocks in ReadFile.
class WindowsPipeTransport implements DaemonTransport {
  WindowsPipeTransport({this.pipeName = windowsControlPipe});

  final String pipeName;

  @override
  Future<DaemonLink> connect() => _WindowsPipeLink.open(pipeName);
}

class _WindowsPipeLink implements DaemonLink {
  _WindowsPipeLink(
    this._isolate,
    this._port,
    this._commands,
    this._inbound,
    this._subscription,
  );

  final Isolate _isolate;
  final ReceivePort _port;
  final SendPort _commands;
  final StreamController<List<int>> _inbound;
  final StreamSubscription<dynamic> _subscription;
  var _closed = false;

  static Future<DaemonLink> open(String pipeName) async {
    final port = ReceivePort();
    final inbound = StreamController<List<int>>();
    final ready = Completer<SendPort>();
    final isolate = await Isolate.spawn(_pipeWorker, (
      port.sendPort,
      pipeName,
    ), debugName: 'yotavpn-pipe');
    late final StreamSubscription<dynamic> subscription;
    subscription = port.listen((message) {
      if (message is SendPort) {
        if (!ready.isCompleted) ready.complete(message);
        return;
      }
      if (message == 'error' || message == 'closed' || message == 'missing') {
        if (!ready.isCompleted) {
          ready.completeError(DaemonTransportException(pipeMissing: message == 'missing'));
        }
        if (!inbound.isClosed) inbound.close();
        return;
      }
      if (message is Uint8List && !inbound.isClosed) inbound.add(message);
    });
    try {
      final commands = await ready.future.timeout(const Duration(seconds: 5));
      return _WindowsPipeLink(isolate, port, commands, inbound, subscription);
    } catch (error) {
      isolate.kill(priority: Isolate.immediate);
      await subscription.cancel();
      port.close();
      // Nobody subscribed to the stream if opening the pipe failed.
      if (!inbound.isClosed) unawaited(inbound.close());
      if (error is DaemonTransportException) rethrow;
      throw const DaemonTransportException();
    }
  }

  @override
  Stream<List<int>> get inbound => _inbound.stream;

  @override
  void add(List<int> data) {
    if (_closed) return;
    _commands.send(Uint8List.fromList(data));
  }

  @override
  Future<void> close() async {
    if (_closed) return;
    _closed = true;
    try {
      _commands.send('close');
    } catch (_) {}
    try {
      await _inbound.done.timeout(const Duration(seconds: 1));
    } catch (_) {
      _isolate.kill(priority: Isolate.immediate);
      if (!_inbound.isClosed) await _inbound.close();
    }
    await _subscription.cancel();
    _port.close();
  }
}

/// Owns the pipe handle. Peek + a short wait keeps the isolate able to accept writes.
Future<void> _pipeWorker((SendPort, String) message) async {
  final (events, pipeName) = message;
  final commands = ReceivePort();
  final (handle, missing) = _openPipe(pipeName);
  if (handle == _invalidHandle) {
    events.send(missing ? 'missing' : 'error');
    commands.close();
    return;
  }
  events.send(commands.sendPort);

  final queue = <Object?>[];
  var signal = Completer<void>();
  commands.listen((command) {
    queue.add(command);
    if (!signal.isCompleted) signal.complete();
  });

  final buf = calloc<Uint8>(65536);
  final available = calloc<Uint32>();
  final moved = calloc<Uint32>();
  try {
    while (true) {
      while (queue.isNotEmpty) {
        final command = queue.removeAt(0);
        if (command == 'close') {
          events.send('closed');
          return;
        }
        if (command is Uint8List && !_writeAll(handle, command, moved)) {
          events.send('closed');
          return;
        }
      }
      if (_peek(handle, available) == 0) {
        events.send('closed');
        return;
      }
      final ready = available.value;
      if (ready == 0) {
        signal = Completer<void>();
        await signal.future.timeout(
          const Duration(milliseconds: 15),
          onTimeout: () {},
        );
        continue;
      }
      final ask = ready > 65536 ? 65536 : ready;
      final ok = _readFile(handle, buf, ask, moved);
      final got = moved.value;
      if (ok == 0 || got == 0) {
        events.send('closed');
        return;
      }
      events.send(Uint8List.fromList(buf.asTypedList(got)));
    }
  } finally {
    calloc.free(buf);
    calloc.free(available);
    calloc.free(moved);
    _closeHandle(handle);
    commands.close();
  }
}

class _Kernel {
  _Kernel() : _lib = DynamicLibrary.open('kernel32.dll') {
    lastError = _lib.lookupFunction<Uint32 Function(), int Function()>('GetLastError');
    createFile = _lib.lookupFunction<_CreateFileW, _CreateFileWDart>(
      'CreateFileW',
    );
    readFile = _lib.lookupFunction<_BoolPtr, _BoolPtrDart>('ReadFile');
    writeFile = _lib.lookupFunction<_BoolPtr, _BoolPtrDart>('WriteFile');
    peek = _lib.lookupFunction<_Peek, _PeekDart>('PeekNamedPipe');
    closeHandle = _lib.lookupFunction<_Close, _CloseDart>('CloseHandle');
  }

  final DynamicLibrary _lib;
  late final int Function() lastError;
  late final _CreateFileWDart createFile;
  late final _BoolPtrDart readFile;
  late final _BoolPtrDart writeFile;
  late final _PeekDart peek;
  late final _CloseDart closeHandle;
}

/// Loaded only inside the pipe isolate, and only on Windows. Importing this
/// library on Linux must not touch kernel32.
_Kernel? _kernel;

_Kernel get _win => _kernel ??= _Kernel();

(int, bool) _openPipe(String pipeName) {
  final name = pipeName.toNativeUtf16();
  try {
    final kernel = _win;
    final handle = kernel.createFile(
      name,
      _genericRead | _genericWrite,
      _shareReadWrite,
      nullptr,
      _openExisting,
      _fileAttributeNormal,
      0,
    );
    // ERROR_FILE_NOT_FOUND only. Never bypass access denied or a busy pipe.
    return (handle, handle == _invalidHandle && kernel.lastError() == 2);
  } finally {
    calloc.free(name);
  }
}

bool _writeAll(int handle, Uint8List data, Pointer<Uint32> moved) {
  if (data.isEmpty) return true;
  final buf = calloc<Uint8>(data.length);
  try {
    buf.asTypedList(data.length).setAll(0, data);
    var offset = 0;
    while (offset < data.length) {
      final ok = _win.writeFile(
        handle,
        buf + offset,
        data.length - offset,
        moved,
        nullptr,
      );
      final wrote = moved.value;
      if (ok == 0 || wrote == 0) return false;
      offset += wrote;
    }
    return true;
  } finally {
    calloc.free(buf);
  }
}

int _peek(int handle, Pointer<Uint32> available) =>
    _win.peek(handle, nullptr, 0, nullptr, available, nullptr);

int _readFile(
  int handle,
  Pointer<Uint8> buf,
  int size,
  Pointer<Uint32> moved,
) => _win.readFile(handle, buf, size, moved, nullptr);

void _closeHandle(int handle) => _win.closeHandle(handle);
