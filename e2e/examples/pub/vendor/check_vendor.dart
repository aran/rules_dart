// Run from the workspace root: `dart pub/vendor/check_vendor.dart`.
//
// Property: `bazel vendor` makes a pub package vendored as it would be
// fetched. A hosted or git package's source repository names its files in
// another repository by label and links none of them, so vendoring both
// repositories is enough: a build from the vendored directory, in a new output
// base, with that output base deleted, must build the packages from the
// vendored files.
import 'dart:io';

const _targets = ['//pub/lock:app', '//pub/git:git_packages_test'];

// The source repositories of the packages those targets build, one hosted and
// one git, and the repositories holding their files.
const _sourceRepos = [
  'rules_dart++pub+dart_pub__collection',
  'rules_dart++pub+dart_pub__git_root',
];
const _filesRepos = [
  'rules_dart++pub+dart_pub_files__collection',
  'rules_dart++pub+dart_pub_files__git_root',
];

void main() {
  final temp = Directory(
    Directory.systemTemp
        .createTempSync('pub_vendor_')
        .resolveSymbolicLinksSync(),
  );
  final vendor = '${temp.path}/vendor';
  final vendoring = '${temp.path}/output_base_vendoring';
  final building = '${temp.path}/output_base_building';
  // Repositories are made in the output base, not taken from the shared
  // contents cache, whose copies would outlive the vendoring output base.
  const common = ['--repo_contents_cache=', '--noshow_progress', '--curses=no'];

  bool run(String what, List<String> args) {
    final result = Process.runSync('bazel', args);
    if (result.exitCode == 0) return true;
    stdout.write(result.stdout);
    stderr.write(result.stderr);
    stderr.writeln('FAILED: $what');
    exitCode = 1;
    return false;
  }

  try {
    try {
      if (!run('bazel vendor', [
        '--output_base=$vendoring',
        'vendor',
        '--vendor_dir=$vendor',
        ...common,
        ..._targets,
      ])) {
        return;
      }
    } finally {
      Process.runSync('bazel', ['--output_base=$vendoring', 'shutdown']);
    }

    // A vendored source repository holds no link, which would name the
    // vendoring output base, and its files are vendored beside it.
    for (final repo in [..._sourceRepos, ..._filesRepos]) {
      if (!Directory('$vendor/$repo').existsSync()) {
        stderr.writeln('FAILED: $repo was not vendored');
        exitCode = 1;
      }
    }
    for (final repo in _sourceRepos) {
      final dir = Directory('$vendor/$repo');
      if (!dir.existsSync()) continue;
      for (final link in dir.listSync(followLinks: false).whereType<Link>()) {
        stderr.writeln('FAILED: ${link.path} names ${link.targetSync()}');
        exitCode = 1;
      }
    }

    Process.runSync('chmod', ['-R', 'u+w', vendoring]);
    Directory(vendoring).deleteSync(recursive: true);

    try {
      run('a build from the vendored directory', [
        '--output_base=$building',
        'test',
        '--vendor_dir=$vendor',
        '--test_output=errors',
        ...common,
        ..._targets,
      ]);
    } finally {
      Process.runSync('bazel', ['--output_base=$building', 'shutdown']);
    }
  } finally {
    Process.runSync('chmod', ['-R', 'u+w', temp.path]);
    temp.deleteSync(recursive: true);
  }
  if (exitCode == 0) stdout.writeln('OK: vendored pub packages build');
}
