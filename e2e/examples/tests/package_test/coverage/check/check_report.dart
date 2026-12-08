import 'dart:io';

import 'package:runfiles/runfiles.dart';

/// Checks the LCOV report `bazel coverage --combined_report=lcov` wrote for
/// `//tests/package_test/coverage/...` (its path is the one argument) against the fixture's
/// sources, generated and hand-written: each line marked `// covered` has
/// hits and each marked `// uncovered` has none, each line marked
/// `// branch taken` starts a block that ran and each marked
/// `// branch not taken` one that did not, no line a `// coverage:ignore-line` or an
/// `ignore-start`/`ignore-end` pair names is reported, a file marked
/// `// coverage:ignore-file` has no line or branch reported, and nothing else
/// is.
void main(List<String> args) {
  if (args.length != 1) {
    stderr.writeln('usage: check_report <lcov report>');
    exit(2);
  }
  final (lines: report, :branches) = _parse(
    File(args.single).readAsLinesSync(),
  );
  final runfiles = Runfiles.create();
  final sources = {
    for (final path in [
      '$_fixture/lib/shapes.dart',
      '$_fixture/units/lib/units.dart',
      // A test's own files, outside a package's `lib/`.
      '$_fixture/test/plain_test.dart',
      '$_fixture/test/runner_test.dart',
      '$_fixture/test/support.dart',
      // Generated: reported under its `bazel-out/<config>/bin/` path, which
      // `_parse` takes off.
      _generated,
    ])
      path: '_main/$path',
  };
  // Carried by the tests, and left without a line in the report: Bazel
  // lists every instrumented file, the lines it has apart.
  const ignoredFile = '$_fixture/excluded/lib/excluded.dart';
  final ignoredFileLines = File(runfiles.rlocation('_main/$ignoredFile'))
      .readAsLinesSync();
  final problems = <String>[];
  if (!ignoredFileLines.any((l) => l.contains('coverage:ignore-file'))) {
    problems.add('$ignoredFile does not mark itself coverage:ignore-file');
  }
  if (report[ignoredFile]?.isNotEmpty ?? false) {
    problems.add('$ignoredFile is ignored but has ${report[ignoredFile]}');
  }
  if (branches[ignoredFile]?.isNotEmpty ?? false) {
    problems.add(
      '$ignoredFile is ignored but has branches ${branches[ignoredFile]}',
    );
  }
  if (!_sameKeys(report.keys.where((k) => k != ignoredFile), sources.keys)) {
    problems.add(
      'the report covers ${report.keys.toList()..sort()}, '
      'not ${sources.keys.toList()..sort()}',
    );
  }
  for (final MapEntry(key: path, value: rlocation) in sources.entries) {
    final lines = File(runfiles.rlocation(rlocation)).readAsLinesSync();
    final hits = report[path] ?? const {};
    final taken = branches[path] ?? const {};
    final ignored = _ignoredLines(lines);
    if (path == '$_fixture/lib/shapes.dart') {
      for (final mark in const [
        'coverage:ignore',
        '// branch taken',
        '// branch not taken',
      ]) {
        if (!lines.any((l) => l.contains(mark))) {
          problems.add('$path has no line marked $mark to check');
        }
      }
    }
    for (final line in ignored) {
      if (hits.containsKey(line)) {
        problems.add('$path:$line is ignored but reported: ${lines[line - 1]}');
      }
      if (taken.containsKey(line)) {
        problems.add(
          '$path:$line is ignored but has a branch: ${lines[line - 1]}',
        );
      }
    }
    for (var i = 0; i < lines.length; i++) {
      final line = i + 1;
      final count = hits[line];
      if (lines[i].endsWith('// covered') && (count == null || count == 0)) {
        problems.add('$path:$line is not covered: ${lines[i].trim()}');
      }
      if (lines[i].endsWith('// uncovered') && count != 0) {
        final found = count ?? 'no entry';
        problems.add('$path:$line should be reported uncovered, has $found');
      }
      final branch = taken[line];
      if (lines[i].endsWith('// branch taken') &&
          (branch == null || branch == 0)) {
        final found = branch ?? 'no branch';
        problems.add('$path:$line should start a block that ran, has $found');
      }
      if (lines[i].endsWith('// branch not taken') && branch != 0) {
        final found = branch ?? 'no branch';
        problems.add(
          '$path:$line should start a block that never ran, has $found',
        );
      }
    }
  }
  if (problems.isNotEmpty) {
    stderr.writeln(problems.join('\n'));
    exit(1);
  }
  stdout.writeln('coverage report matches the fixture');
}

/// The lines a `coverage:ignore-line` or an `ignore-start`/`ignore-end` pair
/// names, the markers included.
Set<int> _ignoredLines(List<String> lines) {
  final ignored = <int>{};
  int? start;
  for (var i = 0; i < lines.length; i++) {
    final line = i + 1;
    if (lines[i].contains('coverage:ignore-line')) ignored.add(line);
    if (lines[i].contains('coverage:ignore-start')) start = line;
    if (start != null) ignored.add(line);
    if (lines[i].contains('coverage:ignore-end')) start = null;
  }
  return ignored;
}

const _fixture = 'tests/package_test/coverage';
const _generated = '$_fixture/generated/lib/generated.dart';

/// Hits by line, and branch hits by line, by source file; the generated
/// file's under its path without the output directory, which only it has.
({Map<String, Map<int, int>> lines, Map<String, Map<int, int>> branches})
_parse(List<String> lcov) {
  final lines = <String, Map<int, int>>{};
  final branches = <String, Map<int, int>>{};
  final outputDirectory = RegExp('^bazel-out/[^/]+/bin/');
  Map<int, int>? currentLines;
  Map<int, int>? currentBranches;
  for (final line in lcov) {
    if (line.startsWith('SF:')) {
      var path = line.substring(3);
      if (outputDirectory.hasMatch(path) != path.endsWith(_generated)) {
        throw StateError('$path is not under its expected directory');
      }
      path = path.replaceFirst(outputDirectory, '');
      currentLines = lines.putIfAbsent(path, () => {});
      currentBranches = branches.putIfAbsent(path, () => {});
    } else if (line.startsWith('DA:') && currentLines != null) {
      final [number, count, ...] = line.substring(3).split(',');
      currentLines[int.parse(number)] = int.parse(count);
    } else if (line.startsWith('BRDA:') && currentBranches != null) {
      // `BRDA:<line>,<block>,<branch>,<count>`; `-` for a block never
      // reached.
      final [number, _, _, count] = line.substring(5).split(',');
      final hits = count == '-' ? 0 : int.parse(count);
      final at = int.parse(number);
      currentBranches[at] = (currentBranches[at] ?? 0) + hits;
    } else if (line == 'end_of_record') {
      currentLines = null;
      currentBranches = null;
    }
  }
  return (lines: lines, branches: branches);
}

bool _sameKeys(Iterable<String> a, Iterable<String> b) =>
    a.toSet().length == b.toSet().length && a.toSet().containsAll(b);
