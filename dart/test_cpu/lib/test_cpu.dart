/// The CPU a test attempt uses, for a launcher to record where Bazel keeps it
/// with the test's result.
///
/// Bazel reports a test's wall time only, so a test on a busy machine looks
/// like one that grew. [TestCpu] totals the user and system time of the
/// launcher and every process it starts, and writes them as an undeclared
/// output annotation: a `.part` file in `TEST_UNDECLARED_OUTPUTS_ANNOTATIONS_DIR`,
/// which Bazel joins into `test.outputs_manifest__ANNOTATIONS`, reports in the
/// Build Event Protocol and caches with the result.
library;

import 'dart:convert';
import 'dart:ffi';
import 'dart:io';
import 'dart:typed_data';

/// User and system CPU time.
final class CpuTime {
  const CpuTime({required this.user, required this.system});

  final Duration user;
  final Duration system;

  CpuTime operator +(CpuTime other) =>
      CpuTime(user: user + other.user, system: system + other.system);
}

/// The CPU this process has used so far, and none of its children's.
CpuTime processCpu() =>
    Platform.isWindows ? _windowsProcessTimes() : _rusage(_rusageSelf);

/// Measures the CPU of a test attempt: the launcher's and that of every
/// process it starts, from [start] to [annotate].
final class TestCpu {
  TestCpu._(this._directory, this._job);

  /// The name of the annotation [annotate] writes.
  static const fileName = 'test_cpu.part';

  /// Starts measuring, before the launcher starts any process; `null` outside
  /// `bazel test`, where [environment] names no annotations directory.
  ///
  /// On Windows the launcher moves itself into a job of its own, which every
  /// process it starts joins and which keeps their times once they exit.
  static TestCpu? start(Map<String, String> environment) {
    final directory = environment['TEST_UNDECLARED_OUTPUTS_ANNOTATIONS_DIR'];
    if (directory == null || directory.isEmpty) return null;
    return TestCpu._(directory, Platform.isWindows ? _ownJob() : null);
  }

  final String _directory;
  final int? _job;

  /// The CPU used so far: on POSIX this process's and that of the descendants
  /// it has waited for, on Windows that of every process in its job.
  CpuTime used() {
    final job = _job;
    return job != null
        ? _jobTimes(job)
        : _rusage(_rusageSelf) + _rusage(_rusageChildren);
  }

  /// Writes [used] to the annotations directory as one line of JSON:
  /// `{"test_cpu":{"user_ms":N,"system_ms":N}}`.
  void annotate() {
    final cpu = used();
    final line = jsonEncode({
      'test_cpu': {
        'user_ms': cpu.user.inMilliseconds,
        'system_ms': cpu.system.inMilliseconds,
      },
    });
    try {
      File('$_directory${Platform.pathSeparator}$fileName')
          .writeAsStringSync('$line\n');
    } on FileSystemException catch (e) {
      throw TestCpuException('cannot write the CPU annotation', e);
    }
  }
}

final class TestCpuException implements Exception {
  TestCpuException(this.message, [this.cause]);

  final String message;
  final Object? cause;

  @override
  String toString() => cause == null ? message : '$message: $cause';
}

const _rusageSelf = 0;
const _rusageChildren = -1;

@Native<Int32 Function(Int32, Pointer<Uint8>)>(
  symbol: 'getrusage',
  isLeaf: true,
)
external int _getrusageNative(int who, Pointer<Uint8> usage);

/// `getrusage`. `struct rusage` opens with `ru_utime` and `ru_stime`, two
/// `struct timeval`s of 16 bytes each on 64-bit Linux and macOS: seconds, then
/// microseconds, which are below a million and so read whole from their low 32
/// bits however wide the field.
CpuTime _rusage(int who) {
  // Larger than any platform's struct rusage.
  final usage = Uint8List(512);
  if (_getrusageNative(who, usage.address) != 0) {
    throw TestCpuException('getrusage failed');
  }
  final data = ByteData.sublistView(usage);
  Duration at(int offset) => Duration(
    seconds: data.getInt64(offset, Endian.host),
    microseconds: data.getInt32(offset + 8, Endian.host),
  );
  return CpuTime(user: at(0), system: at(16));
}

/// `GetCurrentProcess()`: a pseudo-handle, always -1.
const _currentProcess = -1;

@Native<IntPtr Function(Pointer<Void>, Pointer<Void>)>(
  symbol: 'CreateJobObjectW',
)
external int _createJobObject(Pointer<Void> attributes, Pointer<Void> name);

@Native<Int32 Function(IntPtr, IntPtr)>(symbol: 'AssignProcessToJobObject')
external int _assignProcessToJobObject(int job, int process);

@Native<Int32 Function(IntPtr, Int32, Pointer<Uint8>, Uint32, Pointer<Void>)>(
  symbol: 'QueryInformationJobObject',
  isLeaf: true,
)
external int _queryInformationJobObject(
  int job,
  int infoClass,
  Pointer<Uint8> info,
  int length,
  Pointer<Void> returned,
);

@Native<
  Int32 Function(
    IntPtr,
    Pointer<Uint8>,
    Pointer<Uint8>,
    Pointer<Uint8>,
    Pointer<Uint8>,
  )
>(symbol: 'GetProcessTimes', isLeaf: true)
external int _getProcessTimes(
  int process,
  Pointer<Uint8> created,
  Pointer<Uint8> exited,
  Pointer<Uint8> kernel,
  Pointer<Uint8> user,
);

/// A new job, with this process moved into it. Jobs nest, so this works
/// inside the job Bazel runs the test in.
int _ownJob() {
  final job = _createJobObject(nullptr, nullptr);
  if (job == 0) throw TestCpuException('CreateJobObjectW failed');
  if (_assignProcessToJobObject(job, _currentProcess) == 0) {
    throw TestCpuException('AssignProcessToJobObject failed');
  }
  return job;
}

/// `JOBOBJECT_BASIC_ACCOUNTING_INFORMATION`: `TotalUserTime` and
/// `TotalKernelTime` first, in 100-nanosecond units, over every process the
/// job has held.
CpuTime _jobTimes(int job) {
  const basicAccountingInformation = 1;
  final info = Uint8List(48);
  if (_queryInformationJobObject(
        job,
        basicAccountingInformation,
        info.address,
        info.length,
        nullptr,
      ) ==
      0) {
    throw TestCpuException('QueryInformationJobObject failed');
  }
  final data = ByteData.sublistView(info);
  return CpuTime(
    user: _ticks(data.getInt64(0, Endian.little)),
    system: _ticks(data.getInt64(8, Endian.little)),
  );
}

/// `GetProcessTimes`: creation, exit, kernel and user `FILETIME`s.
CpuTime _windowsProcessTimes() {
  final created = Uint8List(8);
  final exited = Uint8List(8);
  final kernel = Uint8List(8);
  final user = Uint8List(8);
  if (_getProcessTimes(
        _currentProcess,
        created.address,
        exited.address,
        kernel.address,
        user.address,
      ) ==
      0) {
    throw TestCpuException('GetProcessTimes failed');
  }
  return CpuTime(
    user: _ticks(ByteData.sublistView(user).getInt64(0, Endian.little)),
    system: _ticks(ByteData.sublistView(kernel).getInt64(0, Endian.little)),
  );
}

Duration _ticks(int hundredNanoseconds) =>
    Duration(microseconds: hundredNanoseconds ~/ 10);
