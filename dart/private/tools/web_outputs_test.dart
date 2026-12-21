import 'dart:io';

import 'package:test/test.dart';

import 'web_outputs.dart';

void main() {
  const map = 'bazel-out/k8-fastbuild/bin/app.wasm.map';

  test('a source under the map is relative to its directory', () {
    expect(
      relativizeSource(
        'execroot:///bazel-out/k8-fastbuild/bin/app.proj/src/main.dart',
        map,
      ),
      'app.proj/src/main.dart',
    );
  });

  test('a source outside the map climbs out of its directory', () {
    expect(
      relativizeSource('execroot:///external/pkg+/lib/a.dart', map),
      '../../../external/pkg+/lib/a.dart',
    );
    expect(
      relativizeSource('execroot:///greet/lib/g.dart', map),
      '../../../greet/lib/g.dart',
    );
  });

  test(
    'a source beside the map in another configuration shares only the root',
    () {
      expect(
        relativizeSource('execroot:///bazel-out/other/bin/x/y.dart', map),
        '../../other/bin/x/y.dart',
      );
    },
  );

  test('other URIs are left as they are', () {
    expect(
      relativizeSource('org-dartlang-sdk:///lib/core/print.dart', map),
      'org-dartlang-sdk:///lib/core/print.dart',
    );
  });

  test('the rest of the map is kept', () {
    final out = relativizeMap(
      '{"version":3,"sources":["execroot:///bazel-out/k8-fastbuild/bin/m.dart"],"mappings":"AAAA"}',
      map,
    );
    expect(out, '{"version":3,"sources":["m.dart"],"mappings":"AAAA"}');
  });

  group('placeOutputs', () {
    late Directory tmp;
    late String compiled;
    late String out;

    setUp(() {
      tmp = Directory.systemTemp.createTempSync('web_outputs_test');
      // Forward slashes, as Bazel passes the paths, on Windows too.
      final base = tmp.path.replaceAll(r'\', '/');
      compiled = '$base/bin/app.compiled';
      out = '$base/bin/app';
      Directory(compiled).createSync(recursive: true);
      Directory(out).createSync(recursive: true);
    });

    tearDown(() => tmp.deleteSync(recursive: true));

    void write(String name, String content) =>
        File('$compiled/$name').writeAsStringSync(content);

    test('every part is placed beside the entry file, as named', () {
      write('app.js', 'main');
      write('app.js_1.part.js', 'one');
      write('app.js_2.part.js', 'two');
      write('app.js_10.part.js', 'ten');
      expect(placeOutputs(compiled, out), [
        'app.js',
        'app.js_1.part.js',
        'app.js_10.part.js',
        'app.js_2.part.js',
      ]);
      expect(File('$out/app.js_10.part.js').readAsStringSync(), 'ten');
    });

    test("dart2js's list of the inputs it read is left out", () {
      write('app.js', 'main');
      write('app.js.deps', 'file:///Users/someone/sandbox/main.dart');
      expect(placeOutputs(compiled, out), ['app.js']);
      expect(File('$out/app.js.deps').existsSync(), isFalse);
    });

    test('a map names its sources relative to where it is placed', () {
      // The execroot is tmp: a source beside the served directory climbs one
      // level out of it.
      final root = tmp.path
          .replaceAll(r'\', '/')
          .replaceFirst(RegExp('^/'), '');
      write('app_module1.wasm', 'module');
      write(
        'app_module1.wasm.map',
        '{"sources":["execroot:///$root/bin/app.proj/src/main.dart",'
            '"org-dartlang-sdk:///lib/core/print.dart"]}',
      );
      placeOutputs(compiled, out);
      expect(
        File('$out/app_module1.wasm.map').readAsStringSync(),
        '{"sources":["../app.proj/src/main.dart",'
        '"org-dartlang-sdk:///lib/core/print.dart"]}',
      );
    });

    test("dart2js's relative sources are kept as written", () {
      write('app.js.map', '{"sources":["../app.proj/src/main.dart"]}');
      placeOutputs(compiled, out);
      expect(
        File('$out/app.js.map').readAsStringSync(),
        '{"sources":["../app.proj/src/main.dart"]}',
      );
    });

    test('a file in a subdirectory keeps its place', () {
      Directory('$compiled/assets').createSync();
      write('assets/a.bin', 'a');
      expect(placeOutputs(compiled, out), ['assets/a.bin']);
      expect(File('$out/assets/a.bin').readAsStringSync(), 'a');
    });
  });
}
