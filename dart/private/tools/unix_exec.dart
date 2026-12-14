import 'dart:ffi';
import 'dart:io';

import 'package:ffi/ffi.dart';

/// Replaces this process with [executable], as the `dart` command does with
/// the VM (`runtime/bin/dartdev.cc`): the program keeps this process's pid,
/// process group and terminal, so that each signal sent to the launcher or to
/// its group reaches the program once, and the caller sees its exit status
/// as its own.
///
/// [environment] is the whole environment of the program. The program gets
/// the signal dispositions and mask this process has, as it would from
/// `Process.start`, so a launcher must not watch a signal before calling this.
///
/// Returns only if `execve` failed, with a description of why.
String execute(
  String executable,
  List<String> arguments, {
  required Map<String, String> environment,
  String? workingDirectory,
}) {
  if (workingDirectory != null) Directory.current = workingDirectory;
  return using((arena) {
    Pointer<Pointer<Utf8>> strings(List<String> values) {
      final array = arena<Pointer<Utf8>>(values.length + 1);
      for (var i = 0; i < values.length; i++) {
        array[i] = values[i].toNativeUtf8(allocator: arena);
      }
      array[values.length] = nullptr;
      return array;
    }

    final path = executable.toNativeUtf8(allocator: arena);
    _execve(
      path,
      strings([executable, ...arguments]),
      strings([
        for (final MapEntry(:key, :value) in environment.entries) '$key=$value',
      ]),
    );
    return _strerror(_errno().value).toDartString();
  });
}

// Leaf calls: the VM makes no call of its own between `execve` and reading
// errno.
final _libc = DynamicLibrary.process();
final _execve = _libc
    .lookupFunction<
      Int32 Function(
        Pointer<Utf8>,
        Pointer<Pointer<Utf8>>,
        Pointer<Pointer<Utf8>>,
      ),
      int Function(
        Pointer<Utf8>,
        Pointer<Pointer<Utf8>>,
        Pointer<Pointer<Utf8>>,
      )
    >('execve', isLeaf: true);
final _errno = _libc
    .lookupFunction<Pointer<Int32> Function(), Pointer<Int32> Function()>(
      Platform.isMacOS ? '__error' : '__errno_location',
      isLeaf: true,
    );
final _strerror = _libc
    .lookupFunction<Pointer<Utf8> Function(Int32), Pointer<Utf8> Function(int)>(
      'strerror',
      isLeaf: true,
    );
