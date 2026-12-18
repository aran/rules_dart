// Build-action runner for `dart analyze` over a staged project directory.
//
// It writes what the analyzer found as the target's analysis report
// (`summary_analyzer/sarif.dart`), and fails only when the report could not be
// trusted: options it refuses, or an analyzer that failed. The analysis
// server runs no analyzer plugin: what the plugins the build supplies
// (`--plugin`) report comes in a report of their own (`--plugin-report`,
// `plugin_analyzer.dart analyze-plugins`), merged into this one. Findings fail the
// check that reads the report (`analysis_check.dart`). Pure Dart (no shell)
// so the action is portable to Windows. It also serves as a persistent worker
// (see `runAnalysisAction`).
import 'dart:io';

import 'analyzer.dart';
import 'summary_analyzer/plugins.dart';
import 'summary_analyzer/sarif.dart' as sarif;

Future<void> main(List<String> args) => runAnalysisAction(args, analyze);

/// One analysis action: its [args] are the runner's.
Future<Result> analyze(List<String> args, Analyzers analyzers) async {
  String? dart;
  String? host;
  String? project;
  String? report;
  String? version;
  String? pluginReport;
  final own = <String>[];
  final governing = <String>[];
  final plugins = <String>{};
  for (var i = 0; i < args.length; i++) {
    switch (args[i]) {
      case '--host':
        host = args[++i];
      case '--dart':
        dart = args[++i];
      case '--project':
        project = args[++i];
      case '--report':
        report = args[++i];
      case '--sdk-version':
        version = args[++i];
      case '--own':
        own.add(args[++i]);
      case '--governing-options':
        governing.add(args[++i]);
      case '--plugin':
        plugins.add(args[++i]);
      case '--plugin-report':
        pluginReport = args[++i];
      default:
        return (
          exitCode: 64,
          output: 'analyze_runner: unknown argument ${args[i]}\n',
        );
    }
  }
  if (dart == null ||
      project == null ||
      report == null ||
      version == null ||
      own.isEmpty) {
    return (
      exitCode: 64,
      output:
          'analyze_runner: --dart, --project, --own, --report and '
          '--sdk-version are required\n',
    );
  }

  if (pluginRefusal(project, governing, supplied: plugins)
      case final refusal?) {
    return (exitCode: 4, output: refusal);
  }
  if (plugins.isNotEmpty != (pluginReport != null)) {
    return (
      exitCode: 64,
      output: 'analyze_runner: --plugin and --plugin-report go together\n',
    );
  }
  final analysis = await analyzers(
    host: host,
    cache: '$report.cache',
  ).analyze(dart, project);
  if (analysis.failure case final failure?) {
    return (
      exitCode: 4,
      output: analysis.findings.isEmpty
          ? failure
          : '$failure\nThe analysis failed, so what it found besides cannot '
                'be trusted:\n${sarif.report(analysis.findings)}',
    );
  }
  final checked = {...own, ...governing};
  final findings = [
    for (final f in analysis.findings)
      if (f.place.base == sarif.srcRoot && checked.contains(f.place.path)) f,
    if (pluginReport != null)
      ...sarif.readSarif(File(pluginReport).readAsStringSync()),
  ];
  File(report).writeAsStringSync(sarif.writeSarif(findings, version: version));
  // Bazel echoes any action output: a clean run stays silent, but for what
  // the analyzer itself logged.
  return (exitCode: 0, output: analysis.log);
}
