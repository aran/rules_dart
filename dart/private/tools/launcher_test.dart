import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:runfiles/runfiles.dart';
import 'package:test/test.dart';

/// The `dart_binary` launcher as a process, over `launcher_fixture.dart`: that
/// signalling or ending the launcher ends the program it started.
///
/// The arguments are the runfiles paths of the launcher and the fixture.
void main(List<String> args) {
  final runfiles = Runfiles.create();
  final built = runfiles.rlocation(args[0]);
  final fixture = runfiles.rlocation(args[1]);

  // Copies of the launcher, each with a configuration of its own beside it:
  // one starts the fixture, the other a shell.
  late String launcher;
  late String shell;
  setUpAll(() {
    final tmp = Directory.systemTemp.createTempSync('launcher_test.');
    addTearDown(() {
      try {
        tmp.deleteSync(recursive: true);
      } on FileSystemException {
        // On Windows a process just ended may hold its executable a moment.
      }
    });
    final stem = '${tmp.path}${Platform.pathSeparator}launcher';
    launcher = Platform.isWindows ? '$stem.exe' : stem;
    File(built).copySync(launcher);
    if (!Platform.isWindows) Process.runSync('chmod', ['+x', launcher]);
    File('$stem.launcher.json').writeAsStringSync(
      jsonEncode({'executable': fixture, 'arguments': <String>[]}),
    );
    final shellStem = '${tmp.path}${Platform.pathSeparator}shell';
    shell = Platform.isWindows ? '$shellStem.exe' : shellStem;
    File(built).copySync(shell);
    if (!Platform.isWindows) Process.runSync('chmod', ['+x', shell]);
    File('$shellStem.launcher.json').writeAsStringSync(
      jsonEncode({
        'executable': '/bin/sh',
        'arguments': ['-c'],
      }),
    );
  });

  test('exits with the program\'s exit code', () async {
    final result = await Process.run(launcher, ['exit', '3']);
    expect(result.exitCode, 3, reason: '${result.stderr}');
  });

  test('leaves what the program started on purpose running', () async {
    final result = await Process.run(launcher, ['detach']);
    expect(result.exitCode, 0, reason: '${result.stderr}');
    final sleeper = int.parse((result.stdout as String).trim());
    addTearDown(() => Process.killPid(sleeper));
    // Long enough for a job closing with the launcher to have ended it.
    await Future<void>.delayed(const Duration(seconds: 2));
    expect(_alive(sleeper), isTrue);
  });

  // The launcher becomes the program, so each signal reaches the program once
  // and kills it as it would have killed the launcher.
  group('outside Windows', skip: Platform.isWindows ? 'no signals' : null, () {
    test('the program is the launcher\'s process', () async {
      final run = await _Run.start([launcher, 'serve']);
      expect(run.pid, run.process.pid);
      run.process.kill();
      await run.exitCode;
    });

    for (final signal in [ProcessSignal.sigterm, ProcessSignal.sighup]) {
      test('$signal to the launcher ends the program', () async {
        final run = await _Run.start([launcher, 'serve']);
        run.process.kill(signal);
        expect(await run.exitCode, -signal.signalNumber);
        await run.expectGone();
      });
    }

    // As `timeout`, a closing terminal or Bazel ending a test do: the program
    // gets the signal once, so a second does not cut its shutdown short.
    test(
      'SIGINT to the launcher\'s process group reaches the program once',
      () async {
        final run = await _Run.start([
          '/bin/sh',
          '-c',
          r'exec "$0" serve',
          launcher,
        ], newProcessGroup: true);
        Process.killPid(-run.process.pid, ProcessSignal.sigint);
        expect(await run.exitCode, 7);
        expect(run.output, contains('clean'));
        await run.expectGone();
      },
    );

    // What `Process.start` from the launcher would have given it: SIGPIPE
    // ignored as by any Dart VM, SIGTERM neither blocked nor ignored, and no
    // descriptor of the launcher's beyond stdio.
    test('the program inherits no state of the launcher\'s own', () async {
      final result = await Process.run(shell, [
        r'for fd in $(seq 3 64); do '
            r'[ -e /dev/fd/$fd ] && echo "open $fd"; '
            r'done; '
            r'kill -PIPE $$; kill -TERM $$; echo survived',
      ]);
      expect(result.stdout, isEmpty);
      expect(result.exitCode, -ProcessSignal.sigterm.signalNumber);
    });

    test('a program that cannot be run is reported', () async {
      final missing = '${File(launcher).parent.path}/missing';
      File('$missing.launcher.json').writeAsStringSync(
        jsonEncode({
          'executable': '/nonexistent/program',
          'arguments': <String>[],
        }),
      );
      File(launcher).copySync(missing);
      Process.runSync('chmod', ['+x', missing]);
      final result = await Process.run(missing, []);
      expect(result.exitCode, 1);
      expect(
        result.stderr,
        contains(
          'launcher: cannot run /nonexistent/program: '
          'No such file or directory',
        ),
      );
    });

    test('SIGINT without a terminal is passed on, and the program ends as '
        'it chooses', () async {
      final run = await _Run.start([launcher, 'serve']);
      run.process.kill(ProcessSignal.sigint);
      expect(await run.exitCode, 7);
      expect(run.output, contains('clean'));
      await run.expectGone();
    });

    test('a launcher with stdin closed passes signals on', () async {
      final run = await _Run.start([
        '/bin/sh',
        '-c',
        r'exec "$0" serve <&-',
        launcher,
      ]);
      run.process.kill();
      expect(await run.exitCode, -ProcessSignal.sigterm.signalNumber);
      await run.expectGone();
    });

    // `script` runs a shell on a terminal of its own, where ^C is a SIGINT to
    // the foreground process group: the shell, the launcher and the program.
    test(
      'Ctrl-C on a terminal: the launcher waits for the program to finish',
      () async {
        final command =
            'trap : INT; "$launcher" serve; '
            r'echo "launcher_status=$?"';
        final run = await _Run.start(
          Platform.isMacOS
              ? ['script', '-q', '/dev/null', '/bin/sh', '-c', command]
              : ['script', '-qfec', command, '/dev/null'],
        );
        run.process.stdin.add([3]);
        await run.process.stdin.flush();
        await run.exitCode;
        final output = run.output;
        expect(
          output.indexOf('clean'),
          allOf(isNonNegative, lessThan(output.indexOf('launcher_status=7'))),
          reason:
              'the launcher returned the program\'s status after it ended: '
              '$output',
        );
        await run.expectGone();
      },
    );
  });

  // `TerminateProcess`, as `taskkill /F` or a job ending the launcher does.
  test(
    'on Windows, ending the launcher ends the program',
    skip: Platform.isWindows ? null : 'Windows only',
    () async {
      final run = await _Run.start([launcher, 'serve']);
      run.process.kill();
      await run.exitCode;
      final deadline = DateTime.now().add(const Duration(seconds: 15));
      while (await _serves(run.port) && DateTime.now().isBefore(deadline)) {
        await Future<void>.delayed(const Duration(milliseconds: 200));
      }
      await run.expectGone();
    },
  );
}

