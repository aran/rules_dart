// `dart analyze --format=json` over a staged project, as the reference an
// analysis report is compared with (`analysis_compare.dart`): its output
// unchanged, but each file named as the report names it (`Staging`), and only
// the diagnostics of the files an analysis checks, as each analyzer reports
// only those.
//
//   upstream_analysis --dart <dart> --project <dir> [--own <path>]...
//       [--governing-options <path>]... --out <file>
import 'dart:convert';
import 'dart:io';

import 'summary_analyzer/sarif.dart';

Future<void> main(List<String> args) async {
  String? dart, project, out;
  final checked = <String>{};
  for (var i = 0; i < args.length; i++) {
    switch (args[i]) {
      case '--dart':
        dart = args[++i];
      case '--project':
        project = args[++i];
      case '--out':
        out = args[++i];
      case '--own' || '--governing-options':
        checked.add(args[++i]);
      default:
        stderr.writeln('upstream_analysis: unknown argument ${args[i]}');
        exit(64);
    }
  }
  if (dart == null || project == null || out == null) {
    stderr.writeln(
      'upstream_analysis: --dart, --project and --out are required',
    );
    exit(64);
  }
  final cache = Directory('$out.cache')..createSync(recursive: true);
  final result = await Process.run(dart, [
    'analyze',
    '--format=json',
    '--no-plugins',
    '--cache=${cache.absolute.path}',
    project,
  ]);
  cache.deleteSync(recursive: true);
  final json = (result.stdout as String)
      .split('\n')
      .firstWhere((l) => l.startsWith('{'), orElse: () => '');
  if (result.exitCode > 3 || json.isEmpty) {
    stderr.write(
      '`dart analyze` exited with ${result.exitCode}.\n'
      '${result.stdout}${result.stderr}',
    );
    exit(1);
  }
  final staging = Staging(project);
  final report = jsonDecode(json) as Map<String, Object?>;
  report['diagnostics'] = [
    for (final d in report['diagnostics'] as List)
      if (staging.locate(((d as Map)['location'] as Map)['file'] as String)
          case (:final path, base: srcRoot) when checked.contains(path))
        d,
  ];
  for (final d in report['diagnostics'] as List) {
    final locations = [
      (d as Map)['location'] as Map,
      for (final c in (d['contextMessages'] as List?) ?? const [])
        (c as Map)['location'] as Map,
    ];
    for (final l in locations) {
      l['file'] = staging.locate(l['file'] as String).path;
    }
    for (final key in ['problemMessage', 'correctionMessage']) {
      if (d[key] case final String text) d[key] = staging.unstage(text);
    }
    for (final c in (d['contextMessages'] as List?) ?? const []) {
      (c as Map)['message'] = staging.unstage(c['message'] as String);
    }
  }
  report.remove('memory');
  File(out).writeAsStringSync(
    '${const JsonEncoder.withIndent('  ').convert(report)}\n',
  );
}
