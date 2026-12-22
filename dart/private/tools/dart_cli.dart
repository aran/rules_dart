// `Analyzer` by running `dart analyze` and `dart fix` themselves.
import 'dart:convert';
import 'dart:io';

import 'analyzer.dart';
import 'summary_analyzer/doc_imports.dart';
import 'summary_analyzer/sarif.dart';

/// Runs the SDK's `dart analyze` and `dart fix --apply`.
class DartCli implements Analyzer {
  /// Runs them caching in [cache], which is emptied first and removed when
  /// a command ends.
  DartCli({required String cache}) : _cache = Directory(cache);

  final Directory _cache;

  @override
  Future<Analysis> analyze(String dart, String project) async {
    final out = await _run(dart, [
      'analyze',
      '--format=json',
      // As the analysis server is started (`analysis_server.dart`).
      '--no-plugins',
      '--cache=${_cache.absolute.path}',
      project,
    ]);
    final staging = Staging(project);
    final log = staging.unstage(out.stderr);
    // 1 to 3 say what it found; 4 that the server failed, and anything else
    // that `dart analyze` did.
    if (out.exitCode < 0 || out.exitCode > 3) {
      return (
        findings: const <Finding>[],
        failure:
            '`dart analyze` exited with ${out.exitCode}.\n'
            '${staging.unstage(out.stdout)}$log',
        log: log,
      );
    }
    final json = out.stdout
        .split('\n')
        .firstWhere((l) => l.startsWith('{'), orElse: () => '');
    if (json.isEmpty) {
      return (
        findings: const <Finding>[],
        failure: '`dart analyze` wrote no report.\n${out.stdout}$log',
        log: log,
      );
    }
    return (
      findings: _withoutUnresolvedDocImports(
        findingsOfJson(jsonDecode(json) as Map<String, Object?>, staging),
        project,
      ),
      failure: null,
      log: log,
    );
  }

  // `dart fix` has no `--cache`: its server caches under the home directory,
  // so the home is the cache.
  @override
  Future<Output> fix(
    String dart,
    String root, {
    List<String> codes = const [],
  }) => _run(
    dart,
    ['fix', '--apply', for (final code in codes) '--code=$code', root],
    environment: {
      Platform.isWindows ? 'LOCALAPPDATA' : 'HOME': _cache.absolute.path,
    },
  );

  Future<Output> _run(
    String dart,
    List<String> args, {
    Map<String, String>? environment,
  }) async {
    if (_cache.existsSync()) _cache.deleteSync(recursive: true);
    _cache.createSync(recursive: true);
    try {
      final result = await Process.run(dart, args, environment: environment);
      return (
        exitCode: result.exitCode,
        stdout: result.stdout as String,
        stderr: result.stderr as String,
      );
    } finally {
      try {
        _cache.deleteSync(recursive: true);
      } on FileSystemException {
        // A file the server held open on Windows: the next run clears it.
      }
    }
  }
}

/// The findings of `dart analyze --format=json`'s [report], each file named
/// as [staging] names it.
///
/// It writes 0 for a context message's offset (it looks the file up by its
/// `file:` URI rather than its path), and no length, so both are found from
/// the file's lines, as the analysis server found the line and column from
/// them.
List<Finding> findingsOfJson(Map<String, Object?> report, Staging staging) {
  final lines = <String, List<int>>{};
  int offsetIn(String file, Map<String, Object?> position) {
    final starts = lines.putIfAbsent(
      file,
      () => lineStarts(File(file).readAsStringSync()),
    );
    return starts[(position['line'] as int) - 1] +
        (position['column'] as int) -
        1;
  }

  Place place(Map<String, Object?> location, {required bool offsets}) {
    final file = location['file'] as String;
    final range = (location['range'] as Map).cast<String, Object?>();
    final start = (range['start'] as Map).cast<String, Object?>();
    final end = (range['end'] as Map).cast<String, Object?>();
    final (:path, :base) = staging.locate(file);
    final offset = offsets ? start['offset'] as int : offsetIn(file, start);
    final endOffset = offsets ? end['offset'] as int : offsetIn(file, end);
    return Place(
      path: path,
      base: base,
      offset: offset,
      length: endOffset - offset,
      startLine: start['line'] as int,
      startColumn: start['column'] as int,
      endLine: end['line'] as int,
      endColumn: end['column'] as int,
    );
  }

  return [
    for (final d in report['diagnostics'] as List)
      if (d case final Map<String, Object?> d)
        Finding(
          code: d['code'] as String,
          severity: d['severity'] as String,
          type: d['type'] as String,
          message: staging.unstage(d['problemMessage'] as String),
          correction: switch (d['correctionMessage']) {
            final String c => staging.unstage(c),
            _ => null,
          },
          url: d['documentation'] as String?,
          place: place((d['location'] as Map).cast(), offsets: true),
          related: [
            for (final c in (d['contextMessages'] as List?) ?? const [])
              if (c case final Map<String, Object?> c)
                Related(
                  staging.unstage(c['message'] as String),
                  place((c['location'] as Map).cast(), offsets: false),
                ),
          ],
        ),
  ];
}

/// [findings] less what `withoutUnresolvedDocImports` leaves out.
List<Finding> _withoutUnresolvedDocImports(
  List<Finding> findings,
  String project,
) => withoutUnresolvedDocImports(
  findings,
  project: project,
  code: (f) => f.code,
  file: (f) =>
      f.place.base == srcRoot ? '$project/src/${f.place.path}' : f.place.path,
  message: (f) => f.message,
  line: (f) => f.place.startLine,
  column: (f) => f.place.startColumn,
);
