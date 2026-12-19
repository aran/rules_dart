// The analysis context every command builds: one staged project, read against
// the SDK and the dependencies' summaries.
//
// Built as `@rules_dart//dart/analysis` builds it, from the same file. The
// summary analyzer is built on the `package:analyzer` of its own source
// repository, and that library on the one the analyzer library toolchain
// resolves to, so the analyzer takes the file among its sources rather than
// depending on the library.
import 'package:analyzer/src/dart/analysis/analysis_context_collection.dart';

// ignore: avoid_relative_lib_imports
import '../../../analysis/lib/summary_context.dart' as shared;

import 'args.dart';

// ignore: avoid_relative_lib_imports
export '../../../analysis/lib/summary_context.dart' show StagedProject;

/// A fresh context collection over `--project`, with `--sdk-summary` and
/// every `--summary`, and `--options` for every file when given.
AnalysisContextCollectionImpl newCollection(Args args) =>
    shared.summaryContextCollection(
      project: args.one('project'),
      sdkSummary: args.one('sdk-summary'),
      librarySummaries: args.all('summary'),
      optionsFile: args.all('options').singleOrNull,
    );

/// Why this analyzer cannot analyze for the SDK at [sdk] whose `version` file
/// says [sdkVersion], or null when it can.
String? sdkMismatch(String sdk, String sdkVersion) {
  final mismatch = shared.sdkMismatch(sdk, sdkVersion);
  return mismatch == null ? null : 'summary_analyzer: $mismatch$turnOff';
}
