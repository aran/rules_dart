import 'dart:io';

import 'package:test/test.dart';

/// What `test_runner_test` runs through its launcher as a test under
/// `package:test`'s runner. Run on its own, it passes.
///
/// With `RUNNER_FIXTURE_EXIT_IF_LOADED=<file>`, a load of the suite once the
/// file exists ends the VM with `exit(0)` before declaring a test, from the
/// test's own isolate. The first load makes the file.
///
/// With `RUNNER_FIXTURE_SERVE=1`, the one test holds a port, prints
/// `<pid> <port>` and waits for the VM to be ended
/// (`test_runner_signals_test.dart`).
void main() {
  final loaded = Platform.environment['RUNNER_FIXTURE_EXIT_IF_LOADED'];
  if (loaded != null) {
    if (File(loaded).existsSync()) exit(0);
    File(loaded).createSync();
  }
  if (Platform.environment['RUNNER_FIXTURE_SERVE'] == '1') {
    test('serves until ended', () async {
      final server = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
      stdout.writeln('$pid ${server.port}');
      await stdout.flush();
      await Future<void>.delayed(const Duration(minutes: 5));
    }, timeout: Timeout.none);
    return;
  }
  test('runs under the runner', () => expect(1 + 1, 2));
}
