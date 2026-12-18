// `bazel run @rules_dart//dart/analysis:sarif_to_json -- <report.sarif>`:
// prints a `dart_analyze` analysis report (`summary_analyzer/sarif.dart`) as
// `dart analyze --format=json` prints its diagnostics, each file named by its
// workspace path (one outside the workspace by its path below the execution
// root, `external/...`).
import 'dart:convert';
import 'dart:io';

import 'summary_analyzer/sarif.dart';

void main(List<String> args) {
  if (args.length != 1) {
    stderr.writeln('usage: sarif_to_json <report.sarif>');
    exit(64);
  }
  final cwd = Platform.environment['BUILD_WORKING_DIRECTORY'];
  final file = File(args.single);
  final input = cwd == null || file.isAbsolute
      ? file
      : File('$cwd${Platform.pathSeparator}${args.single}');
  stdout.writeln(
    jsonEncode(dartAnalyzeJson(readSarif(input.readAsStringSync()))),
  );
}
