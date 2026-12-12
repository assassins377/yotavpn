import 'dart:ffi';
import 'dart:io';
import 'dart:isolate';

import 'package:ffi/ffi.dart';

typedef _IsAdminNative = Int32 Function();
typedef _IsAdmin = int Function();
typedef _ShellExecuteNative = IntPtr Function(
  IntPtr,
  Pointer<Utf16>,
  Pointer<Utf16>,
  Pointer<Utf16>,
  Pointer<Utf16>,
  Int32,
);
typedef _ShellExecute = int Function(int, Pointer<Utf16>, Pointer<Utf16>, Pointer<Utf16>, Pointer<Utf16>, int);

bool isWindowsElevated() =>
    DynamicLibrary.open('shell32.dll').lookupFunction<_IsAdminNative, _IsAdmin>('IsUserAnAdmin')() != 0;

Future<bool> launchElevated() => Isolate.run(() {
  final executable = Platform.resolvedExecutable;
  final shellExecute = DynamicLibrary.open('shell32.dll')
      .lookupFunction<_ShellExecuteNative, _ShellExecute>('ShellExecuteW');
  return using((arena) {
    final verb = 'runas'.toNativeUtf16(allocator: arena);
    final file = executable.toNativeUtf16(allocator: arena);
    final directory = File(executable).parent.path.toNativeUtf16(allocator: arena);
    return shellExecute(0, verb, file, nullptr, directory, 1) > 32;
  });
});
