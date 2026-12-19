// Resolves the top-level variables of a target's own files against its
// dependencies' summaries, and writes each one's type and where that type is
// declared: what a program built on `@rules_dart//dart:analyzer` reads.
//
//   resolve --project <dir> --sdk-summary <file> [--summary <file>]...
//       --out <file>
import 'dart:io';

import 'package:analyzer/dart/analysis/results.dart';
import 'package:analyzer/dart/element/type.dart';
import 'package:rules_dart_analysis/summary_context.dart';

Future<void> main(List<String> args) async {
  final values = <String, List<String>>{};
  for (var i = 0; i + 1 < args.length; i += 2) {
    values.putIfAbsent(args[i], () => []).add(args[i + 1]);
  }
  final collection = summaryContextCollection(
    project: values['--project']!.single,
    sdkSummary: values['--sdk-summary']!.single,
    librarySummaries: values['--summary'] ?? const [],
  );
  final lines = <String>[];
  try {
    for (final context in collection.contexts) {
      final root = context.contextRoot.root.path;
      final files =
          context.contextRoot
              .analyzedFiles()
              .where((f) => f.endsWith('.dart'))
              .toList()
            ..sort();
      for (final path in files) {
        final result = await context.currentSession.getResolvedUnit(path);
        // With `/` on Windows too, as the expected output has it.
        final relative = path.substring(root.length + 1).replaceAll(r'\', '/');
        if (result is! ResolvedUnitResult) {
          lines.add('$relative: not resolved');
          continue;
        }
        for (final variable in result.libraryElement.topLevelVariables) {
          final type = variable.type;
          final declaration = type is InterfaceType ? type.element : null;
          lines.add(
            '$relative: ${variable.name}: '
            '${type.getDisplayString()} from ${declaration?.library.uri}, '
            'doc comment: ${declaration?.documentationComment}, '
            'name offset: ${declaration?.firstFragment.nameOffset}',
          );
        }
      }
    }
  } finally {
    await collection.dispose();
  }
  File(values['--out']!.single).writeAsStringSync('${lines.join('\n')}\n');
}
