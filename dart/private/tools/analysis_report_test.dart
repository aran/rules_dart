// The analysis report of each library of `analysis_report_fixture`, from every
// analyzer: the same bytes from each, and, projected to
// `dart analyze --format=json` (`dartAnalyzeJson`), what the SDK's own
// `dart analyze --format=json` reports from source, but for what
// `analysis_compare.dart` knows to differ upstream.
//
// Argument: the runfiles path of the reports' manifest (`analysis_reports`).
import 'dart:convert';
import 'dart:io';

import 'package:runfiles/runfiles.dart';
import 'package:test/test.dart';

import 'analysis_compare.dart';
import 'summary_analyzer/sarif.dart';

void main(List<String> args) {
  final runfiles = Runfiles.create();
  final manifest = [
    for (final entry in jsonDecode(
      File(runfiles.rlocation(args.single)).readAsStringSync(),
    ) as List)
      (entry as Map).cast<String, String>(),
  ];
  String read(String path) => File(runfiles.rlocation(path)).readAsStringSync();
  const modes = ['summaries', 'server', 'cli'];

  Map<String, Object?> projected(String label) {
    final entry = manifest.singleWhere((e) => e['label']!.endsWith(label));
    return dartAnalyzeJson(readSarif(read(entry['summaries']!)));
  }

  List<Map<String, Object?>> diagnostics(String label) => [
    for (final d in projected(label)['diagnostics'] as List)
      (d as Map).cast<String, Object?>(),
  ];

  for (final entry in manifest) {
    final label = entry['label']!;
    group(label, () {
      test('is the same report from every analyzer', () {
        final reports = {for (final mode in modes) mode: read(entry[mode]!)};
        for (final mode in modes.skip(1)) {
          expect(
            reports[mode],
            reports[modes.first],
            reason: 'the $mode report differs from the ${modes.first} one',
          );
        }
      });

      test('is SARIF that rules_lint passes through, written stably', () {
        final report = read(entry['summaries']!);
        expect(report, matches(RegExp(r'^{\s+"\$schema":.+sarif')));
        final findings = readSarif(report);
        expect(writeSarif(findings, version: _version(report)), report);
      });

      for (final mode in modes) {
        test('says what `dart analyze --format=json` says, from $mode', () {
          final ours = dartAnalyzeJson(readSarif(read(entry[mode]!)));
          final upstream =
              jsonDecode(read(entry['upstream']!)) as Map<String, Object?>;
          expect(differences(ours, upstream), isEmpty);
        });
      }
    });
  }

  // What the fixture is for: each kind of diagnostic it means to carry.
  test('a clean library reports nothing', () {
    expect(diagnostics('/clean:clean'), isEmpty);
  });

  test('a library reports every kind of finding but the ignored one', () {
    final found = diagnostics('/findings:findings');
    Map<String, Object?> one(String code) =>
        found.singleWhere((d) => d['code'] == code);
    expect(one('unused_local_variable')['severity'], 'ERROR');
    expect(one('unused_import'), containsPair('severity', 'WARNING'));
    expect(
      one('unused_import'),
      containsPair('correctionMessage', 'Try removing the import directive.'),
    );
    expect(
      one('unused_import'),
      containsPair(
        'documentation',
        'https://dart.dev/diagnostics/unused_import',
      ),
    );
    expect(
      found.where((d) => d['code'] == 'avoid_print'),
      everyElement(containsPair('type', 'LINT')),
    );
    final context = one('referenced_before_declaration')['contextMessages'];
    expect(context, [
      containsPair('message', "The declaration of 'value' is here."),
    ]);
    expect(
      found.where((d) => d['code'] == 'prefer_single_quotes'),
      hasLength(2),
      reason: 'one in the library, one in its part',
    );
    expect(
      found.where((d) => d['code'] == 'unused_local_variable'),
      hasLength(1),
    );
  });

  test('an options file reports its own findings', () {
    expect(diagnostics('/options:options_lib'), [
      allOf(
        containsPair('code', 'undefined_lint'),
        containsPair(
          'location',
          containsPair('file', endsWith('options/analysis_options.yaml')),
        ),
      ),
    ]);
  });
}

String _version(String report) =>
    ((((jsonDecode(report) as Map)['runs'] as List).single as Map)['tool']
            as Map)['driver']['version']
        as String;
