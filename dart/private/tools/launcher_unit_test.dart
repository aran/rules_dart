import 'dart:async';
import 'dart:io';

import 'package:test/test.dart';

import 'launcher_config.dart';
import 'launcher_signals.dart';
import 'windows_job.dart';

/// The pure parts of the `dart_binary` launcher, in process: `launcher_test`
/// runs the real launcher for what a process shows.
void main() {
  group('SignalRelay', () {
    test('passes SIGTERM and SIGHUP on', () async {
      final relay = SignalRelay(windows: false, stdinIsTerminal: true);
      final vm = _FakeProcess();
      final status = relay.wait(vm);
      relay
        ..handle(ProcessSignal.sigterm)
        ..handle(ProcessSignal.sighup);
      expect(vm.killed, [ProcessSignal.sigterm, ProcessSignal.sighup]);
      vm.finish(-15);
      expect(await status, -15);
    });

    test('passes SIGINT on without a terminal', () {
      final relay = SignalRelay(windows: false, stdinIsTerminal: false);
      final vm = _FakeProcess();
      unawaited(relay.wait(vm));
      relay.handle(ProcessSignal.sigint);
      expect(vm.killed, [ProcessSignal.sigint]);
    });

    test('leaves SIGINT to a terminal, which sent the VM its own', () {
      final relay = SignalRelay(windows: false, stdinIsTerminal: true);
      final vm = _FakeProcess();
      unawaited(relay.wait(vm));
      relay.handle(ProcessSignal.sigint);
      expect(vm.killed, isEmpty);
    });

    test('holds a signal that comes before the VM, then passes it on', () {
      final relay = SignalRelay(windows: false, stdinIsTerminal: true)
        ..handle(ProcessSignal.sigint)
        ..handle(ProcessSignal.sigterm);
      final vm = _FakeProcess();
      unawaited(relay.wait(vm));
      expect(vm.killed, [
        ProcessSignal.sigint,
        ProcessSignal.sigterm,
      ], reason: 'the VM started too late to get even a terminal\'s SIGINT');
    });

    test('watches SIGINT, SIGTERM and SIGHUP outside Windows', () {
      expect(
        SignalRelay(windows: false, stdinIsTerminal: false).watched,
        unorderedEquals([
          ProcessSignal.sigint,
          ProcessSignal.sigterm,
          ProcessSignal.sighup,
        ]),
      );
    });

    group('on Windows', () {
      test('watches only the console\'s Ctrl-C', () {
        expect(SignalRelay(windows: true, stdinIsTerminal: true).watched, [
          ProcessSignal.sigint,
        ]);
      });

      test('passes nothing on: the console sent the VM its own', () {
        final relay = SignalRelay(windows: true, stdinIsTerminal: false);
        final vm = _FakeProcess();
        unawaited(relay.wait(vm));
        relay.handle(ProcessSignal.sigint);
        expect(vm.killed, isEmpty);
      });

      test('ends a VM started after the interrupt', () {
        final relay = SignalRelay(windows: true, stdinIsTerminal: true)
          ..handle(ProcessSignal.sigint);
        final vm = _FakeProcess();
        unawaited(relay.wait(vm));
        expect(vm.killed, [ProcessSignal.sigint]);
      });
    });
  });

  test('a VM killed by a signal is reported as a shell does', () {
    expect(launcherExitCode(3), 3);
    expect(launcherExitCode(-15), 143);
    expect(launcherExitCode(-2), 130);
  });

  // `JOBOBJECT_EXTENDED_LIMIT_INFORMATION` on 64-bit Windows, by its headers.
  test('the job limits have the layout Windows reads', () {
    expect(extendedLimitLayout(), (size: 144, limitFlagsOffset: 16));
  });
}

/// A VM that records the signals it is sent and ends when told.
class _FakeProcess implements Process {
  final killed = <ProcessSignal>[];
  final _exit = Completer<int>();

  void finish(int code) => _exit.complete(code);

  @override
  bool kill([ProcessSignal signal = ProcessSignal.sigterm]) {
    killed.add(signal);
    return true;
  }

  @override
  Future<int> get exitCode => _exit.future;

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}
