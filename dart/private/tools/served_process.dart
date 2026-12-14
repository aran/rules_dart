import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:test/test.dart';

// What the process tests of the launchers (`launcher_test`,
// `test_runner_signals_test`) share: a launcher running a program that holds a
// port and prints `<pid> <port>`, and whether that program is still there.

/// A launcher running a program that serves: its output, and the program's
/// pid and port.
class ServedRun {
  ServedRun._(this.process);

  static Future<ServedRun> start(
    List<String> command, {
    Map<String, String>? environment,
    bool includeParentEnvironment = true,
    bool newProcessGroup = false,
  }) async {
    // `perl` makes the process a group leader, as a job-control shell or
    // `timeout` would, so that the whole group can be signalled.
    final process = await Process.start(
      newProcessGroup ? 'perl' : command.first,
      [
        if (newProcessGroup) ...[
          '-e',
          r'setpgrp(0, 0); exec @ARGV or die $!',
          command.first,
        ],
        ...command.sublist(1),
      ],
      environment: environment,
      includeParentEnvironment: includeParentEnvironment,
    );
    final run = ServedRun._(process);
    addTearDown(() => process.kill(ProcessSignal.sigkill));
    process.stderr.listen(stderr.add);
    final served = Completer<void>();
    process.stdout.transform(utf8.decoder).listen((text) {
      run._output.write(text);
      final match = RegExp(
        r'^(\d+) (\d+)\r?$',
        multiLine: true,
      ).firstMatch('${run._output}');
      if (match != null && !served.isCompleted) {
        run.pid = int.parse(match[1]!);
        run.port = int.parse(match[2]!);
        served.complete();
      }
    });
    await served.future.timeout(const Duration(seconds: 30));
    expect(await serves(run.port), isTrue, reason: 'the program serves');
    return run;
  }

  final Process process;
  final _output = StringBuffer();
  late final int pid;
  late final int port;

  String get output => '$_output';

  Future<int> get exitCode async {
    final code = await process.exitCode.timeout(const Duration(seconds: 30));
    // What the launcher printed last may still be on its way.
    await Future<void>.delayed(const Duration(milliseconds: 100));
    return code;
  }

  Future<void> expectGone() async {
    expect(await serves(port), isFalse, reason: 'no orphan holds the port');
    expect(alive(pid), isFalse, reason: 'the program\'s process is gone');
  }
}

Future<bool> serves(int port) async {
  try {
    (await Socket.connect(
      InternetAddress.loopbackIPv4,
      port,
      timeout: const Duration(seconds: 2),
    )).destroy();
    return true;
  } on SocketException {
    return false;
  }
}

// `tasklist` prints a row with the pid between spaces only for a process
// that exists.
bool alive(int pid) => Platform.isWindows
    ? RegExp('\\s$pid\\s').hasMatch(
        Process.runSync('tasklist', ['/FI', 'PID eq $pid', '/NH']).stdout
            as String,
      )
    : Process.runSync('kill', ['-0', '$pid']).exitCode == 0;
