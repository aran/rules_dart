// The summary analyzer on projects laid out as `dart_info()` and the
// `dart_analyze` aspect stage them: what it reports, where it refuses, and
// which edits leave a summary's bytes unchanged.
//
// Arguments: the runfiles paths of the summary analyzer and of the SDK's
// summary.
import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as p;
import 'package:runfiles/runfiles.dart';
import 'package:test/test.dart';

late String tool;
late String sdkSummary;
late Directory scratch;

/// A staged project: `src/<package>/...` files, one package config naming
/// [packages] (each rooted at `src/<name>`), and an options file.
Directory project(
  String name,
  Map<String, String> files, {
  List<String> packages = const [],
  String options = '',
}) {
  final dir = Directory(p.join(scratch.path, name))..createSync();
  for (final MapEntry(:key, :value) in files.entries) {
    File(p.join(dir.path, 'src', key))
      ..createSync(recursive: true)
      ..writeAsStringSync(value);
  }
  for (final package in packages) {
    File(p.join(dir.path, 'src', package, 'pubspec.yaml'))
      ..createSync(recursive: true)
      ..writeAsStringSync('name: $package\nenvironment:\n  sdk: ^3.13.0\n');
  }
  File(p.join(dir.path, '.dart_tool', 'package_config.json'))
    ..createSync(recursive: true)
    ..writeAsStringSync(
      '{"configVersion": 2, "packages": [${[for (final package in packages) '{"name": "$package", "rootUri": "../src/$package", '
            '"packageUri": "lib/", "languageVersion": "3.13"}'].join(', ')}]}',
    );
  File(p.join(dir.path, 'analysis_options.yaml')).writeAsStringSync(options);
  File(p.join(dir.path, 'fetched_packages.txt')).writeAsStringSync('');
  return dir;
}

Future<ProcessResult> runTool(List<String> args) {
  // Through a params file, as Bazel passes them.
  final params = File(p.join(scratch.path, 'params-${args.hashCode}'))
    ..writeAsStringSync(args.map((a) => '$a\n').join());
  return Process.run(tool, ['@${params.path}']);
}

/// Summarizes every file under [dir]'s `src/`; returns the summary.
Future<String> summarize(
  Directory dir, {
  List<String> summaries = const [],
}) async {
  final out = '${dir.path}.sum';
  final result = await runTool([
    'summarize',
    '--project',
    dir.path,
    '--options',
    p.join(dir.path, 'analysis_options.yaml'),
    '--sdk-summary',
    sdkSummary,
    for (final s in summaries) ...['--summary', s],
    '--file',
    p.join(dir.path, 'src'),
    '--out',
    out,
  ]);
  expect(result.exitCode, 0, reason: '${result.stdout}${result.stderr}');
  return out;
}

/// Analyzes [dir] against [summaries].
Future<({int exitCode, String output, bool stamped})> analyze(
  Directory dir,
  List<String> summaries,
) async {
  final stamp = '${dir.path}.stamp';
  final result = await runTool([
    'analyze',
    '--project',
    dir.path,
    '--sdk-summary',
    sdkSummary,
    for (final s in summaries) ...['--summary', s],
    '--stamp',
    stamp,
    '--fatal-infos',
  ]);
  return (
    exitCode: result.exitCode,
    output: '${result.stdout}${result.stderr}',
    stamped: File(stamp).existsSync(),
  );
}

/// Analyzes [files] of [dir] against [summaries], writing `--json`.
Future<({int exitCode, String output, Object? json})> analyzeJson(
  Directory dir,
  List<String> summaries,
  List<String> files, {
  List<String> flags = const [],
}) async {
  final report = File('${dir.path}.json');
  final result = await runTool([
    'analyze',
    '--project',
    dir.path,
    '--sdk-summary',
    sdkSummary,
    for (final s in summaries) ...['--summary', s],
    '--json',
    report.path,
    ...flags,
    '--',
    for (final f in files) p.join(dir.path, f),
  ]);
  return (
    exitCode: result.exitCode,
    output: '${result.stdout}${result.stderr}',
    json: report.existsSync() ? jsonDecode(report.readAsStringSync()) : null,
  );
}

const flag = '--@rules_dart//dart:analysis_summaries=false';

const depLibrary = '''
base class Base {}

final class Fin {}

sealed class Shape {}

class Holder {
  int? value;
  int body() {
    return 1;
  }
}

/// Documented.
class Thing {}
''';