/// A launcher running `serve`: its output, and the program's pid and port.
class _Run {
  _Run._(this.process);

  static Future<_Run> start(
    List<String> command, {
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
    );
    final run = _Run._(process);
    addTearDown(() => process.kill(ProcessSignal.sigkill));
    process.stderr.listen(stderr.add);
    final served = Completer<void>();
    process.stdout.transform(utf8.decoder).listen((text) {
      run._output.write(text);
      final match = RegExp(r'(\d+) (\d+)\r?\n').firstMatch('${run._output}');
      if (match != null && !served.isCompleted) {
        run.pid = int.parse(match[1]!);
        run.port = int.parse(match[2]!);
        served.complete();
      }
    });
    await served.future.timeout(const Duration(seconds: 30));
    expect(await _serves(run.port), isTrue, reason: 'the program serves');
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
    expect(await _serves(port), isFalse, reason: 'no orphan holds the port');
    expect(_alive(pid), isFalse, reason: 'the program\'s process is gone');
  }
}

Future<bool> _serves(int port) async {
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
bool _alive(int pid) => Platform.isWindows
    ? RegExp('\\s$pid\\s').hasMatch(
        Process.runSync('tasklist', ['/FI', 'PID eq $pid', '/NH']).stdout
            as String,
      )
    : Process.runSync('kill', ['-0', '$pid']).exitCode == 0;
