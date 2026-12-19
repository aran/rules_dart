// Analyzer plugins in the `dart_analyze` aspect's analysis: the reports of
// `analysis_plugins_fixture`, whose config supplies the fixture plugin, from
// every analyzer (against summaries by the plugin analyzer; from source by the
// analysis server with the plugin analyzer beside it), and the plugin
// analyzer's check that a config's options enable exactly the plugins it
// supplies.
//
// Arguments: the runfiles path of the reports' manifest
// (`analysis_plugin_reports`), and of the config's plugin analyzer.
import 'dart:convert';
import 'dart:io';

import 'package:runfiles/runfiles.dart';
import 'package:test/test.dart';

import 'summary_analyzer/sarif.dart';
import 'summary_analyzer/sarif.dart' as sarif show report;

void main(List<String> args) {
  final runfiles = Runfiles.create();
  final manifest = [
    for (final entry in jsonDecode(
      File(runfiles.rlocation(args[0])).readAsStringSync(),
    ) as List)
      (entry as Map).cast<String, String>(),
  ];
  final analyzer = runfiles.rlocation(args[1]);
  String read(String path) => File(runfiles.rlocation(path)).readAsStringSync();
  const modes = ['summaries', 'server', 'cli'];
  const fixture = 'dart/tests/analysis_plugins_fixture';

  Map<String, String> entry(String name) =>
      manifest.singleWhere((e) => e['label']!.endsWith(':$name'));

  /// Each finding of [name]'s report from [mode], as
  /// `<code> <level> <file>:<line>:<column> <type> <message>`.
  List<String> findings(String name, String mode) => [
    for (final f in readSarif(read(entry(name)[mode]!)))
      '${f.code} ${f.severity} ${f.place.path}:${f.place.startLine}:'
          '${f.place.startColumn} ${f.type} ${f.message}',
  ];

  for (final name in ['checked', 'off', 'quiet']) {
    test('$name: the same report from every analyzer', () {
      final reports = {
        for (final mode in modes) mode: read(entry(name)[mode]!),
      };
      for (final mode in modes.skip(1)) {
        expect(reports[mode], reports[modes.first], reason: mode);
      }
    });
  }

  test('the warning rule at its own severity, the lint rule at the one '
      'its options give, a code no rule declares as an info, an ignored '
      'diagnostic left out', () {
    expect(findings('checked', 'summaries'), [
      'no_await WARNING $fixture/checked/lib/checked.dart:3:3 STATIC_WARNING '
          'No await expressions.',
      'no_bad_names ERROR $fixture/checked/lib/checked.dart:9:7 '
          "STATIC_WARNING The class 'BadName' starts with 'Bad'.",
      'stray_class INFO $fixture/checked/lib/checked.dart:12:7 '
          "STATIC_WARNING The class 'StrayName' starts with 'Stray'.",
    ]);
    final stray = readSarif(read(entry('checked')['summaries']!))
        .singleWhere((f) => f.code == 'stray_class');
    expect(stray.plugin?.name, 'fixture_plugin');
  });

  test('a rule its options turn off is not run, one they turn on is', () {
    expect(findings('off', 'summaries'), [
      'no_bad_names INFO $fixture/off/lib/off.dart:7:7 STATIC_WARNING '
          "The class 'BadName' starts with 'Bad'.",
    ]);
  });

  test('options that enable no plugin run none', () {
    expect(findings('quiet', 'summaries'), isEmpty);
  });

  test('a diagnostic of a plugin is reported as `dart analyze` reports it: '
      'its correction, no documentation', () {
    final report = readSarif(read(entry('checked')['summaries']!));
    final noAwait = report.singleWhere((f) => f.code == 'no_await');
    expect(noAwait.correction, "Try removing the 'await'.");
    expect(noAwait.url, isNull);
    expect(noAwait.plugin?.name, 'fixture_plugin');
    // The plugin is a tool component of its own; the driver's rules are the
    // analyzer's alone. A plugin of the workspace has no version.
    final tool =
        (((jsonDecode(read(entry('checked')['summaries']!)) as Map)['runs']
                        as List)
                    .single
                as Map)['tool']
            as Map;
    expect((tool['driver'] as Map)['rules'], isEmpty);
    expect(tool['extensions'], [
      {
        'name': 'fixture_plugin',
        'rules': [
          {'id': 'no_await'},
          {'id': 'no_bad_names'},
          {'id': 'stray_class'},
        ],
      },
    ]);
    final json = dartAnalyzeJson(report)['diagnostics'] as List;
    expect(json.map((d) => (d as Map)['documentation']), everyElement(isNull));
  });

  test('fails the check, printed as `dart analyze` prints it', () {
    final report = readSarif(read(entry('checked')['summaries']!));
    expect(analyzeExitCode(report, fatalInfos: true), 3);
    // `dart analyze` prints a file's native path.
    final checked = '$fixture/checked/lib/checked.dart'.replaceAll(
      '/',
      Platform.pathSeparator,
    );
    expect(
      sarif.report(report),
      allOf(
        contains(
          '$checked:9:7 - '
          "The class 'BadName' starts with 'Bad'. - no_bad_names",
        ),
        contains(
          '$checked:3:3 - No await expressions. '
          "Try removing the 'await'. - no_await",
        ),
      ),
    );
    expect(
      analyzeExitCode(
        readSarif(read(entry('off')['summaries']!)),
        fatalInfos: true,
      ),
      1,
    );
  });

  group('check-plugins', () {
    late Directory project;
    setUp(() => project = Directory.systemTemp.createTempSync('plugins'));
    tearDown(() => project.deleteSync(recursive: true));

    void write(String path, String content) => File('${project.path}/src/$path')
      ..createSync(recursive: true)
      ..writeAsStringSync(content);

    ProcessResult check(List<String> options) => Process.runSync(analyzer, [
      'check-plugins',
      '--project',
      project.path,
      '--config',
      // A label of another repository starts with `@`, as a file of
      // arguments does.
      '@@other+//:analysis_config',
      for (final o in options) ...['--listed-options', o],
      '--stamp',
      '${project.path}/stamp',
    ]);

    test('passes options enabling exactly the plugins compiled in', () {
      write('a/analysis_options.yaml', 'plugins:\n  fixture_plugin: ^1.0.0\n');
      write('b/analysis_options.yaml', 'linter:\n  rules:\n    - x\n');
      final result = check([
        'a/analysis_options.yaml',
        'b/analysis_options.yaml',
      ]);
      expect(result.stderr, '');
      expect(result.exitCode, 0);
      expect(File('${project.path}/stamp').existsSync(), isTrue);
    });

    test('refuses options enabling a plugin it does not supply', () {
      write(
        'a/analysis_options.yaml',
        'plugins:\n  fixture_plugin: ^1.0.0\n  other_plugin:\n    path: x\n',
      );
      final result = check(['a/analysis_options.yaml']);
      expect(result.exitCode, 4);
      expect(
        result.stderr,
        'a/analysis_options.yaml enables the analyzer plugin `other_plugin` '
        '(`plugins:`), which @@other+//:analysis_config does not supply. Add the '
        'library of its package (its `lib/main.dart`) to that config\'s '
        '`plugins`, or remove the plugin from the options.\n',
      );
    });

    test('refuses a plugin it supplies that no options enable', () {
      // An entry without a source enables nothing, as for the analyzer.
      write(
        'a/analysis_options.yaml',
        'plugins:\n  fixture_plugin:\n    diagnostics:\n      no_await: false\n',
      );
      final result = check(['a/analysis_options.yaml']);
      expect(result.exitCode, 4);
      expect(
        result.stderr,
        '@@other+//:analysis_config supplies the analyzer plugin `fixture_plugin`, '
        'which no options file it lists enables. Enable it in a top-level '
        '`plugins:` section of the options of the files it should check, or '
        'remove it from `plugins`.\n',
      );
    });
  });
}