void main(List<String> args) {
  final runfiles = Runfiles.create();
  tool = runfiles.rlocation(args[0]);
  sdkSummary = runfiles.rlocation(args[1]);

  setUp(() => scratch = Directory.systemTemp.createTempSync('summaries'));
  tearDown(() => scratch.deleteSync(recursive: true));

  Future<String> dep() => summarize(
    project('dep', {'dep/lib/dep.dart': depLibrary}, packages: ['dep']),
  );

  test('analyzes clean code against a summary and stamps it', () async {
    final summary = await dep();
    final app = project(
      'app',
      {
        'app/lib/app.dart': '''
import 'package:dep/dep.dart';

base class Ok extends Base {}

final class AlsoOk extends Base {}

int use(Holder h) => h.body() + (h.value ?? 0);
''',
      },
      packages: ['app'],
    );
    final result = await analyze(app, [summary]);
    expect(result.exitCode, 0, reason: result.output);
    expect(result.stamped, isTrue);
    expect(result.output, isEmpty);
  });

  test('reports diagnostics by workspace path', () async {
    final summary = await dep();
    final app = project(
      'app',
      {
        'app/lib/app.dart': '''
import 'package:dep/dep.dart';

int use(Holder h) => h.missing;
''',
      },
      packages: ['app'],
    );
    final result = await analyze(app, [summary]);
    expect(result.exitCode, 3);
    expect(result.stamped, isFalse);
    expect(
      result.output,
      contains(
        "error - ${p.join('app', 'lib', 'app.dart')}:3:24 - "
        "The getter 'missing' isn't "
        "defined for the type 'Holder'.",
      ),
    );
  });

  test('reports neither a doc import it cannot resolve nor the references '
      'it might supply, and everything else', () async {
    Directory app(String name, {String other = ''}) => project(
      name,
      {
        'app/lib/app.dart':
            "/// @docImport 'package:absent/absent.dart';\nlibrary;\n\n"
            "part 'part.dart';\n\n/// See [Absent].\nclass A {}\n",
        'app/lib/part.dart':
            "part of 'app.dart';\n\n/// See [Absent].\nclass B {}\n",
        if (other.isNotEmpty) 'app/lib/other.dart': other,
      },
      packages: ['app'],
      options: 'linter:\n  rules:\n    - comment_references\n',
    );
    final clean = await analyze(app('clean'), []);
    expect(clean.exitCode, 0, reason: clean.output);
    expect(clean.stamped, isTrue);

    final rest = await analyze(
      app('rest', other: '/// See [Absent].\nclass C {}\n'),
      [],
    );
    expect(rest.exitCode, 1);
    expect(rest.output, contains(p.join('app', 'lib', 'other.dart')));
    expect(rest.output, isNot(contains('app.dart:')));
    expect(rest.output, contains('1 issue found.'));
  });

  test('reports a doc import of what it can see, and only the references an '
      'unresolved one could not supply', () async {
    final missing = project(
      'missing',
      {
        'app/lib/app.dart':
            "/// @docImport 'package:app/misspelt.dart';\n"
            "/// @docImport 'dart:ui';\nlibrary;\n",
      },
      packages: ['app'],
    );
    File(p.join(missing.path, 'fetched_packages.txt'))
        .writeAsStringSync('app\n');
    final reported = await analyze(missing, []);
    expect(reported.exitCode, isNonZero);
    expect(
      'uri_does_not_exist_in_doc_import'.allMatches(reported.output),
      hasLength(1),
    );
    expect(reported.output, isNot(contains('dart:ui')));

    final narrowed = await analyze(
      project(
        'narrowed',
        {
          'app/lib/app.dart':
              "/// @docImport 'package:absent/a.dart' show Shown;\n"
              "/// @docImport 'package:absent/b.dart' as b;\nlibrary;\n\n"
              '/// See [Shown], [b.Prefixed], [Unrelated] and [Prefixed].\n'
              'class A {}\n',
        },
        packages: ['app'],
        options: 'linter:\n  rules:\n    - comment_references\n',
      ),
      [],
    );
    expect(narrowed.output, contains('2 issues found.'));
  });

  test('fails on an unresolved doc import when the fetched packages are not '
      'listed', () async {
    final dir = project(
      'unlisted',
      {
        'app/lib/app.dart':
            "/// @docImport 'package:app/misspelt.dart';\nlibrary;\n",
      },
      packages: ['app'],
    );
    File(p.join(dir.path, 'fetched_packages.txt')).deleteSync();
    final result = await analyze(dir, []);
    expect(result.exitCode, isNonZero);
    expect(result.stamped, isFalse);
    expect(result.output, contains('fetched_packages.txt'));
  });

  for (final (form, library, partOf) in const [
    ('its name', 'library app.main;', 'part of app.main;'),
    ('a package URI', 'library;', "part of 'package:app/app.dart';"),
  ]) {
    test('an unresolved doc import covers a part that gives its library by '
        '$form', () async {
      final result = await analyze(
        project(
          'named_${form.hashCode}',
          {
            'app/lib/app.dart':
                "/// @docImport 'package:absent/absent.dart';\n$library\n\n"
                "part 'part.dart';\n",
            'app/lib/part.dart':
                '$partOf\n\n/// See [Absent] and [_Private].\nclass B {}\n',
          },
          packages: ['app'],
          options: 'linter:\n  rules:\n    - comment_references\n',
        ),
        [],
      );
      // Only `_Private`, which no import can bring in.
      expect('comment_references'.allMatches(result.output), hasLength(1));
      expect(result.output, contains('part.dart:3:23'));
    });
  }

  test('a doc import that could supply anything supplies no private name, and '
      'one that does not exist supplies nothing', () async {
    const comments = 'linter:\n  rules:\n    - comment_references\n';
    final private = await analyze(
      project(
        'private',
        {
          'app/lib/app.dart':
              "/// @docImport 'package:absent/a.dart';\n"
              "/// @docImport 'package:absent/b.dart' as b;\nlibrary;\n\n"
              '/// See [Public], [_private] and [_Private.member].\n'
              'class A {}\n',
        },
        packages: ['app'],
        options: comments,
      ),
      [],
    );
    expect(private.output, contains('2 issues found.'));

    // The doc import is reported, so nothing is left to explain [Absent].
    final missing = project(
      'in_view',
      {
        'app/lib/app.dart':
            "/// @docImport 'package:app/misspelt.dart';\nlibrary;\n\n"
            '/// See [Absent].\nclass A {}\n',
      },
      packages: ['app'],
      options: comments,
    );
    File(p.join(missing.path, 'fetched_packages.txt'))
        .writeAsStringSync('app\n');
    final reported = await analyze(missing, []);
    expect(reported.output, contains('2 issues found.'));
  });

  test('refuses a subtype of a dependency\'s base class the analyzer lets '
      'through', () async {
    final summary = await dep();
    final app = project(
      'app',
      {
        'app/lib/app.dart': '''
import 'package:dep/dep.dart';

class Sub extends Base {}
''',
      },
      packages: ['app'],
    );
    final result = await analyze(app, [summary]);
    expect(result.exitCode, isNot(0));
    expect(result.stamped, isFalse);
    expect(
      result.output,
      allOf(
        contains('${p.join('app', 'lib', 'app.dart')}:3:7'),
        contains(
          "The type 'Sub' must be 'base', 'final' or 'sealed' because the "
          "supertype 'Base' is 'base'. - "
          'subtype_of_base_or_final_is_not_base_final_or_sealed',
        ),
        contains(flag),
      ),
    );
  });

  test('refuses where the analyzer crashes, naming the file, and reports '
      'the other libraries', () async {
    final summary = await dep();
    final app = project(
      'app',
      {
        'app/lib/app.dart': '''
import 'package:dep/dep.dart';

int use(Holder h) {
  if (h.value != null) return h.value + 1;
  return 0;
}
''',
        'app/lib/later.dart': '''
int later() {
  var unused = 1;
  return 2;
}
''',
      },
      packages: ['app'],
    );
    final result = await analyze(app, [summary]);
    expect(result.exitCode, isNot(0));
    expect(result.stamped, isFalse);
    expect(
      result.output,
      allOf(
        contains('crashed'),
        contains(p.join('app', 'lib', 'app.dart')),
        contains(
          '${p.join('app', 'lib', 'later.dart')}:2:7 - The value of the '
          "local variable 'unused' isn't used.",
        ),
        contains(flag),
      ),
    );
  });

  test('explains the crash on a dependency\'s property that is not '
      'promoted', () async {
    final summary = await dep();
    final app = project(
      'app',
      {
        'app/lib/app.dart': '''
import 'package:dep/dep.dart';

int use(Holder h) => h.value != null ? h.value + 1 : 0;
''',
      },
      packages: ['app'],
    );
    final result = await analyze(app, [summary]);
    expect(result.exitCode, isNot(0));
    expect(result.stamped, isFalse);
    expect(
      result.output,
      allOf(
        contains(
          '${p.join('app', 'lib', 'app.dart')}: the analyzer crashed '
          'explaining why a property of a dependency was not promoted',
        ),
        isNot(contains('_WhyNotPromotedVisitor')),
        contains(flag),
      ),
    );
  });

  test('refuses a package split across targets under '
      'prefer_relative_imports', () async {
    final impl = await summarize(
      project(
        'impl',
        {'sp/lib/impl.dart': 'int one() => 1;\n'},
        packages: ['sp'],
      ),
    );
    const options = 'linter:\n  rules:\n    - prefer_relative_imports\n';
    final user = project(
      'user',
      {
        'sp/lib/user.dart': '''
import 'package:sp/impl.dart';

int two() => one() + 1;
''',
      },
      packages: ['sp'],
      options: options,
    );
    final result = await analyze(user, [impl]);
    expect(result.exitCode, isNot(0));
    expect(
      result.output,
      allOf(
        contains('prefer_relative_imports'),
        contains('${p.join('sp', 'lib', 'user.dart')}:1:1'),
      ),
    );
  });

  test('refuses analyzer plugins', () async {
    final app = project(
      'app',
      {'app/lib/app.dart': 'int a = 1;\n'},
      packages: ['app'],
      options: 'analyzer:\n  plugins:\n    - some_plugin\n',
    );
    final result = await analyze(app, []);
    expect(result.exitCode, isNot(0));
    expect(result.output, allOf(contains('some_plugin'), contains(flag)));
  });

  test(
    'analyzes without the plugins the options enable under --no-plugins',
    () async {
      final app = project(
        'app',
        {'app/lib/app.dart': 'int a = 1;\n'},
        packages: ['app'],
        options: 'plugins:\n  some_plugin: ^1.0.0\n',
      );
      final files = ['analysis_options.yaml', 'src/app/lib/app.dart'];
      final refused = await analyzeJson(app, [], files);
      expect(refused.exitCode, 4, reason: refused.output);
      expect(refused.output, contains('some_plugin'));
      expect(refused.json, isNull);
      final result = await analyzeJson(app, [], files, flags: ['--no-plugins']);
      expect(result.exitCode, 0, reason: result.output);
      expect(result.json, {'version': 1, 'diagnostics': <Object>[]});
    },
  );

  test('writes the diagnostics of only the files after -- as JSON', () async {
    final summary = await dep();
    final app = project(
      'app',
      {
        'app/lib/app.dart': '''
import 'package:dep/dep.dart';

int use(Holder h) => h.missing;
''',
        'app/lib/other.dart': "int other() => 'not an int';\n",
      },
      packages: ['app'],
    );
    final result = await analyzeJson(app, [summary], ['src/app/lib/app.dart']);
    expect(result.exitCode, 3, reason: result.output);
    final file = p.join(app.path, 'src', 'app', 'lib', 'app.dart');
    expect(result.json, {
      'version': 1,
      'diagnostics': [
        {
          'code': 'undefined_getter',
          'severity': 'ERROR',
          'type': 'COMPILE_TIME_ERROR',
          'location': {
            'file': file,
            'range': {
              'start': {'offset': 55, 'line': 3, 'column': 24},
              'end': {'offset': 62, 'line': 3, 'column': 31},
            },
          },
          'problemMessage':
              "The getter 'missing' isn't defined for the type 'Holder'.",
          'correctionMessage':
              "Try importing the library that defines 'missing', correcting "
              "the name to the name of an existing getter, or defining a "
              "getter or field named 'missing'.",
        },
      ],
    });
  });

  test('analyzes a file after -- that the options exclude', () async {
    final app = project(
      'app',
      {'app/lib/app.g.dart': "int a = 'not an int';\n"},
      packages: ['app'],
      options: 'analyzer:\n  exclude:\n    - "**/*.g.dart"\n',
    );
    final result = await analyzeJson(app, [], ['src/app/lib/app.g.dart']);
    expect(result.exitCode, 3, reason: result.output);
    expect((result.json! as Map)['diagnostics'], [
      containsPair('code', 'invalid_assignment'),
    ]);
  });

  for (final (what, file) in [
    ('a missing file', 'src/app/lib/gone.dart'),
    ('a directory', 'src/app/lib'),
    ('a file it does not read', 'src/app/README.md'),
    ('a file outside the project', '../elsewhere.dart'),
  ]) {
    test('fails on $what after --', () async {
      File(p.join(scratch.path, 'elsewhere.dart')).writeAsStringSync('');
      final app = project(
        'app',
        {'app/lib/app.dart': 'int a = 1;\n', 'app/README.md': 'app\n'},
        packages: ['app'],
      );
      final result = await analyzeJson(app, [], ['src/app/lib/app.dart', file]);
      expect(result.exitCode, 64, reason: result.output);
      expect(result.output, contains(p.normalize(p.join(app.path, file))));
      expect(result.json, isNull);
    });
  }

  test('leaves out a file whose library a summary holds', () async {
    final summary = await dep();
    final app = project(
      'app',
      {
        'dep/lib/dep.dart': depLibrary,
        'app/bin/main.dart': """
import 'package:dep/dep.dart';

void main() => print(Thing());
""",
      },
      packages: ['app', 'dep'],
    );
    final stamped = await analyze(app, [summary]);
    expect(stamped.exitCode, 0, reason: stamped.output);
    expect(stamped.stamped, isTrue);
    final result = await analyzeJson(
      app,
      [summary],
      ['src/dep/lib/dep.dart', 'src/app/bin/main.dart'],
    );
    expect(result.exitCode, 0, reason: result.output);
    expect(result.json, {'version': 1, 'diagnostics': <Object>[]});
  });

  test('summarizes a library with its parts', () async {
    final summary = await summarize(
      project(
        'dep',
        {
          'dep/lib/dep.dart': "part 'src/part.dart';\n\nint a() => b();\n",
          'dep/lib/src/part.dart': "part of '../dep.dart';\n\nint b() => 2;\n",
        },
        packages: ['dep'],
      ),
    );
    final app = project(
      'app',
      {
        'app/lib/app.dart':
            "import 'package:dep/dep.dart';\n\nint c = a() + b();\n",
      },
      packages: ['app'],
    );
    final result = await analyze(app, [summary]);
    expect(result.exitCode, 0, reason: result.output);
  });

  // A generator that writes a part for every source writes one for a
  // library that includes none (json_serializable's `.g.dart` for a file with
  // nothing to generate). No library holds it, so no summary does, and no
  // dependent can reach it.
  test('summarizes a package beside a part no library includes', () async {
    final summary = await summarize(
      project(
        'orphan_dep',
        {
          'dep/lib/dep.dart': "part 'dep.g.dart';\n\nint a() => b();\n",
          'dep/lib/dep.g.dart': "part of 'dep.dart';\n\nint b() => 2;\n",
          'dep/lib/plain.dart': 'int c() => 3;\n',
          'dep/lib/plain.g.dart': "part of 'plain.dart';\n",
        },
        packages: ['dep'],
      ),
    );
    final app = project(
      'orphan_app',
      {
        'app/lib/app.dart':
            "import 'package:dep/dep.dart';\nimport 'package:dep/plain.dart';\n\n"
            'int d = a() + b() + c();\n',
      },
      packages: ['app'],
    );
    final result = await analyze(app, [summary]);
    expect(result.exitCode, 0, reason: result.output);
  });

  group('a summary', () {
    Future<List<int>> bytesOf(String library) async {
      final dir = project(
        'dep${library.hashCode}',
        {'dep/lib/dep.dart': library},
        packages: ['dep'],
      );
      return File(await summarize(dir)).readAsBytesSync();
    }

    test(
      'is the same after an edit inside a body that moves what follows',
      () async {
        final edited = depLibrary.replaceFirst(
          '    return 1;',
          '    var x = 1;\n    x += 2;\n    // More lines.\n    return x - 2;',
        );
        expect(await bytesOf(edited), await bytesOf(depLibrary));
      },
    );

    test('is the same after a comment edit', () async {
      final edited = depLibrary.replaceFirst(
        '/// Documented.',
        '/// Documented,\n///\n/// at length.',
      );
      expect(await bytesOf(edited), await bytesOf(depLibrary));
    });

    test('changes when a private member is added', () async {
      final edited = depLibrary.replaceFirst(
        '  int? value;',
        '  int? value;\n  int _hidden = 3;',
      );
      expect(await bytesOf(edited), isNot(await bytesOf(depLibrary)));
    });
  });
}
