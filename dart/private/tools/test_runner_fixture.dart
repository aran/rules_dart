import 'dart:convert';
import 'dart:io';

import 'package:test_cpu/test_cpu.dart';

/// Stands in for a compiled test `main` under `test_runner_test.dart`.
///
/// - `stream`: announces itself on stdout and stderr, then echoes one line of
///   stdin. The driver sends that line only once it has seen both
///   announcements, so the echo proves they arrived while this was running.
/// - `leak <release>`: starts a copy of itself in `linger` mode that shares
///   this process's stdio, then exits without waiting for it.
/// - `linger <release>`: holds that stdio open until `<release>` exists.
/// - `env`: prints the names of its environment variables, one a line.
/// - `files`: prints the path of each file below its working directory, one a
///   line.
/// - `spin <ms>`: keeps a core busy for `<ms>` milliseconds, then prints the
///   user CPU time it has used, in microseconds.
/// - `serve`: holds a port and prints `<pid> <port>`; on SIGINT it shuts down
///   slowly, printing `clean` and exiting 7 half a second later; any other
///   signal ends it (`test_runner_signals_test.dart`).
/// - nothing: passes, so that it runs as a test of its own.
Future<void> main(List<String> args) async {
  switch (args) {
    case ['stream']:
      stdout.writeln('stdout-ready');
      stderr.writeln('stderr-ready');
      final line = await stdin
          .transform(utf8.decoder)
          .transform(const LineSplitter())
          .first;
      stdout.writeln('echo:$line');
    case ['leak', final release]:
      await Process.start(Platform.resolvedExecutable, [
        Platform.script.toFilePath(),
        'linger',
        release,
      ], mode: ProcessStartMode.inheritStdio);
      exit(0);
    case ['linger', final release]:
      while (!File(release).existsSync()) {
        await Future<void>.delayed(const Duration(milliseconds: 50));
      }
    case ['env']:
      Platform.environment.keys.forEach(stdout.writeln);
    case ['files']:
      final here = Directory.current.path;
      for (final file in Directory.current.listSync(recursive: true)) {
        if (file is! File) continue;
        stdout.writeln(
          file.path.substring(here.length + 1).replaceAll(r'\', '/'),
        );
      }
    case ['spin', final ms]:
      final clock = Stopwatch()..start();
      var x = 0;
      while (clock.elapsedMilliseconds < int.parse(ms)) {
        x = (x * 31 + 7) & 0xffff;
      }
      stdout.writeln(x < 0 ? 0 : processCpu().user.inMicroseconds);
    case ['serve']:
      final server = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
      ProcessSignal.sigint.watch().listen((_) async {
        await Future<void>.delayed(const Duration(milliseconds: 500));
        stdout.writeln('clean');
        await stdout.flush();
        exit(7);
      });
      stdout.writeln('$pid ${server.port}');
      await stdout.flush();
    case []:
      break;
    default:
      stderr.writeln(
        'usage: stream | leak <release> | linger <release> | env | files | '
        'spin <ms> | serve',
      );
      exit(2);
  }
}
