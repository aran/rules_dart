// The executable of a `dart_binary` in the `kernel` and
// `aot-snapshot` modes, and of `@rules_dart//dart`: starts a program from the
// Dart SDK, with the user's arguments after the ones its rule fixed.
//
// What to start is in `<name>.launcher.json` beside the executable
// (`launcher_config.dart`):
//
//   executable         runfiles path of the program to start (`dart`,
//                      `dartaotruntime`)
//   arguments          its leading arguments, each a string or
//                      `{"rlocation": <runfiles path>, "prefix": <string>}`,
//                      the file's path after the optional prefix
//   program            for a `dart_binary`, the compiled program the
//                      executable, a Dart VM, runs: an entry like those of
//                      `arguments`, which are then the VM's options. The
//                      user's `--vm_option=`s join them (`splitVmOptions`)
//   environment        variables to add to the caller's
//   working_directory  `invocation` to start in the directory `bazel run`
//                      was invoked from; otherwise the launcher's own
//
// The program gets the caller's environment, these variables, and the
// runfiles variables, so that `package:runfiles` in a compiled program finds
// the runfiles that belong to this executable.
//
// The program does not outlive the launcher. Outside Windows the launcher
// becomes the program (`unix_exec.dart`), so a signal to the launcher, or to
// its process group, reaches the program once. Windows has no such call: the
// launcher starts the program in a job that ends with the launcher
// (`windows_job.dart`) and waits for it (`launcher_signals.dart`).
import 'dart:io';

import 'package:runfiles/runfiles.dart';

import 'launcher_config.dart';
import 'launcher_signals.dart';
import 'unix_exec.dart';
import 'windows_job.dart';

Future<void> main(List<String> args) async {
  // Watching a signal would change what the program inherits outside Windows.
  final relay = Platform.isWindows ? SignalRelay.watch() : null;
  final config = readLauncherConfig('launcher');
  final r = Runfiles.create();
  String resolve(Object? entry) {
    if (entry is String) return entry;
    final file = entry as Map<String, dynamic>;
    return '${file['prefix'] ?? ''}${r.rlocation(file['rlocation'] as String)}';
  }

  String? workingDirectory;
  if (config['working_directory'] == 'invocation') {
    final cwd = Platform.environment['BUILD_WORKING_DIRECTORY'];
    if (cwd != null && cwd.isNotEmpty) workingDirectory = cwd;
  }
  final executable = r.rlocation(config['executable'] as String);
  final program = config['program'];
  final VmArguments split;
  try {
    // Only a `dart_binary`: `@rules_dart//dart` takes the VM's options itself.
    split = program == null
        ? (vm: const [], program: args)
        : splitVmOptions(args);
  } on FormatException catch (e) {
    stderr.writeln('launcher: ${e.message}');
    exit(64);
  }
  final arguments = [
    for (final argument in config['arguments'] as List<dynamic>)
      resolve(argument),
    ...split.vm,
    if (program != null) resolve(program),
    ...split.program,
  ];
  final environment = {
    ...r.environment,
    ...(config['environment'] as Map<String, dynamic>? ?? const {}).map(
      (key, value) => MapEntry(key, value as String),
    ),
  };
  if (relay == null) {
    final error = execute(
      executable,
      arguments,
      environment: {...Platform.environment, ...environment},
      workingDirectory: workingDirectory,
    );
    stderr.writeln('launcher: cannot run $executable: $error');
    exit(1);
  }
  final WindowsJob job;
  try {
    job = WindowsJob.adoptCurrentProcess();
  } on WindowsJobException catch (e) {
    stderr.writeln(
      'launcher: cannot tie the program to the launcher, '
      'which could leave it running when the launcher is ended: $e',
    );
    exit(1);
  }
  final process = await Process.start(
    executable,
    arguments,
    workingDirectory: workingDirectory,
    environment: environment,
    mode: ProcessStartMode.inheritStdio,
  );
  final code = await relay.wait(process);
  // The program has run, and its status is what the caller waits for: a
  // failure to let go of what it left running is reported, not returned.
  try {
    job.disarm();
  } on WindowsJobException catch (e) {
    stderr.writeln(
      'launcher: processes the program left running end with the launcher: $e',
    );
  }
  exit(launcherExitCode(code));
}
