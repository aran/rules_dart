// Compares analysis against summaries with analysis from source over a
// corpus, reporting each difference, to find what the summary analyzer's
// refusals do not yet cover. Manual: neither a test nor CI runs it.
//
//   bazel run //dart/private/tools:analysis_corpus -- <dir>...
//
// Each <dir> is a Bazel workspace or a pub package:
//
// - A workspace (a `MODULE.bazel`) is built twice with the `dart_analyze`
//   aspect's reports (`dart_analyze_sarif`), with
//   `--@rules_dart//dart:analysis_summaries` on and off, and each target's two
//   reports are compared.
// - A package (a `pubspec.yaml`, with `dart pub get` run, as
//   `dart pub unpack <name>` leaves one) is staged as `dart_analyze` stages a
//   target, its dependencies summarized into one summary, and analyzed
//   against it by this repository's summary analyzer; the report is compared
//   with `dart analyze --format=json` over the package itself. A package of
//   Flutter's (one resolving `sky_engine`) is skipped: no summary holds
//   `dart:ui` here. A package whose root `analysis_options.yaml` has a
//   top-level `plugins:` section is analyzed by the plugin analyzer of
//   `//dart/tests/analysis_plugins_fixture:config` instead, which compiles in
//   `fixture_plugin` (`path:` to `dart/tests/analysis_plugins_fixture/plugin`,
//   given a `pubspec.yaml` of its own on `analysis_server_plugin`), and
//   `dart analyze` runs the plugins, fetching them with `pub`: so the
//   comparison covers what the plugin reports, in either. To compare other
//   plugins, pass the plugin analyzer of a config supplying them, which
//   `bazel build <config>.plugin_analyzer` builds: `--plugin-analyzer=<path>`.
//   `dart analyze` runs plugins only with the whole SDK, which the `analyze`
//   file set is not (without it, it reports none of their diagnostics and says
//   nothing), so such a package needs `--upstream-sdk=<dir>`, an SDK of the
//   same version, or is skipped saying so. Both flags take absolute paths.
//
// Both sides are projected to `dart analyze --format=json` and compared as
// `analysis_compare.dart` compares them. A target or package analysis against
// summaries refuses is listed with its refusal: refusing is the summary
// analyzer telling a loss it knows.
//
// Arguments: the runfiles paths of the summary analyzer, the SDK's summary, a
// copy of the SDK's `analyze` file set and the plugin analyzer (its `BUILD`
// target gives them), then the directories.
import 'dart:convert';
import 'dart:io';

import 'package:runfiles/runfiles.dart';

import 'analysis_compare.dart';
import 'summary_analyzer/sarif.dart';

Future<void> main(List<String> args) async {
  if (args.length < 5) {
    stderr.writeln(
      'usage: bazel run //dart/private/tools:analysis_corpus -- <dir>...',
    );
    exit(64);
  }
  final runfiles = Runfiles.create();
  String? flag(String name) => [
    for (final a in args.skip(4))
      if (a.startsWith('--$name=')) a.substring(name.length + 3),
  ].lastOrNull;
  final tools = (
    summaryAnalyzer: runfiles.rlocation(args[0]),
    sdkSummary: runfiles.rlocation(args[1]),
    sdk: runfiles.rlocation(args[2]),
    pluginAnalyzer: flag('plugin-analyzer') ?? runfiles.rlocation(args[3]),
    upstreamSdk: flag('upstream-sdk'),
  );
  final cwd = Platform.environment['BUILD_WORKING_DIRECTORY'] ?? '.';
  final scratch = Directory.systemTemp.createTempSync('analysis_corpus');
  var differing = 0;
  try {
    for (final given in args.skip(4).where((a) => !a.startsWith('--'))) {
      final dir = Directory(Directory(given).isAbsolute ? given : '$cwd/$given')
          .absolute;
      final List<_Outcome> outcomes;
      if (File('${dir.path}/MODULE.bazel').existsSync()) {
        outcomes = await _workspace(dir);
      } else if (File('${dir.path}/pubspec.yaml').existsSync()) {
        outcomes = [await _package(dir, tools, scratch)];
      } else {
        stderr.writeln('${dir.path}: neither a workspace nor a package');
        exit(64);
      }
      for (final o in outcomes) {
        if (o.differences.isEmpty && o.note == null) continue;
        if (o.differences.isNotEmpty) differing++;
        stdout.writeln('== ${o.name}${o.note == null ? '' : ': ${o.note}'}');
        o.differences.forEach(stdout.writeln);
      }
      stdout.writeln(
        '${dir.path}: ${outcomes.where((o) => o.note == null).length} '
        'compared, '
        '${outcomes.where((o) => o.differences.isNotEmpty).length} differ, '
        '${outcomes.where((o) => o.note != null).length} noted.',
      );
    }
  } finally {
    scratch.deleteSync(recursive: true);
  }
  // `+` lines are reported against summaries only, `-` from source only.
  exit(differing == 0 ? 0 : 1);
}

