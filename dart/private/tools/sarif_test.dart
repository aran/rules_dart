// The analysis report's records: written and read back unchanged, in one
// order whatever order they came in, printed and projected as `dart analyze`
// prints and writes them, and each file named for the workspace.
import 'dart:convert';
import 'dart:io';

import 'package:test/test.dart';

import 'summary_analyzer/sarif.dart';

Place _place(String path, int line, {String? base = srcRoot, int offset = 0}) =>
    Place(
      path: path,
      base: base,
      offset: offset,
      length: 3,
      startLine: line,
      startColumn: 2,
      endLine: line,
      endColumn: 5,
    );

Finding _finding(
  String code,
  String severity,
  Place place, {
  List<Related> related = const [],
  String? correction,
}) => Finding(
  code: code,
  severity: severity,
  type: 'LINT',
  message: '$code here.',
  correction: correction,
  url: 'https://dart.dev/diagnostics/$code',
  place: place,
  related: related,
);

void main() {
  final findings = [
    _finding('b_info', 'INFO', _place('pkg/lib/b.dart', 2, offset: 20)),
    _finding(
      'a_warning',
      'WARNING',
      _place('pkg/lib/a b.dart', 1),
      related: [Related('The other one is here.', _place('pkg/lib/c.dart', 9))],
      correction: 'Try this.',
    ),
    _finding('options_error', 'ERROR', _place('pkg/analysis_options.yaml', 3)),
    _finding(
      'sdk_note',
      'INFO',
      _place('external/sdk/lib/core/int.dart', 1, base: execRoot),
    ),
  ];

  test('writes one log whatever the order, and reads it back', () {
    final log = writeSarif(findings, version: '3.14.3');
    expect(writeSarif(findings.reversed.toList(), version: '3.14.3'), log);
    expect(log, matches(RegExp(r'^{\s+"\$schema":.+sarif')));
    expect(writeSarif(readSarif(log), version: '3.14.3'), log);
    final results =
        (((jsonDecode(log) as Map)['runs'] as List).single as Map)['results']
            as List;
    expect(
      [for (final r in results) (r as Map)['ruleId']],
      ['sdk_note', 'options_error', 'a_warning', 'b_info'],
    );
    expect(log, contains('"uri": "pkg/lib/a%20b.dart"'));
    expect(
      readSarif(log).map((f) => f.place.path),
      contains('pkg/lib/a b.dart'),
    );
  });

  test('documents a code by the one diagnostic that has it', () {
    // The server documents only a Dart file's diagnostics, so an options
    // file's comes without the URL its code has in a Dart file.
    final undocumented = Finding(
      code: 'b_info',
      severity: 'INFO',
      type: 'LINT',
      message: 'b_info here.',
      correction: null,
      url: null,
      place: _place('pkg/analysis_options.yaml', 1),
      related: const [],
    );
    final log = writeSarif([...findings, undocumented], version: '0');
    final run = ((jsonDecode(log) as Map)['runs'] as List).single as Map;
    expect(
      (((run['tool'] as Map)['driver'] as Map)['rules'] as List).firstWhere(
        (r) => (r as Map)['id'] == 'b_info',
      ),
      {'id': 'b_info', 'helpUri': 'https://dart.dev/diagnostics/b_info'},
    );
  });

  test('keeps a plugin\'s rule apart from a lint sharing its code', () {
    // An analyzer plugin's rules are a tool component of their own, so its
    // `b_info`, undocumented, is not the analyzer's documented `b_info`;
    // `dart analyze --format=json` documents each diagnostic on its own.
    final plugin = Finding(
      code: 'b_info',
      severity: 'WARNING',
      type: 'STATIC_WARNING',
      message: 'From a plugin.',
      correction: null,
      url: null,
      place: _place('pkg/lib/d.dart', 1),
      related: const [],
      plugin: Plugin('some_plugin', '1.2.0'),
    );
    final log = writeSarif([...findings, plugin], version: '0');
    final run = ((jsonDecode(log) as Map)['runs'] as List).single as Map;
    final tool = run['tool'] as Map;
    expect(
      [
        for (final r in (tool['driver'] as Map)['rules'] as List)
          [(r as Map)['id'], r['helpUri']],
      ],
      [
        ['a_warning', 'https://dart.dev/diagnostics/a_warning'],
        ['b_info', 'https://dart.dev/diagnostics/b_info'],
        ['options_error', 'https://dart.dev/diagnostics/options_error'],
        ['sdk_note', 'https://dart.dev/diagnostics/sdk_note'],
      ],
    );
    expect(tool['extensions'], [
      {
        'name': 'some_plugin',
        'version': '1.2.0',
        'rules': [
          {'id': 'b_info'},
        ],
      },
    ]);
    final fromPlugin = (run['results'] as List).singleWhere(
      (r) => (r as Map)['message']['text'] == 'From a plugin.',
    ) as Map;
    expect(fromPlugin['ruleId'], 'b_info');
    expect(fromPlugin['rule'], {
      'id': 'b_info',
      'index': 0,
      'toolComponent': {'index': 0},
    });
    expect(fromPlugin.containsKey('ruleIndex'), isFalse);
    expect(writeSarif(readSarif(log), version: '0'), log);
    expect(
      readSarif(log).singleWhere((f) => f.plugin != null).plugin!.name,
      'some_plugin',
    );
    final json = dartAnalyzeJson(readSarif(log))['diagnostics'] as List;
    expect(
      {
        for (final d in json)
          if ((d as Map)['code'] == 'b_info')
            d['problemMessage']: d['documentation'],
      },
      {
        'b_info here.': 'https://dart.dev/diagnostics/b_info',
        'From a plugin.': null,
      },
    );
  });

  test('prints the report `dart analyze` prints', () {
    final sep = Platform.pathSeparator;
    expect(
      report(findings),
      '\n'
      "Errors were found in 'pubspec.yaml' and/or 'analysis_options.yaml' "
      'which might result in either invalid diagnostics being produced or '
      'valid diagnostics being missed.\n'
      '\n'
      '  error - pkg${sep}analysis_options.yaml:3:2 - options_error here. - '
      'options_error\n'
      '\n'
      'Errors in remaining files.\n'
      '\n'
      'warning - pkg${sep}lib${sep}a b.dart:1:2 - a_warning here. Try this. - '
      'a_warning\n'
      '           - The other one is here at pkg${sep}lib${sep}c.dart:9:2.\n'
      '   info - external${sep}sdk${sep}lib${sep}core${sep}int.dart:1:2 - '
      'sdk_note here. - sdk_note\n'
      '   info - pkg${sep}lib${sep}b.dart:2:2 - b_info here. - b_info\n'
      '\n'
      '4 issues found.\n',
    );
    expect(report(const []), 'No issues found!\n');
    expect(analyzeExitCode(findings, fatalInfos: false), 3);
    expect(analyzeExitCode(findings.sublist(0, 1), fatalInfos: false), 0);
    expect(analyzeExitCode(findings.sublist(0, 1), fatalInfos: true), 1);
  });

  test('writes the JSON `dart analyze --format=json` writes', () {
    final json = dartAnalyzeJson(findings);
    final diagnostics = json['diagnostics'] as List;
    expect(diagnostics.first, {
      'code': 'options_error',
      'severity': 'ERROR',
      'type': 'LINT',
      'location': {
        'file': 'pkg/analysis_options.yaml',
        'range': {
          'start': {'offset': 0, 'line': 3, 'column': 2},
          'end': {'offset': 3, 'line': 3, 'column': 5},
        },
      },
      'problemMessage': 'options_error here.',
      'documentation': 'https://dart.dev/diagnostics/options_error',
    });
    expect((diagnostics[1] as Map)['contextMessages'], [
      {
        'location': {
          'file': 'pkg/lib/c.dart',
          'range': {
            'start': {'offset': 0, 'line': 9, 'column': 2},
            'end': {'offset': 3, 'line': 9, 'column': 5},
          },
        },
        'message': 'The other one is here.',
      },
    ]);
  });

  test('names files for the workspace', () {
    final root = Directory.systemTemp.createTempSync('sarif_test');
    addTearDown(() => root.deleteSync(recursive: true));
    final execroot = root.resolveSymbolicLinksSync().replaceAll(r'\', '/');
    final project = '$execroot/bazel-out/cfg/bin/pkg/x.proj';
    Directory(project).createSync(recursive: true);
    final staging = Staging(project);
    expect(staging.locate('$project/src/pkg/lib/a.dart'), (
      path: 'pkg/lib/a.dart',
      base: srcRoot,
    ));
    expect(staging.locate('$execroot/dep/lib/d.dart'), (
      path: 'dep/lib/d.dart',
      base: srcRoot,
    ));
    expect(staging.locate('$execroot/external/+pub+x/lib/x.dart'), (
      path: 'external/+pub+x/lib/x.dart',
      base: execRoot,
    ));
    expect(staging.locate('/elsewhere/external/sdk/lib/core/int.dart'), (
      path: 'external/sdk/lib/core/int.dart',
      base: execRoot,
    ));
    expect(staging.locate('/elsewhere/x.dart'), (
      path: '/elsewhere/x.dart',
      base: null,
    ));
    expect(
      staging.unstage("Can't include '$project/src/pkg/o.yaml'."),
      "Can't include 'pkg/o.yaml'.",
    );
  });

  test('finds lines as the analyzer does', () {
    expect(lineStarts('a\nb\r\nc\rd'), [0, 2, 5, 7]);
  });
}
