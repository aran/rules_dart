import 'dart:async';
import 'dart:io';

import 'package:runfiles/runfiles.dart';
import 'package:test/test.dart';

import 'served_process.dart';

/// The `dart_test` launcher as a process, over `test_runner_fixture.dart` (a
/// test with a plain `main`) and `test_runner_runner_fixture.dart` (a test
/// under `package:test`'s runner): that signalling or ending the launcher ends
/// the test it started, as `bazel run` of a `dart_test` needs.
///
/// The arguments are the runfiles paths of those tests' executables.
void main(List<String> args) {
  final runfiles = Runfiles.create();
  final plain = runfiles.rlocation(args[0]);
  final underRunner = runfiles.rlocation(args[1]);

  late Directory tmp;
  setUp(() => tmp = Directory.systemTemp.createTempSync('test_runner_sig.'));
  tearDown(() {
    try {
      tmp.deleteSync(recursive: true);
    } on FileSystemException {
      // On Windows a process just ended may hold a file a moment.
    }
  });

  // As `bazel run` runs it: nothing of the `bazel test` this test is run by
  // reaches the launcher, which would take its filter, shard and report.
  Map<String, String> environment(Map<String, String> extra) => {
    for (final MapEntry(:key, :value) in Platform.environment.entries)
      if (!key.startsWith('TESTBRIDGE_') &&
          !key.startsWith('TEST_SHARD') &&
          !key.startsWith('DART_TEST_') &&
          key != 'TEST_TOTAL_SHARDS' &&
          key != 'XML_OUTPUT_FILE' &&
          key != 'TEST_UNDECLARED_OUTPUTS_ANNOTATIONS_DIR')
        key: value,
    'RULES_DART_RUNNER_SNAPSHOT_DIR': tmp.path,
    ...extra,
  };

  Future<ServedRun> serve(
    String launcher, [
    Map<String, String> extra = const {},
  ]) => ServedRun.start(
    [launcher, if (launcher == plain) 'serve'],
    environment: environment(extra),
    includeParentEnvironment: false,
  );

  group('outside Windows', skip: Platform.isWindows ? 'no signals' : null, () {
    for (final (signal, status) in [
      (ProcessSignal.sigterm, 143),
      (ProcessSignal.sighup, 129),
    ]) {
      test('$signal to the launcher ends a plain test', () async {
        final run = await serve(plain);
        run.process.kill(signal);
        expect(await run.exitCode, status);
        await run.expectGone();
      });
    }

    test('SIGHUP to the launcher ends a test under the runner', () async {
      final run = await serve(underRunner, {'RUNNER_FIXTURE_SERVE': '1'});
      run.process.kill(ProcessSignal.sighup);
      expect(await run.exitCode, 129);
      await run.expectGone();
    });

    // The runner shuts down gracefully on a first SIGTERM, which a test that
    // is still running holds up, and ends at once on a second.
    test(
      'SIGTERM twice to the launcher ends a test under the runner',
      () async {
        final run = await serve(underRunner, {'RUNNER_FIXTURE_SERVE': '1'});
        run.process.kill(ProcessSignal.sigterm);
        await Future<void>.delayed(const Duration(seconds: 1));
        expect(await serves(run.port), isTrue, reason: 'still shutting down');
        run.process.kill(ProcessSignal.sigterm);
        expect(await run.exitCode, 143);
        await run.expectGone();
      },
    );

    test('SIGINT without a terminal is passed on, and the test ends as it '
        'chooses', () async {
      final run = await serve(plain);
      run.process.kill(ProcessSignal.sigint);
      expect(await run.exitCode, 7);
      expect(run.output, contains('clean'));
      await run.expectGone();
    });
  });

  // `TerminateProcess`, as `taskkill /F` or a job ending the launcher does.
  test(
    'on Windows, ending the launcher ends the test',
    skip: Platform.isWindows ? null : 'Windows only',
    () async {
      final run = await serve(plain);
      run.process.kill();
      await run.exitCode;
      final deadline = DateTime.now().add(const Duration(seconds: 15));
      while (await serves(run.port) && DateTime.now().isBefore(deadline)) {
        await Future<void>.delayed(const Duration(milliseconds: 200));
      }
      await run.expectGone();
    },
  );
}
