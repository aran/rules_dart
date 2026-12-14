import 'dart:ffi';

import 'package:ffi/ffi.dart';

/// A Windows job that ends every process in it when its last handle closes,
/// which happens when the process holding it ends, however it ends.
///
/// Windows has no signal to pass on when a launcher is ended (`taskkill`, a
/// job or a runner cleaning up), so the launcher puts itself in one before it
/// starts the VM: the VM, and whatever it starts, joins the job as it is
/// created and ends with the launcher. Dart cannot create a process suspended
/// to add it afterwards without a moment in which it runs outside.
final class WindowsJob {
  WindowsJob._(this._handle);

  /// Puts the running process in a new job that ends its members on close.
  ///
  /// Throws a [WindowsJobException] naming the call that failed.
  factory WindowsJob.adoptCurrentProcess() {
    final handle = _createJobObject(0, 0);
    if (handle == 0) throw WindowsJobException._('CreateJobObjectW');
    final job = WindowsJob._(handle).._setLimits(_killOnJobClose);
    if (_assignProcessToJobObject(handle, _getCurrentProcess()) == 0) {
      throw WindowsJobException._('AssignProcessToJobObject');
    }
    return job;
  }

  final int _handle;

  /// Lets the job's members outlive it: after the VM's own end, what the
  /// program left running on purpose stays as it would without the launcher.
  void disarm() => _setLimits(0);

  void _setLimits(int flags) {
    final info = calloc<_ExtendedLimitInformation>();
    try {
      info.ref.basicLimitInformation.limitFlags = flags;
      if (_setInformationJobObject(
            _handle,
            _jobObjectExtendedLimitInformation,
            info.cast(),
            sizeOf<_ExtendedLimitInformation>(),
          ) ==
          0) {
        throw WindowsJobException._('SetInformationJobObject');
      }
    } finally {
      calloc.free(info);
    }
  }
}

/// A job call failed: the call and the system's error code.
final class WindowsJobException implements Exception {
  WindowsJobException._(this.call) : error = _getLastError();

  final String call;
  final int error;

  @override
  String toString() => '$call failed with Windows error $error';
}

/// The size of `JOBOBJECT_EXTENDED_LIMIT_INFORMATION` as declared here and the
/// offset of its `LimitFlags`, which a test compares with the Windows headers'
/// on any 64-bit host.
({int size, int limitFlagsOffset}) extendedLimitLayout() {
  final info = calloc<_ExtendedLimitInformation>();
  try {
    info.ref.basicLimitInformation.limitFlags = 0xffffffff;
    final bytes = info.cast<Uint8>();
    return (
      size: sizeOf<_ExtendedLimitInformation>(),
      limitFlagsOffset: [
        for (var i = 0; i < sizeOf<_ExtendedLimitInformation>(); i++) i,
      ].firstWhere((i) => bytes[i] != 0),
    );
  } finally {
    calloc.free(info);
  }
}

const _killOnJobClose = 0x2000; // JOB_OBJECT_LIMIT_KILL_ON_JOB_CLOSE
const _jobObjectExtendedLimitInformation = 9;

// Leaf calls: the VM makes no call of its own between one and `GetLastError`.
final _kernel32 = DynamicLibrary.open('kernel32.dll');
final _createJobObject = _kernel32
    .lookupFunction<IntPtr Function(IntPtr, IntPtr), int Function(int, int)>(
      'CreateJobObjectW',
      isLeaf: true,
    );
final _setInformationJobObject = _kernel32
    .lookupFunction<
      Int32 Function(IntPtr, Int32, Pointer<Void>, Uint32),
      int Function(int, int, Pointer<Void>, int)
    >('SetInformationJobObject', isLeaf: true);
final _assignProcessToJobObject = _kernel32
    .lookupFunction<Int32 Function(IntPtr, IntPtr), int Function(int, int)>(
      'AssignProcessToJobObject',
      isLeaf: true,
    );
final _getCurrentProcess = _kernel32
    .lookupFunction<IntPtr Function(), int Function()>(
      'GetCurrentProcess',
      isLeaf: true,
    );
final _getLastError = _kernel32
    .lookupFunction<Uint32 Function(), int Function()>(
      'GetLastError',
      isLeaf: true,
    );

/// `JOBOBJECT_BASIC_LIMIT_INFORMATION`.
final class _BasicLimitInformation extends Struct {
  @Int64()
  external int perProcessUserTimeLimit;
  @Int64()
  external int perJobUserTimeLimit;
  @Uint32()
  external int limitFlags;
  @Size()
  external int minimumWorkingSetSize;
  @Size()
  external int maximumWorkingSetSize;
  @Uint32()
  external int activeProcessLimit;
  @UintPtr()
  external int affinity;
  @Uint32()
  external int priorityClass;
  @Uint32()
  external int schedulingClass;
}

/// `IO_COUNTERS`.
final class _IoCounters extends Struct {
  @Uint64()
  external int readOperationCount;
  @Uint64()
  external int writeOperationCount;
  @Uint64()
  external int otherOperationCount;
  @Uint64()
  external int readTransferCount;
  @Uint64()
  external int writeTransferCount;
  @Uint64()
  external int otherTransferCount;
}

/// `JOBOBJECT_EXTENDED_LIMIT_INFORMATION`.
final class _ExtendedLimitInformation extends Struct {
  external _BasicLimitInformation basicLimitInformation;
  external _IoCounters ioInfo;
  @Size()
  external int processMemoryLimit;
  @Size()
  external int jobMemoryLimit;
  @Size()
  external int peakProcessMemoryUsed;
  @Size()
  external int peakJobMemoryUsed;
}
