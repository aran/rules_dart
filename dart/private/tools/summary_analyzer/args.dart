// Command lines of the summary analyzer, and what every command answers.
import 'dart:io';

import 'package:path/path.dart' as p;

/// What a command reports, and its exit code.
typedef Result = ({int exitCode, String output});

/// How to analyze without summaries, closing every refusal.
const turnOff =
    'Analysis against summaries uses analyzer internals the Dart SDK does not '
    'support. To analyze every dependency from its source instead, build with '
    '--@rules_dart//dart:analysis_summaries=false.\n';

/// A malformed command line: exit 64, as `sysexits.h` has it.
Result usage(String problem) =>
    (exitCode: 64, output: 'summary_analyzer: $problem\n');

/// A bad argument.
class ArgsException implements Exception {
  ArgsException(this.message);
  final String message;
}

/// A command's `--name value` options.
class Args {
  Args._(this._values);

  /// Options whose values are kept as given: workspace paths, the SDK's
  /// version, and a label.
  static const _verbatim = {
    'own',
    'governing-options',
    'listed-options',
    'sdk-version',
    'config',
  };

  /// The options of [args], each value a path made absolute against the
  /// current directory, but those kept verbatim.
  factory Args.parse(Iterable<String> args) {
    final values = <String, List<String>>{};
    final list = args.toList();
    for (var i = 0; i < list.length; i++) {
      final arg = list[i];
      if (!arg.startsWith('--')) throw ArgsException('unexpected `$arg`');
      final name = arg.substring(2);
      if (++i == list.length) throw ArgsException('`$arg` needs a value');
      final value = list[i];
      values
          .putIfAbsent(name, () => [])
          .add(
            _verbatim.contains(name) ? value : p.normalize(p.absolute(value)),
          );
    }
    return Args._(values);
  }

  final Map<String, List<String>> _values;

  /// The one value of `--name`.
  String one(String name) {
    final values = _values[name];
    if (values == null || values.length != 1) {
      throw ArgsException('give `--$name` exactly once');
    }
    return values.single;
  }

  /// Every value of `--name`, in order.
  List<String> all(String name) => _values[name] ?? const [];
}

/// [args] with each `@file` where an option or the command may stand
/// replaced by the file's lines. An option's value is kept as given, so a
/// label may start with `@`.
List<String> expandFlagfiles(List<String> args) {
  final expanded = <String>[];
  for (var i = 0; i < args.length; i++) {
    final arg = args[i];
    if (arg.startsWith('--')) {
      expanded.add(arg);
      if (i + 1 < args.length) expanded.add(args[++i]);
    } else if (arg.startsWith('@')) {
      expanded.addAll(
        File(arg.substring(1)).readAsLinesSync().where((l) => l.isNotEmpty),
      );
    } else {
      expanded.add(arg);
    }
  }
  return expanded;
}