/// One target's or package's comparison: what differs, and anything else to
/// say of it (a refusal, a skip).
typedef _Outcome = ({String name, List<String> differences, String? note});

/// Each target of the workspace at [dir], its report against summaries
/// against its report from source.
Future<List<_Outcome>> _workspace(Directory dir) async {
  final against = await _reports(dir, summaries: true);
  final from = await _reports(dir, summaries: false);
  return [
    for (final name in {...against.keys, ...from.keys}.toList()..sort())
      switch ((against[name], from[name])) {
        (final a?, final f?) => (
          name: name,
          differences: differences(
            dartAnalyzeJson(readSarif(a)),
            dartAnalyzeJson(readSarif(f)),
          ),
          note: null,
        ),
        (null, _) => (
          name: name,
          differences: const <String>[],
          note: 'no report against summaries (incompatible with them, refused, or it failed)',
        ),
        (_, null) => (
          name: name,
          differences: const <String>[],
          note: 'no report from source (incompatible with it, or it failed)',
        ),
      },
  ];
}

/// The `dart_analyze` reports of every target of the workspace at [dir], by
/// path, built with summaries on or off.
Future<Map<String, String>> _reports(
  Directory dir, {
  required bool summaries,
}) async {
  final events = File(
    '${Directory.systemTemp.path}/analysis_corpus_bep_$pid.json',
  );
  final build = await Process.start('bazel', [
    'build',
    '--keep_going',
    '--aspects=@rules_dart//dart:analyze.bzl%dart_analyze',
    '--output_groups=dart_analyze_sarif',
    '--@rules_dart//dart:analysis_summaries=$summaries',
    '--build_event_json_file=${events.path}',
    '--',
    '//...',
  ], workingDirectory: dir.path);
  build.stdout.drain<void>();
  await build.stderr.transform(utf8.decoder).forEach(stderr.write);
  await build.exitCode;
  final reports = <String, String>{};
  for (final line in events.readAsLinesSync()) {
    final event = jsonDecode(line) as Map<String, Object?>;
    final set = event['namedSetOfFiles'] as Map<String, Object?>?;
    for (final file in (set?['files'] as List?) ?? const []) {
      final name = (file as Map)['name'] as String;
      final uri = file['uri'] as String?;
      if (!name.endsWith('.sarif') || uri == null) continue;
      reports[name] = File.fromUri(Uri.parse(uri)).readAsStringSync();
    }
  }
  events.deleteSync();
  return reports;
}

