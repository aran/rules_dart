import 'dart:convert';
import 'dart:io';

import 'package:runfiles/runfiles.dart';

/// A web program of another module runs from the directory it outputs, its
/// deferred part included, and every source its maps name resolves, relative
/// to the map, to that module's file.
///
/// Arguments: the rlocation paths of the two programs' directories, of
/// `run_js.cjs` and `run_wasm.mjs`, and of the Node runtime's files.
void main(List<String> args) {
  final r = Runfiles.create();
  final [js, wasm, runJs, runWasm, ...runtime] = args;
  final node = runtime
      .map(r.rlocation)
      .singleWhere(
        (f) =>
            const {'node', 'node.exe'}.contains(f.split(RegExp(r'[/\\]')).last),
      );
  for (final (program, runner, entry) in [
    (js, runJs, 'app_js.js'),
    (wasm, runWasm, 'app_wasm.mjs'),
  ]) {
    _expectSourcesResolve(r, program);
    final result = Process.runSync(node, [
      r.rlocation(runner),
      '${r.rlocation(program)}/$entry',
    ]);
    final printed = const LineSplitter().convert(result.stdout as String);
    if (result.exitCode != 0 ||
        printed.join('\n') != 'before loading\nhello from another module') {
      throw StateError(
        '$program exited ${result.exitCode}, printing:\n${result.stdout}'
        '${result.stderr}',
      );
    }
  }
  stdout.writeln('PASS');
}

/// The compile read the sources of `<repo>/<name>` from the copy staged in
/// `<repo>/<name>.proj/<repo>/`, at their paths in the repository.
void _expectSourcesResolve(Runfiles r, String program) {
  final repo = program.split('/').first;
  final resolved = <String>{};
  for (final f in Directory(r.rlocation(program)).listSync()) {
    if (!f.path.endsWith('.map')) continue;
    final map = jsonDecode(File(f.path).readAsStringSync()) as Map;
    for (final source in (map['sources'] as List).cast<String>()) {
      if (source.startsWith('org-dartlang-sdk:')) continue;
      final path = Uri.parse('$program/').resolve(source).path;
      final staged = '$program.proj/';
      if (!path.startsWith('$staged$repo/') ||
          !File(r.rlocation(path.substring(staged.length))).existsSync()) {
        throw StateError('$program names $source, which is no source of $repo');
      }
      resolved.add(path.substring(staged.length + repo.length + 1));
    }
  }
  const sources = {'main.dart', 'lib/greeting.dart'};
  if (!resolved.containsAll(sources)) {
    throw StateError("$program's maps name only $resolved");
  }
}
