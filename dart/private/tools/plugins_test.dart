// Which options files enable an analyzer plugin, read as the analyzer reads
// them, includes and all, and what the refusal says.
import 'dart:io';

import 'package:test/test.dart';

import 'summary_analyzer/plugins.dart';

void main() {
  late Directory project;
  setUp(() {
    project = Directory.systemTemp.createTempSync('plugins_test');
    // `package:rules/` is a package staged outside the project, as a ruleset
    // from pub is.
    final rules = Directory('${project.path}/../${_name(project)}_rules/lib')
      ..createSync(recursive: true);
    addTearDown(() => rules.parent.deleteSync(recursive: true));
    File('${project.path}/.dart_tool/package_config.json')
      ..createSync(recursive: true)
      ..writeAsStringSync(
        '{"configVersion": 2, "packages": [{"name": "rules", "rootUri": '
        '"../../${_name(project)}_rules", "packageUri": "lib/"}]}',
      );
  });
  tearDown(() => project.deleteSync(recursive: true));

  void write(String path, String content) {
    File('${project.path}/$path')
      ..createSync(recursive: true)
      ..writeAsStringSync(content);
  }

  String? refusal(List<String> governing) =>
      pluginRefusal(project.path, governing);

  test('refuses none in options without plugins', () {
    write('src/a/analysis_options.yaml', 'linter:\n  rules:\n    - x\n');
    expect(refusal(['a/analysis_options.yaml']), isNull);
  });

  for (final (form, section) in const [
    ('a list', 'analyzer:\n  plugins:\n    - custom_lint\n'),
    ('a name', 'analyzer:\n  plugins: custom_lint\n'),
    ('a map', 'analyzer:\n  plugins:\n    custom_lint:\n      enabled: true\n'),
  ]) {
    test('refuses a legacy plugin given as $form', () {
      write('src/a/analysis_options.yaml', section);
      expect(
        refusal(['a/analysis_options.yaml']),
        allOf(
          startsWith(
            'a/analysis_options.yaml enables the legacy analyzer plugin '
            '`custom_lint` (`analyzer: plugins:`). rules_dart does not run '
            'legacy analyzer plugins, which Dart has deprecated since 3.13.2.\n',
          ),
          endsWith(
            'Remove the plugin from the options, or tag the targets they '
            'govern `no-dart-analyze`.\n',
          ),
        ),
      );
    });
  }

  test('refuses a plugin of the top-level section, not its overrides', () {
    write(
      'src/a/analysis_options.yaml',
      'plugins:\n  one: ^1.0.0\n  two:\n    path: ../two\n'
          '  dependency_overrides:\n    three: ^1.0.0\n',
    );
    expect(
      refusal(['a/analysis_options.yaml']),
      startsWith(
        'a/analysis_options.yaml enables the analyzer plugins `one`, `two` '
        '(`plugins:`). Analysis under Bazel does not support analyzer plugins '
        'yet.\n',
      ),
    );
  });

  test('refuses none for sections that name no plugin', () {
    write(
      'src/a/analysis_options.yaml',
      'analyzer:\n  plugins:\nplugins:\n  dependency_overrides:\n'
          '    three: ^1.0.0\n',
    );
    expect(refusal(['a/analysis_options.yaml']), isNull);
  });

  test('refuses a plugin an include enables, naming the include', () {
    write('src/analysis_options.yaml', 'plugins:\n  near: ^1.0.0\n');
    write('../${_name(project)}_rules/lib/all.yaml', '''
include: deeper.yaml
''');
    write(
      '../${_name(project)}_rules/lib/deeper.yaml',
      'analyzer:\n  plugins:\n    - far\n',
    );
    write(
      'src/a/analysis_options.yaml',
      'include:\n  - ../analysis_options.yaml\n  - package:rules/all.yaml\n',
    );
    expect(
      refusal(['a/analysis_options.yaml']),
      startsWith(
        'a/analysis_options.yaml enables the legacy analyzer plugin `far` '
        '(`analyzer: plugins:`, through `include: package:rules/all.yaml`). '
        'rules_dart does not run legacy analyzer plugins, which Dart has '
        'deprecated since 3.13.2.\n'
        'a/analysis_options.yaml enables the analyzer plugin `near` '
        '(`plugins:`, through `include: ../analysis_options.yaml`). '
        'Analysis under Bazel does not support analyzer plugins yet.\n',
      ),
    );
  });

  test('refuses none when the file clears the plugins it includes', () {
    write('src/analysis_options.yaml', 'plugins:\n  near: ^1.0.0\n');
    write(
      'src/a/analysis_options.yaml',
      'include: ../analysis_options.yaml\nplugins:\n',
    );
    expect(refusal(['a/analysis_options.yaml']), isNull);
  });

  test('ignores an include that does not resolve, or a cycle', () {
    write(
      'src/a/analysis_options.yaml',
      'include:\n  - package:absent/x.yaml\n  - missing.yaml\n'
          '  - analysis_options.yaml\n',
    );
    expect(refusal(['a/analysis_options.yaml']), isNull);
  });

  test('reads only the governing files', () {
    write('src/a/analysis_options.yaml', 'plugins:\n  one: ^1.0.0\n');
    write('src/b/analysis_options.yaml', '');
    expect(refusal(['b/analysis_options.yaml']), isNull);
    expect(refusal([]), isNull);
  });
}

String _name(Directory dir) =>
    dir.uri.pathSegments.lastWhere((s) => s.isNotEmpty);
