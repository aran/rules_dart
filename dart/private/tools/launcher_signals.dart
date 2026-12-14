import 'dart:io';

/// Keeps the VM a launcher started from outliving a signal sent to the
/// launcher alone.
///
/// A supervisor (`ibazel`, `timeout`, `docker stop`) signals the process it
/// started, the launcher, not the VM; a launcher that died of it would leave
/// the VM running, holding its port. So the launcher handles the signals
/// itself, passes them on, and waits for the VM to end.
///
/// SIGTERM and SIGHUP are always passed on. SIGINT is always watched, so that
/// the launcher outlives the VM and returns its status, but passed on only
/// when stdin is not a terminal: a terminal's Ctrl-C reached the whole
/// foreground process group, the VM included, and a second one would cut its
/// shutdown short. A signal that arrives before the VM exists is held and
/// passed on once it does, since the VM started too late to get it.
///
/// Windows has no signals to pass on. A console Ctrl-C reaches every process
/// on the console, the VM included, so the launcher only waits for it; an
/// interrupt that came before the VM existed ends the VM. Ending the launcher
/// itself ends the VM through its job (`windows_job.dart`).
class SignalRelay {
  SignalRelay({required this.windows, required this.stdinIsTerminal});

  /// Watches the signals for this process; call it before anything else, so
  /// that none ends the launcher while it starts the VM.
  factory SignalRelay.watch() {
    final relay = SignalRelay(
      windows: Platform.isWindows,
      stdinIsTerminal: _stdinIsTerminal(),
    );
    for (final signal in relay.watched) {
      signal.watch().listen(relay.handle);
    }
    return relay;
  }

  final bool windows;

  /// Whether stdin is a terminal, which decides whether SIGINT is passed on.
  final bool stdinIsTerminal;

  final _pending = <ProcessSignal>[];
  Process? _vm;

  /// The signals the launcher handles instead of dying of them. Dart reports
  /// only a console Ctrl-C (as SIGINT) and its closing (as SIGHUP) on Windows,
  /// and the system ends a process after a close whatever it does.
  List<ProcessSignal> get watched => windows
      ? const [ProcessSignal.sigint]
      : const [
          ProcessSignal.sigterm,
          ProcessSignal.sighup,
          ProcessSignal.sigint,
        ];

  /// Passes [signal] on to the VM, or holds it until there is one.
  void handle(ProcessSignal signal) {
    final vm = _vm;
    if (vm == null) {
      _pending.add(signal);
    } else if (!windows &&
        (signal != ProcessSignal.sigint || !stdinIsTerminal)) {
      vm.kill(signal);
    }
  }

  /// Passes on what arrived before [vm] started, then waits for it and
  /// returns its exit code.
  Future<int> wait(Process vm) {
    _vm = vm;
    for (final signal in _pending) {
      vm.kill(signal);
    }
    _pending.clear();
    return vm.exitCode;
  }
}

/// Whether stdin is a terminal. A launcher started with stdin closed (`<&-`)
/// has none.
bool _stdinIsTerminal() {
  try {
    return stdin.hasTerminal;
  } on StdinException {
    return false;
  }
}
