// The summary analyzer's commands, one command line at a time or as a
// persistent worker, every request a command line of its own and a fresh
// analysis context: one request can never see another's files.
import 'dart:async';
import 'dart:io';

import 'package:bazel_worker/bazel_worker.dart';

import 'analyze.dart';
import 'args.dart';
import 'library_plugins.dart';
import 'summarize.dart';

/// Runs the command line [args], or with `--persistent_worker` serves Bazel's
/// worker protocol, analyzing with [plugins] where it analyzes.
Future<void> runMain(List<String> args, {LibraryPlugins? plugins}) async {
  if (args.contains('--persistent_worker')) {
    await _Worker(plugins).run();
    exit(0);
  }
  final result = await run(expandFlagfiles(args), plugins);
  stderr.write(result.output);
  exit(result.exitCode);
}

/// Runs one command line.
///
/// An error the analyzer throws where nothing awaits it (its scheduler's own
/// work) fails the command too, rather than the process or a later request.
Future<Result> run(List<String> args, LibraryPlugins? plugins) {
  final done = Completer<Result>();
  runZonedGuarded(
    () async {
      final result = await _run(args, plugins);
      if (!done.isCompleted) done.complete(result);
    },
    (e, stack) {
      if (done.isCompleted) return;
      done.complete((exitCode: 1, output: '${crashed(e, stack)}\n$turnOff'));
    },
  );
  return done.future;
}

Future<Result> _run(List<String> args, LibraryPlugins? plugins) async {
  if (args.isEmpty) return usage('no command');
  final Args parsed;
  try {
    parsed = Args.parse(args.skip(1));
  } on ArgsException catch (e) {
    return usage(e.message);
  }
  try {
    return switch ((args.first, plugins)) {
      ('sdk-summary', _) => await sdkSummary(parsed),
      ('summarize', _) => await summarize(parsed),
      ('analyze', _) => await analyze(parsed, plugins: plugins),
      ('analyze-plugins', final plugins?) => await analyzePlugins(
        parsed,
        plugins,
      ),
      ('check-plugins', final plugins?) => checkPlugins(parsed, plugins.names),
      (final other, _) => usage('unknown command `$other`'),
    };
  } on ArgsException catch (e) {
    return usage(e.message);
  } catch (e, stack) {
    return (exitCode: 1, output: 'summary_analyzer: $e\n$stack\n$turnOff');
  }
}

class _Worker extends AsyncWorkerLoop {
  _Worker(this._plugins);

  final LibraryPlugins? _plugins;
  final _home = Directory.current.path;

  @override
  Future<WorkResponse> performRequest(WorkRequest request) async {
    final sandbox = request.sandboxDir;
    Directory.current = sandbox.isEmpty
        ? _home
        : Directory(sandbox).isAbsolute
        ? sandbox
        : '$_home/$sandbox';
    final result = await run(expandFlagfiles(request.arguments), _plugins);
    return WorkResponse(exitCode: result.exitCode, output: result.output);
  }
}
