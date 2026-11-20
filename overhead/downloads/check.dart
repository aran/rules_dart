// Refuses a repository rule's download whose digest does not pass through a
// guard that fails on an empty or malformed one.
//
//   bazel run @overhead//downloads:check -- \
//       --guard=@rules_dart//dart:digest.bzl%pinned_sha256 <file or directory>...
//
// `--guard` names a function by its `.bzl` file's label and its name, and may
// be given more than once. Each path is a `.bzl` file or a directory, whose
// `.bzl` files are read, relative to the checkout root. See download_sites.dart
// for what passes.
import 'dart:io';

import 'download_sites.dart';

void main(List<String> args) {
  final guards = <Guard>[];
  final paths = <String>[];
  for (final arg in args) {
    if (arg.startsWith('--guard=')) {
      try {
        guards.add(Guard.parse(arg.substring('--guard='.length)));
      } on FormatException catch (e) {
        _usage('${e.message}: ${e.source}');
      }
    } else if (arg.startsWith('-')) {
      _usage('Unknown option $arg.');
    } else {
      paths.add(arg);
    }
  }
  if (guards.isEmpty) _usage('Name the guard with --guard.');
  if (paths.isEmpty) _usage('Name the files or directories to check.');

  final root =
      Platform.environment['BUILD_WORKSPACE_DIRECTORY'] ??
      Directory.current.path;
  final problems = <String>[];
  for (final path in paths) {
    for (final file in _bzlFiles(root, path)) {
      final source = File('$root/$file').readAsStringSync();
      for (final site in findDownloadSites(file, source, guards)) {
        final problem = site.problem(guards);
        if (problem != null) problems.add('${site.where}: $problem');
      }
    }
  }
  problems.forEach(stderr.writeln);
  exit(problems.isEmpty ? 0 : 1);
}

/// The `.bzl` files [path] names, relative to [root]: itself, or those below
/// it, leaving out Bazel's convenience symlinks and hidden directories.
List<String> _bzlFiles(String root, String path) {
  final type = FileSystemEntity.typeSync('$root/$path', followLinks: false);
  if (type == FileSystemEntityType.file) return [path];
  if (type != FileSystemEntityType.directory) {
    _usage('$path is no file or directory under $root.');
  }
  final files = <String>[];
  void walk(String dir) {
    final entries = Directory('$root/$dir').listSync(followLinks: false)
      ..sort((a, b) => a.path.compareTo(b.path));
    for (final entry in entries) {
      final name = entry.uri.pathSegments.lastWhere((s) => s.isNotEmpty);
      final rel = dir.isEmpty || dir == '.' ? name : '$dir/$name';
      if (entry is Directory) {
        if (!name.startsWith('.') && !name.startsWith('bazel-')) walk(rel);
      } else if (entry is File && name.endsWith('.bzl')) {
        files.add(rel);
      }
    }
  }

  walk(path.endsWith('/') ? path.substring(0, path.length - 1) : path);
  return files;
}

Never _usage(String message) {
  stderr.writeln(message);
  stderr.writeln(
    'Usage: check --guard=<label of a .bzl>%<function> [--guard=...] '
    '<file or directory>...',
  );
  exit(2);
}