/// The pub package at [dir] against summaries of its dependencies, against
/// `dart analyze --format=json` over it.
Future<_Outcome> _package(
  Directory dir,
  ({
    String summaryAnalyzer,
    String sdkSummary,
    String sdk,
    String pluginAnalyzer,
    String? upstreamSdk,
  })
  tools,
  Directory scratch,
) async {
  final name = RegExp(
    r'^name:\s*(\S+)',
    multiLine: true,
  ).firstMatch(File('${dir.path}/pubspec.yaml').readAsStringSync())![1]!;
  final config = File('${dir.path}/.dart_tool/package_config.json');
  if (!config.existsSync()) {
    return (
      name: name,
      differences: const <String>[],
      note: 'skipped: run `dart pub get`',
    );
  }
  final packages = [
    for (final p
        in (jsonDecode(config.readAsStringSync()) as Map)['packages'] as List)
      (p as Map).cast<String, Object?>(),
  ];
  String root(Map<String, Object?> p) {
    final uri = config.uri.resolve(p['rootUri'] as String);
    return Directory.fromUri(uri).absolute.path.replaceAll(RegExp(r'/$'), '');
  }

  if (packages.any((p) => p['name'] == 'sky_engine')) {
    return (
      name: name,
      differences: const <String>[],
      note: 'skipped: a Flutter package',
    );
  }
  final work = Directory('${scratch.path}/$name')..createSync();
  // Nested packages (an `example/`) are analyzed as their own by
  // `dart analyze`, with their own resolution: left out on both sides.
  final nested = [
    for (final f in dir.listSync(recursive: true, followLinks: false))
      if (f is File &&
          f.path.endsWith('/pubspec.yaml') &&
          f.parent.path != dir.path &&
          !f.path.contains('/.dart_tool/'))
        f.parent.path.substring(dir.path.length + 1),
  ];

  // The project `dart_analyze` stages: every package under `src/`, the root
  // one analyzed, the rest excluded and read from one summary.
  Directory stage(String at, {required bool excluding}) {
    final project = Directory('${work.path}/$at')..createSync();
    for (final p in packages) {
      if (p['name'] == name && excluding) {
        Link('${project.path}/src/$name')
          ..parent.createSync(recursive: true)
          ..createSync(root(p));
        continue;
      }
      // A dependency's `lib/` and pubspec alone, as `dart_info()` stages a
      // library: its other options files would split the analysis context.
      for (final part in ['lib', 'pubspec.yaml']) {
        if (FileSystemEntity.typeSync('${root(p)}/$part') ==
            FileSystemEntityType.notFound) {
          continue;
        }
        Link('${project.path}/src/${p['name']}/$part')
          ..parent.createSync(recursive: true)
          ..createSync('${root(p)}/$part');
      }
    }
    File('${project.path}/.dart_tool/package_config.json')
      ..parent.createSync(recursive: true)
      ..writeAsStringSync(
        jsonEncode({
          'configVersion': 2,
          'packages': [
            for (final p in packages)
              {
                'name': p['name'],
                'rootUri': '../src/${p['name']}/',
                'packageUri': p['packageUri'] ?? 'lib/',
                'languageVersion': ?p['languageVersion'],
              },
          ],
        }),
      );
    File('${project.path}/fetched_packages.txt')
        .writeAsStringSync(packages.map((p) => '${p['name']}\n').join());
    File('${project.path}/analysis_options.yaml').writeAsStringSync(
      excluding
          ? 'analyzer:\n  exclude:\n${[for (final p in packages)
              if (p['name'] != name) '    - "src/${p['name']}/**"', for (final n in nested) '    - "src/$name/$n/**"', '    - "src/$name/.dart_tool/**"'].join('\n')}\n'
          : '',
    );
    return project;
  }

  // Options enabling a plugin: analyzed with it, by the plugin analyzer, and
  // by `dart analyze` with plugins on.
  final options = File('${dir.path}/analysis_options.yaml');
  final plugins =
      options.existsSync() &&
      RegExp(
        r'^plugins:',
        multiLine: true,
      ).hasMatch(options.readAsStringSync());

  if (plugins && tools.upstreamSdk == null) {
    return (
      name: name,
      differences: const <String>[],
      note:
          'skipped: its options enable an analyzer plugin, which `dart '
          'analyze` runs only with the whole SDK: pass `--upstream-sdk=<dir>`',
    );
  }

  Future<ProcessResult> summaryAnalyzer(List<String> args) {
    final params = File('${work.path}/params-${args.first}')
      ..writeAsStringSync(args.map((a) => '$a\n').join());
    return Process.run(
      plugins && args.first == 'analyze'
          ? tools.pluginAnalyzer
          : tools.summaryAnalyzer,
      ['@${params.path}'],
    );
  }

  final deps = stage('deps', excluding: false);
  final summary = '${work.path}/deps.sum';
  final summarized = await summaryAnalyzer([
    'summarize',
    '--project',
    deps.path,
    '--sdk-summary',
    tools.sdkSummary,
    for (final p in packages)
      if (p['name'] != name) ...['--file', '${deps.path}/src/${p['name']}/lib'],
    '--out',
    summary,
  ]);
  if (summarized.exitCode != 0) {
    return (
      name: name,
      differences: const <String>[],
      note:
          'skipped: its dependencies do not summarize: '
          '${summarized.stdout}${summarized.stderr}',
    );
  }

  final project = stage('project', excluding: true);
  final ownRoot = '${project.path}/src/$name';
  final report = '${work.path}/report.sarif';
  final analyzed = await summaryAnalyzer([
    'analyze',
    '--project',
    project.path,
    '--sdk-summary',
    tools.sdkSummary,
    '--summary',
    summary,
    // The package's own files, and the options governing them: what the
    // report holds, as the aspect names them.
    for (final f in Directory(ownRoot).listSync(recursive: true))
      if (f is File &&
          (f.path.endsWith('.dart') ||
              f.path.endsWith('/analysis_options.yaml')) &&
          !f.path.contains('/.dart_tool/') &&
          !nested.any((n) => f.path.startsWith('$ownRoot/$n/'))) ...[
        f.path.endsWith('.dart') ? '--own' : '--governing-options',
        f.path.substring('${project.path}/src/'.length),
      ],
    '--sdk-version',
    File('${tools.sdk}/version').readAsStringSync().trim(),
    '--report',
    report,
  ]);
  if (analyzed.exitCode != 0) {
    return (
      name: name,
      differences: const <String>[],
      note: 'refused against summaries:\n${analyzed.stdout}${analyzed.stderr}',
    );
  }

  // `dart analyze` over the package itself, each file named as the report
  // names it: by its package and its path in it.
  final roots = {for (final p in packages) root(p): p['name'] as String};
  String named(String file) {
    for (final MapEntry(key: path, value: package) in roots.entries) {
      if (file.startsWith('$path/')) {
        return '$package/${file.substring(path.length + 1)}';
      }
    }
    return file;
  }

  final cache = Directory('${work.path}/cache')..createSync();
  final upstream = await Process.run(
    '${plugins ? tools.upstreamSdk : tools.sdk}/bin/dart',
    [
      'analyze',
      '--format=json',
      if (!plugins) '--no-plugins',
      '--cache=${cache.path}',
      dir.path,
    ],
  );
  final json = (upstream.stdout as String)
      .split('\n')
      .firstWhere((l) => l.startsWith('{'), orElse: () => '');
  if (upstream.exitCode > 3 || json.isEmpty) {
    return (
      name: name,
      differences: const <String>[],
      note: '`dart analyze` failed: ${upstream.stdout}${upstream.stderr}',
    );
  }
  final theirs = jsonDecode(json) as Map<String, Object?>;
  theirs['diagnostics'] = [
    for (final d in theirs['diagnostics'] as List)
      if (!nested.any(
        (n) => ((d as Map)['location'] as Map)['file'].toString().startsWith(
          '${dir.path}/$n/',
        ),
      ))
        d,
  ];
  for (final d in theirs['diagnostics'] as List) {
    for (final l in [
      (d as Map)['location'] as Map,
      for (final c in (d['contextMessages'] as List?) ?? const [])
        (c as Map)['location'] as Map,
    ]) {
      l['file'] = named(l['file'] as String);
    }
  }
  return (
    name: name,
    differences: differences(
      dartAnalyzeJson(readSarif(File(report).readAsStringSync())),
      theirs,
    ),
    note: null,
  );
}
