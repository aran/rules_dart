import 'dart:async';
import 'dart:io';
import 'dart:isolate';

import 'package:test/test.dart';

/// What `test_runner_test` runs through its launcher as a test under
/// `package:test`'s runner. Run on its own, it passes.
///
/// With `RUNNER_FIXTURE_EXIT_IF_LOADED=<file>`, the second load of the suite
/// (the file exists by then) ends the VM with `exit(0)` before declaring a
/// test, from the test's own isolate.
///
/// With `RUNNER_FIXTURE_SERVE=1`, the one test holds a port, prints
/// `<pid> <port>` and waits for the VM to be ended
/// (`test_runner_signals_test.dart`).
///
/// With `RUNNER_FIXTURE_FALSE_PASS`, the run ends with exit code 0 and did not
/// pass: `exit` calls `exit(0)` in the first of two cases, `cleared` empties
/// `TEST_TMPDIR` before it does, and `isolate` fails and leaves an isolate
/// running that sets `exitCode` to 0.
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
  switch (Platform.environment['RUNNER_FIXTURE_FALSE_PASS']) {
    case final String how && ('exit' || 'cleared'):
      test('exits', () {
        if (how == 'cleared') {
          for (final entry in Directory(
            Platform.environment['TEST_TMPDIR']!,
          ).listSync()) {
            entry.deleteSync(recursive: true);
          }
        }
        exit(0);
      });
      test('never starts', () => fail('ran'));
      return;
    case 'isolate':
      test('fails', () async {
        await Isolate.spawn(_passes, null);
        fail('failed');
      });
      return;
  }
  test('runs under the runner', () => expect(1 + 1, 2));
}

void _passes(Object? _) =>
    Timer.periodic(const Duration(milliseconds: 1), (_) => exitCode = 0);
