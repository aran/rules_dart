// Puts what `dart compile js|wasm` wrote into the directory a web binary
// serves its program from, leaving out what a page never loads and making each
// source map's sources relative to where the map is served.
//
// The compilers write a number of files that depends on the program: dart2js a
// `<name>.js_<n>.part.js` for each deferred part, dart2wasm (with
// `--enable-deferred-loading`) a `<name>_module<n>.wasm` for each deferred
// module, each with its map. The program loads them by name from beside its
// entry file, so they are all placed together, as written.
//
// dart2js also writes `<name>.js.deps`, the inputs it read by absolute path: a
// page never loads it, and it names the machine and sandbox that built it, so
// it is left out.
//
// dart2wasm writes each source's URI whole, and the compile names the
// execroot's sources `execroot:///<execroot-relative path>` (a `file:` URI
// would hold the sandbox's absolute path). A browser resolves a map's sources
// against the map's URL, so a source that resolves in the tree the map is
// served from has to be relative to the map: `../app_wasm.proj/src/main.dart`
// for a map in a directory beside the staged project,
// `../../../../external/pkg/lib/a.dart` for a package outside it. Other URIs
// (`org-dartlang-sdk:`, and dart2js's, which are relative already) are left as
// they are. dart2js's are relative to the directory it compiled into, which is
// beside this one, so they hold here too.
//
// Run as `dart web_outputs.dart <compiled> <out>` from the execroot: `<compiled>`
// is the directory the compiler wrote into, `<out>` the one the program is
// served from, both relative to the execroot.

import 'dart:convert';
import 'dart:io';

const _scheme = 'execroot:///';

/// [source] relative to the directory of [mapPath], if [source] is an
/// `execroot:///` URI; otherwise [source].
String relativizeSource(String source, String mapPath) {
  if (!source.startsWith(_scheme)) return source;
  final target = _segments(source.substring(_scheme.length));
  final from = _segments(mapPath)..removeLast();
  var common = 0;
  while (common < from.length &&
      common < target.length - 1 &&
      from[common] == target[common]) {
    common++;
  }
  return [
    for (var i = common; i < from.length; i++) '..',
    ...target.skip(common),
  ].join('/');
}

List<String> _segments(String path) =>
    path.split('/').where((s) => s.isNotEmpty && s != '.').toList();

/// [mapJson] with its `sources` made relative to [mapPath]'s directory.
String relativizeMap(String mapJson, String mapPath) {
  final map = jsonDecode(mapJson) as Map<String, Object?>;
  map['sources'] = [
    for (final s in map['sources']! as List)
      relativizeSource(s as String, mapPath),
  ];
  return jsonEncode(map);
}

/// Places the files under [compiled] at the same paths under [out], and
/// returns those paths, sorted.
List<String> placeOutputs(String compiled, String out) {
  final placed = <String>[];
  final root = Directory(compiled);
  for (final entity in root.listSync(recursive: true)) {
    if (entity is! File) continue;
    final relative = entity.path
        .substring(root.path.length)
        .replaceAll(r'\', '/')
        .replaceFirst(RegExp('^/+'), '');
    if (relative.endsWith('.deps')) continue;
    final target = File('$out/$relative')..parent.createSync(recursive: true);
    if (relative.endsWith('.map')) {
      target.writeAsStringSync(
        relativizeMap(entity.readAsStringSync(), target.path),
      );
    } else {
      entity.copySync(target.path);
    }
    placed.add(relative);
  }
  return placed..sort();
}

void main(List<String> args) {
  if (args.length != 2) {
    stderr.writeln('usage: web_outputs <compiled> <out>');
    exit(2);
  }
  placeOutputs(args[0], args[1]);
}
