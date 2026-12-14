import 'dart:async';
import 'dart:io';

/// The program `launcher_test` runs through the launcher, by its first
/// argument:
///
///   serve      holds a port and prints `<pid> <port>`; on SIGINT it shuts
///              down slowly, printing `clean` and exiting 7 half a second
///              later, unless a second SIGINT comes first, which makes it
///              exit 8 at once, as servers do; any other signal ends it
///   `exit <n>` exits n
///   detach     starts `sleep` detached, prints its pid and exits 0
///   sleep      sleeps for five minutes
Future<void> main(List<String> args) async {
  switch (args) {
    case ['serve']:
      final server = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
      var interrupted = false;
      ProcessSignal.sigint.watch().listen((_) async {
        if (interrupted) exit(8);
        interrupted = true;
        await Future<void>.delayed(const Duration(milliseconds: 500));
        stdout.writeln('clean');
        await stdout.flush();
        exit(7);
      });
      stdout.writeln('$pid ${server.port}');
      await stdout.flush();
    case ['exit', final code]:
      exit(int.parse(code));
    case ['detach']:
      final sleeper = await Process.start(Platform.resolvedExecutable, [
        'sleep',
      ], mode: ProcessStartMode.detached);
      stdout.writeln(sleeper.pid);
    case ['sleep']:
      await Future<void>.delayed(const Duration(minutes: 5));
    default:
      stderr.writeln('launcher_fixture: unknown arguments $args');
      exit(2);
  }
}
