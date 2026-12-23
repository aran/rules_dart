import 'dart:async';
import 'dart:io';

import 'package:test/test.dart';

import 'launcher_config.dart';
import 'launcher_signals.dart';
import 'windows_job.dart';

/// The pure parts of the `dart_binary` launcher, in process: `launcher_test`
/// runs the real launcher for what a process shows.
void main() {
  group('splitVmOptions', () {
    test('takes the VM options out, wherever they are, in order', () {
      final split = splitVmOptions([
        'serve',
        '--vm_option=--observe=0',
        '--port=1',
        '--vm_option=-DA=x=y',
      ]);
      expect(split.vm, ['--observe=0', '-DA=x=y']);
      expect(split.program, ['serve', '--port=1']);
    });

    test('leaves the program everything from `--` on', () {
      final split = splitVmOptions([
        '--vm_option=--observe',
        '--',
        '--vm_option=--observe',
        '--',
      ]);
      expect(split.vm, ['--observe']);
      expect(split.program, ['--', '--vm_option=--observe', '--']);
    });

    test('leaves the program what only resembles the flag', () {
      const args = ['--vm_option', '--vm_options=--observe', '-vm_option=-x'];
      final split = splitVmOptions(args);
      expect(split.vm, isEmpty);
      expect(split.program, args);
    });

    test('refuses what the VM would run as the program', () {
      for (final value in ['', 'observe', '-', '--']) {
        expect(
          () => splitVmOptions(['--vm_option=$value']),
          throwsFormatException,
          reason: value,
        );
      }
    });
  });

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

    test('holds a signal that comes between two VMs for the second', () async {
      final relay = SignalRelay(windows: false, stdinIsTerminal: true);
      final first = _FakeProcess();
      final firstStatus = relay.wait(first);
      relay.handle(ProcessSignal.sigterm);
      expect(first.killed, [ProcessSignal.sigterm]);
      first.finish(-15);
      expect(await firstStatus, -15);

      relay.handle(ProcessSignal.sighup);
      expect(first.killed, hasLength(1), reason: 'the first VM is gone');
      final second = _FakeProcess();
      unawaited(relay.wait(second));
      expect(second.killed, [ProcessSignal.sighup]);
    });

    test('says whether a signal has come', () {
      final relay = SignalRelay(windows: false, stdinIsTerminal: true);
      expect(relay.signalled, isFalse);
      relay.handle(ProcessSignal.sigint);
      expect(relay.signalled, isTrue);
    });

    group('run', skip: Platform.isWindows ? 'needs /bin/sh' : null, () {
      test('returns what Process.run does', () async {
        final relay = SignalRelay(windows: false, stdinIsTerminal: true);
        final result = await relay.run('/bin/sh', [
          '-c',
          r'echo "out $0"; echo err >&2; exit 3',
          'zero',
        ]);
        expect(result.exitCode, 3);
        expect(result.stdout, 'out zero\n');
        expect(result.stderr, 'err\n');
      });

      test('passes a signal on to what it runs', () async {
        final relay = SignalRelay(windows: false, stdinIsTerminal: true);
        final result = relay.run('/bin/sh', ['-c', 'exec sleep 30']);
        await Future<void>.delayed(const Duration(milliseconds: 200));
        relay.handle(ProcessSignal.sigterm);
        expect((await result).exitCode, isNegative);
      });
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
