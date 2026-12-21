import 'dart:convert';
import 'dart:io';

import 'package:runfiles/runfiles.dart';

/// Each web binary's output is its program as served: a directory holding the
/// entry file and every part a deferred import split off, under the names the
/// entry file loads them by, with nothing a page does not load. Run as a page
/// would, from that directory, each program loads its parts and prints what
/// they return.
///
/// Arguments: the rlocation paths of `run_js.cjs`, `run_wasm.mjs`, and the
/// Node runtime's files.
void main(List<String> args) {
  final r = Runfiles.create();
  final [runJs, runWasm, ...runtime] = [for (final a in args) r.rlocation(a)];
  final node = runtime.singleWhere(
    (f) => const {'node', 'node.exe'}.contains(_basename(f)),
  );

  checkJs(r, 'app_js', maps: true, node: node, runner: runJs);
  checkJs(r, 'app_js_lean', maps: false, node: node, runner: runJs);
  checkWasm(r, 'app_wasm', node: node, runner: runWasm);
  stdout.writeln('PASS');
}

const _package = 'web/deferred';

const _printed = [
  'before loading',
  'hello from a deferred library',
  'doubled: 2,4,6',
];

void checkJs(
  Runfiles r,
  String name, {
  required bool maps,
  required String node,
  required String runner,
}) {
  final dir = _served(r, name);
  final entry = '$name.js';
  final js = File('${dir.path}/$entry').readAsStringSync();
  final parts = {
    for (final m in RegExp(
      '"(${RegExp.escape(name)}\\.js_[0-9]+\\.part\\.js)"',
    ).allMatches(js))
      m[1]!,
  };
  // One part per deferred import here; dart2js may merge or split, but two
  // libraries that share nothing are two parts.
  _expect(parts.length >= 2, '$entry loads ${parts.length} parts: $parts');
  final scripts = {entry, ...parts};
  _expectFiles(dir, name, {
    ...scripts,
    if (maps)
      for (final s in scripts) '$s.map',
  });
  for (final script in scripts) {
    final text = File('${dir.path}/$script').readAsStringSync();
    _expect(
      text.contains('sourceMappingURL=$script.map') == maps,
      maps
          ? '$script does not point at $script.map'
          : '$script points at a map, with --no-source-maps',
    );
  }
  if (maps) _expectSourcesResolve(r, dir, name);
  _expectRuns(node, runner, '${dir.path}/$entry');
}

void checkWasm(
  Runfiles r,
  String name, {
  required String node,
  required String runner,
}) {
  final dir = _served(r, name);
  final modules = {
    for (final f in dir.listSync())
      if (RegExp('^${RegExp.escape(name)}_module[0-9]+\\.wasm\$')
          .hasMatch(_basename(f.path)))
        _basename(f.path),
  };
  _expect(modules.isNotEmpty, '$name has no deferred modules');
  final wasms = {'$name.wasm', ...modules};
  _expectFiles(dir, name, {
    '$name.mjs',
    '$name.support.js',
    ...wasms,
    for (final w in wasms) '$w.map',
  });
  _expectSourcesResolve(r, dir, name);
  _expectRuns(node, runner, '${dir.path}/$name.mjs');
}

Directory _served(Runfiles r, String name) {
  final dir = Directory(r.rlocation('_main/$_package/$name'));
  _expect(dir.existsSync(), '$name is not a directory');
  return dir;
}

void _expectFiles(Directory dir, String name, Set<String> expected) {
  final actual = {for (final f in dir.listSync()) _basename(f.path)};
  _expect(
    actual.length == expected.length && actual.containsAll(expected),
    '$name holds ${actual.toList()..sort()}, '
    'not ${expected.toList()..sort()}',
  );
}

/// Every source each map names resolves, relative to the map as a browser
/// resolves it, to the file it was compiled from. The maps are in
/// `<bin>/web/deferred/<name>/`; the compile read the sources from the copy
/// staged in `<bin>/web/deferred/<name>.proj/src/`, at their workspace paths.
void _expectSourcesResolve(Runfiles r, Directory dir, String name) {
  final resolved = <String>{};
  for (final f in dir.listSync()) {
    if (!f.path.endsWith('.map')) continue;
    final map = jsonDecode(File(f.path).readAsStringSync()) as Map;
    for (final source in (map['sources'] as List).cast<String>()) {
      if (source.startsWith('org-dartlang-sdk:')) continue;
      final path = _normalize('$_package/$name/$source');
      final staged = '$_package/$name.proj/src/';
      _expect(
        path.startsWith(staged),
        '${_basename(f.path)} names $source, which is not a staged source',
      );
      final runfile = '_main/${path.substring(staged.length)}';
      _expect(
        File(r.rlocation(runfile)).existsSync(),
        '${_basename(f.path)} names $source, which is not $runfile',
      );
      resolved.add(runfile);
    }
  }
  _expect(
    resolved.contains('_main/$_package/main.dart') &&
        resolved.contains('_main/$_package/sums.dart'),
    "$name's maps name only $resolved",
  );
}

void _expectRuns(String node, String runner, String entry) {
  final result = Process.runSync(node, [runner, entry]);
  _expect(
    result.exitCode == 0 &&
        const LineSplitter().convert(result.stdout as String).join('\n') ==
            _printed.join('\n'),
    'node $entry exited ${result.exitCode}, printing:\n${result.stdout}'
    '${result.stderr}',
  );
}

String _normalize(String path) {
  final out = <String>[];
  for (final s in path.split('/')) {
    if (s == '..') {
      out.removeLast();
    } else if (s.isNotEmpty && s != '.') {
      out.add(s);
    }
  }
  return out.join('/');
}

String _basename(String path) => path.split(RegExp(r'[/\\]')).last;

void _expect(bool ok, String what) {
  if (!ok) throw StateError(what);
}
