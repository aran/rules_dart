// The verdict of the `dart_analyze` aspect's analysis: fails when the
// target's analysis report (`summary_analyzer/sarif.dart`) holds a finding
// `dart analyze` fails on, printing them as `dart analyze` does.
//
// It reads nothing but the report, so the check and the report cannot
// disagree.
import 'dart:io';

import 'summary_analyzer/sarif.dart';

void main(List<String> args) {
  String? reportPath;
  String? stamp;
  var fatalInfos = false;
  for (var i = 0; i < args.length; i++) {
    switch (args[i]) {
      case '--report':
        reportPath = args[++i];
      case '--stamp':
        stamp = args[++i];
      case '--fatal-infos':
        fatalInfos = true;
      default:
        stderr.writeln('analysis_check: unknown argument ${args[i]}');
        exit(64);
    }
  }
  if (reportPath == null || stamp == null) {
    stderr.writeln('analysis_check: --report and --stamp are required');
    exit(64);
  }

  final findings = readSarif(File(reportPath).readAsStringSync());
  final code = analyzeExitCode(findings, fatalInfos: fatalInfos);
  if (code != 0) {
    stderr.write(report(findings));
    exit(code);
  }
  File(stamp).writeAsStringSync('analyzed\n');
}
