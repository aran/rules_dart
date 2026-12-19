/// The analysis context of one target's own files, read against the analyzer
/// summaries of what it depends on.
///
/// With `--@rules_dart//dart:analysis_summaries` (on by default), every
/// library's `DartInfo.summaries` holds its analyzer summary: its
/// declarations, without bodies or anything informative (offsets, doc
/// comments). An analysis of a target's own files reads its dependencies from
/// those summaries rather than their source, so it re-runs only when a
/// declaration it can see changes. `dart_analyze` does so, and so can a
/// program of your own, run by a rule or an aspect: `summary_analysis_inputs`
/// in `@rules_dart//dart:utils.bzl` stages the target's project and names the
/// summaries, [summaryContextCollection] reads them, and [StagedProject] says
/// what each file is called outside the project.
///
/// A summary is read only by the analyzer that wrote it, which is built from
/// the source of the SDK the analysis is for: depend on
/// `@rules_dart//dart:analyzer`, that SDK's `package:analyzer`, never on
/// `package:analyzer` from pub. An element of a dependency has what its
/// summary holds and nothing more: no doc comment, and no offset into its
/// source.
library;

// `package:analyzer` reads and writes summaries only in its `src/` API.
// ignore_for_file: implementation_imports

import 'package:analyzer/file_system/physical_file_system.dart';
import 'package:analyzer/src/dart/analysis/analysis_context_collection.dart';
import 'package:analyzer/src/dart/analysis/byte_store.dart';
import 'package:analyzer/src/dart/analysis/experiments.dart';

/// A fresh context collection over the staged [project], reading the SDK from
/// [sdkSummary] and every other library from one of [librarySummaries].
///
/// The SDK is read from its summary alone, which holds everything the analyzer
/// reads of it (its libraries, its version, its allowed experiments), so no
/// file of the SDK is an input. [optionsFile], when given, holds the options
/// of every file; otherwise each file's are found as `dart analyze` finds
/// them, walking up from it, which in a staged project ends at its root.
/// Nothing is cached across collections: two collections share no state, so
/// a persistent worker may build one per request.
///
/// Paths may be relative to the current directory. The files its contexts
/// analyze are the target's own; [StagedProject.shortPathOf] names them.
AnalysisContextCollectionImpl summaryContextCollection({
  required String project,
  required String sdkSummary,
  Iterable<String> librarySummaries = const [],
  String? optionsFile,
}) {
  final provider = PhysicalResourceProvider.INSTANCE;
  final path = provider.pathContext;
  String absolute(String p) => path.normalize(path.absolute(p));
  final sdk = absolute(sdkSummary);
  return AnalysisContextCollectionImpl(
    includedPaths: [absolute(project)],
    optionsFile: optionsFile == null ? null : absolute(optionsFile),
    sdkPath: path.dirname(sdk),
    sdkSummaryPath: sdk,
    librarySummaryPaths: [for (final s in librarySummaries) absolute(s)],
    byteStore: MemoryByteStore(),
    resourceProvider: provider,
  );
}

/// The project `summary_analysis_inputs` stages for a target, at the
/// directory `inputs.project.dirname` names: where each of its files comes
/// from.
///
/// Where a file sits in the project is this class's to know: name files by
/// [shortPathOf], and find them by [pathOf].
final class StagedProject {
  /// The project at [directory], which may be relative to the current
  /// directory.
  StagedProject(String directory)
    : path = _paths.normalize(_paths.absolute(directory));

  static final _paths = PhysicalResourceProvider.INSTANCE.pathContext;

  /// The project's directory, absolute.
  final String path;

  /// The Bazel `short_path` of the file staged at [file], an absolute path:
  /// `lib/a.dart` in the main repository, `../<repo>/lib/a.dart` in another.
  /// Null for a file that is not staged from a repository, such as one of a
  /// dependency.
  String? shortPathOf(String file) {
    if (!_paths.isWithin(path, file)) return null;
    final [top, ...rest] = _paths.split(_paths.relative(file, from: path));
    if (rest.isEmpty || top == '.dart_tool') return null;
    return [
      if (top != 'src') ...['..', top],
      ...rest,
    ].join('/');
  }

  /// Where the file of `short_path` [shortPath] is staged, if it is: the
  /// inverse of [shortPathOf].
  String pathOf(String shortPath) => _paths.normalize(
    _paths.join(path, 'src', _paths.joinAll(shortPath.split('/'))),
  );
}

/// Why this analyzer cannot analyze for the SDK at [sdk] whose `version` file
/// says [sdkVersion], or null when it can.
///
/// The toolchains pair the analyzer with its SDK by release; this catches a
/// pairing gone wrong (a checkout of another release) before it gives answers
/// that differ from `dart analyze`.
String? sdkMismatch(String sdk, String sdkVersion) {
  final language = ExperimentStatus.currentVersion;
  final parts = sdkVersion.split('.');
  if (parts.length >= 2 &&
      parts[0] == '${language.major}' &&
      parts[1] == '${language.minor}') {
    return null;
  }
  return 'This analyzer is built from the source of '
      'Dart ${language.major}.${language.minor}, but the SDK at $sdk is '
      '$sdkVersion. Register the analyzer toolchains of that SDK '
      '(`dart_analyzer_toolchain` and `dart_analyzer_library_toolchain`).\n';
}
