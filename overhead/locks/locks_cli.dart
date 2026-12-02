// Checks, or rewrites, the MODULE.bazel.lock of every Bazel workspace in the
// repository it runs in. `check.dart` and `refresh.dart` are the two entry
// points; each calls [runLocks].
//
//   bazel run @overhead//locks:check                      check every workspace
//   bazel run @overhead//locks:check -- e2e/smoke         check some
//   bazel run --lockfile_mode=off @overhead//locks:refresh
//                                                         rewrite every lock
//   bazel run --lockfile_mode=off @overhead//locks:refresh -- e2e/smoke
//                                                         rewrite some
//
// A refresh builds the tool with `--lockfile_mode=off`, which neither reads
// nor writes the root lock, so a stale root lock cannot stop the tool. The
// tool then rewrites the root lock itself. A check needs no flag.
//
// A check runs `bazel mod deps` and `bazel build --nobuild //...` with
// `--lockfile_mode=error`; a refresh runs `bazel mod tidy` and then the same
// two with `--lockfile_mode=update`. Bazel reads the rc files it always reads,
// but one the repository does not track (a `.bazelrc.user`, `~/.bazelrc`) must
// not set `--override_module` or `--registry`: the lock would hold only on
// this machine, so the workspace fails before any step runs.
//
// A workspace that fails on purpose holds a `lock_expected_failure.txt`
// listing what its failure prints; a step that fails printing all of it
// passes, and so does any step after it. The rest of such a workspace's lock
// is still checked and written; a refresh writes it from nothing, since a
// failing extension would otherwise keep its stale entry.
import 'dart:io';

import 'lock_workspaces.dart';

final _repo =
    Platform.environment['BUILD_WORKSPACE_DIRECTORY'] ?? Directory.current.path;

/// Checks, or with [refresh] rewrites, the locks of the workspaces [named], or
/// of every workspace when none is.
Future<void> runLocks({
  required bool refresh,
  required List<String> named,
}) async {
  final listing = await Process.run('git', [
    'ls-files',
    '-z',
  ], workingDirectory: _repo);
  if (listing.exitCode != 0) {
    stderr.writeln('locks: git ls-files failed: ${listing.stderr}');
    exit(2);
  }
  _tracked = (listing.stdout as String)
      .split('\x00')
      .where((p) => p.isNotEmpty)
      .toSet();
  final rootModule = File('$_repo/MODULE.bazel');
  final workspaces = findWorkspaces(
    _tracked,
    rootOverrides: rootModule.existsSync()
        ? localPathOverrides(rootModule.readAsStringSync())
        : const {},
  );

  final unknown = named.where((w) => !workspaces.contains(w)).toList();
  if (unknown.isNotEmpty || named.any((w) => w.startsWith('-'))) {
    stderr.writeln('locks: not a workspace: ${unknown.join(', ')}');
    stderr.writeln('usage: ${refresh ? 'refresh' : 'check'} [<workspace>...]');
    stderr.writeln('workspaces:\n  ${workspaces.join('\n  ')}');
    exit(2);
  }
  final targets = named.isEmpty ? workspaces : named;
  final steps = refresh ? refreshSteps : checkSteps;

  final failed = <String>[];
  for (final workspace in targets) {
    if (!await _run(workspace, steps)) failed.add(workspace);
  }

  final verb = refresh ? 'refreshed' : 'checked';
  if (failed.isEmpty) {
    stdout.writeln('locks: ${targets.length} workspace(s) $verb');
    return;
  }
  stderr.writeln('\nlocks: ${failed.length} of ${targets.length} failed:');
  for (final workspace in failed) {
    stderr.writeln('  $workspace');
  }
  if (!refresh) {
    stderr.writeln(
      '\nWhere Bazel says a lock is out of date, rewrite it with '
      '`bazel run --lockfile_mode=off @overhead//locks:refresh -- '
      '<workspace>`.',
    );
  }
  exit(1);
}

/// Runs [steps] in [workspace]; prints each outcome and returns whether all
/// passed.
Future<bool> _run(String workspace, List<LockStep> steps) async {
  final dir = workspace == '.' ? _repo : '$_repo/$workspace';
  final marker = File('$dir/$expectedFailureFile');
  final expected = marker.existsSync()
      ? expectedFailureTexts(marker.readAsStringSync())
      : null;
  if (expected != null && expected.isEmpty) {
    stderr.writeln(
      'FAILED $workspace: $expectedFailureFile lists no text its failure '
      'prints',
    );
    return false;
  }
  // An extension that fails keeps whatever entry the lock had for it, stale
  // or not, so a workspace that fails on purpose is rewritten from nothing.
  final lock = File('$dir/MODULE.bazel.lock');
  try {
    if (!await _readsNoUntrackedModuleOption(workspace, dir)) return false;
    if (expected != null && steps == refreshSteps && lock.existsSync()) {
      lock.deleteSync();
    }
    return await _runSteps(workspace, dir, steps, expected) &&
        await _holdsNoHostPath(workspace, lock);
  } finally {
    // Each workspace starts its own Bazel server; walking every workspace of
    // a repository would otherwise leave dozens of idle servers holding memory.
    await Process.run('bazel', ['shutdown'], workingDirectory: dir);
  }
}

Future<bool> _runSteps(
  String workspace,
  String dir,
  List<LockStep> steps,
  List<String>? expected,
) async {
  var afterExpectedFailure = false;
  for (final step in steps) {
    final watch = Stopwatch()..start();
    final result = await Process.run(
      'bazel',
      bazelArgs(step),
      workingDirectory: dir,
    );
    final seconds = (watch.elapsedMilliseconds / 1000).toStringAsFixed(1);
    final output = '${result.stdout}\n${result.stderr}';
    if (stepPasses(
      result.exitCode,
      output,
      expected,
      afterExpectedFailure: afterExpectedFailure,
    )) {
      final how = result.exitCode == 0 ? '' : ', failed as expected';
      stdout.writeln('ok     $workspace: ${step.label} (${seconds}s$how)');
      afterExpectedFailure |= failedAsExpected(
        result.exitCode,
        output,
        expected,
      );
      continue;
    }
    stderr.writeln(
      'FAILED $workspace: ${step.label} exited ${result.exitCode}'
      '${expected == null ? '' : ' without printing what $expectedFailureFile expects'}',
    );
    final pin = unfetchablePin(output);
    stderr.writeln(pin == null ? failureReport(output) : '    $pin');
    return false;
  }
  return true;
}

/// Whether no rc file that Bazel reads in [dir] and the repository does not
/// track changes the module graph. Prints each option that does.
Future<bool> _readsNoUntrackedModuleOption(String workspace, String dir) async {
  final info = await Process.run('bazel', [
    'info',
    '--announce_rc',
    '--lockfile_mode=off',
    'release',
  ], workingDirectory: dir);
  final output = '${info.stdout}\n${info.stderr}';
  if (info.exitCode != 0) {
    stderr.writeln('FAILED $workspace: bazel info exited ${info.exitCode}');
    stderr.writeln(failureReport(output));
    return false;
  }
  final found = untrackedModuleOptions(output, _isTracked);
  if (found.isEmpty) return true;
  stderr.writeln(
    'FAILED $workspace: an rc file the repository does not track changes the '
    'module graph, so the lock would hold only on this machine (a module '
    'overridden to a directory gets no registry checksum). Move these aside '
    'while checking or refreshing locks:',
  );
  for (final option in found) {
    stderr.writeln('    ${option.file}: ${option.option}');
  }
  return false;
}

/// Whether [file], an absolute path Bazel named, is a file git tracks in the
/// repository.
bool _isTracked(String file) {
  final path = file.replaceAll(r'\', '/');
  for (final repo in {_repo, Directory(_repo).resolveSymbolicLinksSync()}) {
    final root = repo.replaceAll(r'\', '/');
    if (path.startsWith('$root/') &&
        _tracked.contains(path.substring(root.length + 1))) {
      return true;
    }
  }
  return false;
}

late final Set<String> _tracked;

/// Whether [lock] holds no path of this machine: the checkout, Bazel's output
/// root or the home directory. Prints each line that does.
Future<bool> _holdsNoHostPath(String workspace, File lock) async {
  if (!lock.existsSync()) return true;
  final info = await Process.run('bazel', [
    'info',
    '--lockfile_mode=off',
    'output_base',
  ], workingDirectory: lock.parent.path);
  if (info.exitCode != 0) {
    stderr.writeln(
      'FAILED $workspace: bazel info output_base exited ${info.exitCode}',
    );
    stderr.writeln(failureReport('${info.stdout}\n${info.stderr}'));
    return false;
  }
  final home =
      Platform.environment['HOME'] ?? Platform.environment['USERPROFILE'];
  final checkout = Directory(_repo);
  final roots = [
    ('the checkout', checkout.path),
    ('the checkout', checkout.resolveSymbolicLinksSync()),
    ("Bazel's output root", File((info.stdout as String).trim()).parent.path),
    if (home != null) ('the home directory', home),
  ];
  final found = hostPaths(lock.readAsStringSync(), roots);
  if (found.isEmpty) return true;
  final name = workspace == '.'
      ? 'MODULE.bazel.lock'
      : '$workspace/MODULE.bazel.lock';
  stderr.writeln(
    'FAILED $workspace: the lock holds paths of this machine, so it holds '
    'only here; a repository attribute must name a file by a label, not a '
    'path:',
  );
  for (final at in found) {
    stderr.writeln('    $name:${at.line}: ${at.path} (under ${at.root})');
  }
  return false;
}
