// The report a `dart_analyze` analysis writes, whichever analyzer ran: what
// `dart analyze --format=json` carries, as SARIF 2.1.0 (OASIS, Errata 01), the
// version GitHub code scanning reads.
//
// Every diagnostic is a result: `ruleId` is its code, `level` its severity
// (`error`, `warning`, `note` for an info), `message` its problem message, and
// its one location a region by line and column (1-based, in UTF-16 code
// units, as the analyzer counts them) and by offset and length. Its context
// messages are its `relatedLocations`, in the analyzer's order, and its
// documentation URL is the `helpUri` of its rule, which a diagnostic of a
// file that is not Dart, documented by none, shares. The analyzer's own rules
// are the `driver`'s, which a result names by `ruleIndex`. Each analyzer
// plugin is a tool component of its own in `tool.extensions`, named for the
// plugin, with its version when known, and holding its rules; a plugin's
// result names its rule by `rule` (`id`, `index`, and the component's
// `index`). `ruleId` is always the bare code `dart analyze` reports, so a
// plugin's code may be a lint's of the analyzer too, in another component.
// What SARIF has no place for,
// the diagnostic's type (`LINT`, `COMPILE_TIME_ERROR`, ...) and its correction
// message, is in the result's `properties`, as `type` and
// `correctionMessage`. A file of the workspace is named by its workspace path,
// relative to `%SRCROOT%`; one outside it (in the SDK, or in a package of
// another repository) by its path below the execution root (`external/...`),
// relative to `EXECROOT`. Results are ordered by file, offset, length, code
// and message, components by name and rules by code, so one set of diagnostics is always written
// to the same bytes.
//
// The same records give the report `dart analyze` prints, which the check
// fails with, and the JSON `dart analyze --format=json` writes.
import 'dart:convert';
import 'dart:io';

/// The workspace, which `%SRCROOT%` names by SARIF's convention.
const srcRoot = '%SRCROOT%';

/// The execution root, for files outside the workspace.
const execRoot = 'EXECROOT';

const _schema =
    'https://docs.oasis-open.org/sarif/sarif/v2.1.0/errata01/os/schemas/'
    'sarif-schema-2.1.0.json';

/// A file, and a region of it.
final class Place {
  Place({
    required this.path,
    required this.base,
    required this.offset,
    required this.length,
    required this.startLine,
    required this.startColumn,
    required this.endLine,
    required this.endColumn,
  });

  /// The file's path, `/`-separated: relative to [base], or absolute when
  /// [base] is null.
  final String path;

  /// [srcRoot], [execRoot], or null.
  final String? base;
  final int offset, length, startLine, startColumn, endLine, endColumn;

  /// [path] as `dart analyze` prints it, with the platform's separators.
  String get display =>
      Platform.isWindows && base != null ? path.replaceAll('/', r'\') : path;
}

/// A context message of a [Finding].
final class Related {
  Related(this.message, this.place);
  final String message;
  final Place place;
}

/// The analyzer plugin that reported a [Finding].
final class Plugin {
  Plugin(this.name, this.version);

  /// The name options enable it by: its package's.
  final String name;

  /// Its package's version, or null when unknown.
  final String? version;
}

/// One diagnostic, as `dart analyze` reports it.
final class Finding {
  Finding({
    required this.code,
    required this.severity,
    required this.type,
    required this.message,
    required this.correction,
    required this.url,
    required this.place,
    required this.related,
    this.plugin,
  });

  /// The diagnostic's code, lower case (`unused_import`).
  final String code;

  /// `ERROR`, `WARNING` or `INFO`, after the options' `errors:` settings.
  final String severity;

  /// The diagnostic's type (`LINT`, `STATIC_WARNING`, ...).
  final String type;
  final String message;
  final String? correction;

  /// Its documentation.
  final String? url;
  final Place place;
  final List<Related> related;

  /// The analyzer plugin that reported it, or null for the analyzer.
  final Plugin? plugin;
}

/// Names files and rewrites messages for the analysis of the staged project
/// at [project]: its sources sit at `src/<workspace path>`, and the rest of
/// what it reads at their paths below the execution root, which holds the
/// project at `bazel-out/...`.
///
/// The analyzer names a file by an absolute path, through the project or not,
/// with symlinks resolved or not: each is tried.
final class Staging {
  factory Staging(String project) {
    final dirs = {
      _slashes(Directory(project).absolute.path),
      _slashes(_resolved(Directory(project).absolute)),
    };
    return Staging._(
      [for (final dir in dirs) '$dir/src/'],
      {
        for (final dir in dirs)
          if (dir.indexOf('/bazel-out/') case final at when at >= 0)
            dir.substring(0, at + 1),
      }.toList(),
    );
  }

  Staging._(this._srcRoots, this._execRoots);

  final List<String> _srcRoots;
  final List<String> _execRoots;

  static String _resolved(Directory dir) {
    try {
      return dir.resolveSymbolicLinksSync();
    } on FileSystemException {
      return dir.path;
    }
  }

  /// The path and base of the file at the absolute [file]: a workspace path
  /// for a source file of the workspace, else its path below the execution
  /// root, or as given for a file outside it.
  ({String path, String? base}) locate(String file) {
    final path = _slashes(file);
    for (final root in _srcRoots) {
      if (path.startsWith(root)) {
        return (path: path.substring(root.length), base: srcRoot);
      }
    }
    for (final root in _execRoots) {
      if (path.startsWith(root)) {
        final below = path.substring(root.length);
        return (
          path: below,
          base: below.startsWith('external/') || below.startsWith('bazel-out/')
              ? execRoot
              : srcRoot,
        );
      }
    }
    // A repository outside the execution root, as the SDK's is.
    if (path.indexOf('/external/') case final at when at >= 0) {
      return (path: path.substring(at + 1), base: execRoot);
    }
    return (path: path, base: null);
  }

  /// [text] with the staged sources' absolute paths, which some messages
  /// quote, as workspace paths.
  String unstage(String text) {
    for (final root in _srcRoots) {
      text = text.replaceAll(root, '');
      if (Platform.isWindows) text = text.replaceAll(_native(root), '');
    }
    return text;
  }
}

String _slashes(String path) => path.replaceAll(r'\', '/');
String _native(String path) => path.replaceAll('/', r'\');

int _rank(String severity) => switch (severity) {
  'ERROR' => 0,
  'WARNING' => 1,
  'INFO' => 2,
  _ => throw FormatException('unknown severity `$severity`'),
};

String _level(String severity) => switch (severity) {
  'ERROR' => 'error',
  'WARNING' => 'warning',
  'INFO' => 'note',
  _ => throw FormatException('unknown severity `$severity`'),
};

String _severity(String level) => switch (level) {
  'error' => 'ERROR',
  'warning' => 'WARNING',
  'note' => 'INFO',
  _ => throw FormatException('unknown level `$level`'),
};

int _bySarifOrder(Finding a, Finding b) {
  for (final c in [
    a.place.path.compareTo(b.place.path),
    (a.place.base ?? '').compareTo(b.place.base ?? ''),
    a.place.offset - b.place.offset,
    a.place.length - b.place.length,
    a.code.compareTo(b.code),
    (a.plugin?.name ?? '').compareTo(b.plugin?.name ?? ''),
    a.message.compareTo(b.message),
  ]) {
    if (c != 0) return c;
  }
  return 0;
}

/// [findings] as a SARIF log of `dart analyze` of the Dart SDK [version].
String writeSarif(List<Finding> findings, {required String version}) {
  final sorted = [...findings]..sort(_bySarifOrder);
  final urls = <String, String?>{};
  final plugins = <String, Plugin>{};
  final pluginRules = <String, Set<String>>{};
  for (final f in sorted) {
    if (f.plugin case final plugin?) {
      if (plugins[plugin.name] case final known?
          when known.version != plugin.version) {
        throw StateError(
          'the analyzer plugin `${plugin.name}` is both ${known.version} '
          'and ${plugin.version}',
        );
      }
      plugins[plugin.name] = plugin;
      (pluginRules[plugin.name] ??= {}).add(f.code);
      continue;
    }
    // The server documents a diagnostic only in a Dart file, so one code
    // may come with its documentation and without it.
    final url = urls[f.code];
    if (url != null && f.url != null && url != f.url) {
      throw StateError('`${f.code}` is documented at both $url and ${f.url}');
    }
    urls[f.code] = url ?? f.url;
  }
  final rules = urls.keys.toList()..sort();
  final index = {for (final (i, id) in rules.indexed) id: i};
  final components = plugins.keys.toList()..sort();
  final component = {for (final (i, name) in components.indexed) name: i};
  final componentRules = {
    for (final name in components) name: pluginRules[name]!.toList()..sort(),
  };
  Map<String, Object?> location(Place place) => {
    'artifactLocation': {
      'uri': Uri(path: place.path).toString(),
      'uriBaseId': ?place.base,
    },
    'region': {
      'startLine': place.startLine,
      'startColumn': place.startColumn,
      'endLine': place.endLine,
      'endColumn': place.endColumn,
      'charOffset': place.offset,
      'charLength': place.length,
    },
  };
  final log = {
    r'$schema': _schema,
    'version': '2.1.0',
    'runs': [
      {
        'tool': {
          'driver': {
            'name': 'dart analyze',
            'version': version,
            'informationUri': 'https://dart.dev/tools/dart-analyze',
            'rules': [
              for (final id in rules) {'id': id, 'helpUri': ?urls[id]},
            ],
          },
          if (components.isNotEmpty)
            'extensions': [
              for (final name in components)
                {
                  'name': name,
                  'version': ?plugins[name]!.version,
                  'rules': [
                    for (final id in componentRules[name]!) {'id': id},
                  ],
                },
            ],
        },
        'columnKind': 'utf16CodeUnits',
        'results': [
          for (final f in sorted)
            {
              'ruleId': f.code,
              if (f.plugin case final plugin?)
                'rule': {
                  'id': f.code,
                  'index': componentRules[plugin.name]!.indexOf(f.code),
                  'toolComponent': {'index': component[plugin.name]},
                }
              else
                'ruleIndex': index[f.code],
              'level': _level(f.severity),
              'message': {'text': f.message},
              'locations': [
                {'physicalLocation': location(f.place)},
              ],
              if (f.related.isNotEmpty)
                'relatedLocations': [
                  for (final (i, r) in f.related.indexed)
                    {
                      'id': i,
                      'physicalLocation': location(r.place),
                      'message': {'text': r.message},
                    },
                ],
              'properties': {
                'type': f.type,
                'correctionMessage': ?f.correction,
              },
            },
        ],
      },
    ],
  };
  return '${const JsonEncoder.withIndent('  ').convert(log)}\n';
}

/// The findings of a SARIF log [writeSarif] wrote.
List<Finding> readSarif(String text) {
  final log = jsonDecode(text) as Map<String, Object?>;
  if (log['version'] != '2.1.0') {
    throw FormatException('not a SARIF 2.1.0 log: ${log['version']}');
  }
  final run = (log['runs'] as List).single as Map<String, Object?>;
  final driver = (run['tool'] as Map)['driver'] as Map<String, Object?>;
  final rules = [
    for (final rule in driver['rules'] as List)
      (rule as Map).cast<String, Object?>(),
  ];
  final extensions = [
    for (final e in ((run['tool'] as Map)['extensions'] as List?) ?? const [])
      (e as Map).cast<String, Object?>(),
  ];

  /// The rule of the result [r], and the plugin of its component, if any.
  (Map<String, Object?>, Plugin?) ruleOf(Map<String, Object?> r) {
    final reference = (r['rule'] as Map?)?.cast<String, Object?>();
    if (reference == null) return (rules[r['ruleIndex'] as int], null);
    final e = extensions[((reference['toolComponent'] as Map)['index']) as int];
    return (
      ((e['rules'] as List)[reference['index'] as int] as Map)
          .cast<String, Object?>(),
      Plugin(e['name'] as String, e['version'] as String?),
    );
  }

  Place place(Map<String, Object?> physical) {
    final artifact = (physical['artifactLocation'] as Map)
        .cast<String, Object?>();
    final region = (physical['region'] as Map).cast<String, Object?>();
    return Place(
      path: Uri.decodeFull(Uri.parse(artifact['uri'] as String).path),
      base: artifact['uriBaseId'] as String?,
      offset: region['charOffset'] as int,
      length: region['charLength'] as int,
      startLine: region['startLine'] as int,
      startColumn: region['startColumn'] as int,
      endLine: region['endLine'] as int,
      endColumn: region['endColumn'] as int,
    );
  }

  return [
    for (final result in run['results'] as List)
      if (result case final Map<String, Object?> r)
        if (ruleOf(r) case (final rule, final plugin))
          Finding(
            code: r['ruleId'] as String,
            severity: _severity(r['level'] as String),
            type: (r['properties'] as Map)['type'] as String,
            message: (r['message'] as Map)['text'] as String,
            correction:
                (r['properties'] as Map)['correctionMessage'] as String?,
            url: rule['helpUri'] as String?,
            plugin: plugin,
            place: place(
              ((r['locations'] as List).single as Map)['physicalLocation']
                  as Map<String, Object?>,
            ),
            related: [
              for (final related
                  in (r['relatedLocations'] as List?) ?? const [])
                if (related case final Map<String, Object?> l)
                  Related(
                    (l['message'] as Map)['text'] as String,
                    place(l['physicalLocation'] as Map<String, Object?>),
                  ),
            ],
          ),
  ];
}

/// `dart analyze`'s exit code for [findings]: 3 for an error, 2 for a
/// warning, 1 for an info under [fatalInfos], else 0.
int analyzeExitCode(List<Finding> findings, {required bool fatalInfos}) {
  final severities = {for (final f in findings) f.severity};
  if (severities.contains('ERROR')) return 3;
  if (severities.contains('WARNING')) return 2;
  if (fatalInfos && severities.contains('INFO')) return 1;
  return 0;
}

int _byReportOrder(Finding a, Finding b) {
  for (final c in [
    _rank(a.severity) - _rank(b.severity),
    a.place.display.compareTo(b.place.display),
    a.place.offset - b.place.offset,
    a.message.compareTo(b.message),
  ]) {
    if (c != 0) return c;
  }
  return 0;
}

/// [findings] as `dart analyze` prints them, without a terminal: errors in
/// `pubspec.yaml` and `analysis_options.yaml` first, as possible causes of
/// the rest; each with its context messages.
String report(List<Finding> findings) {
  if (findings.isEmpty) return 'No issues found!\n';
  bool priority(Finding f) =>
      f.severity == 'ERROR' &&
      const {
        'pubspec.yaml',
        'analysis_options.yaml',
      }.contains(f.place.path.split('/').last);
  final first = findings.where(priority).toList()..sort(_byReportOrder);
  final rest = findings.where((f) => !priority(f)).toList()
    ..sort(_byReportOrder);
  final out = StringBuffer();

  void emit(List<Finding> group) {
    out.writeln();
    for (final f in group) {
      final message = f.correction == null
          ? f.message
          : '${f.message} ${f.correction}';
      out.writeln(
        '${f.severity.toLowerCase().padLeft(7)} - '
        '${f.place.display}:${f.place.startLine}:${f.place.startColumn} - '
        '$message - ${f.code}',
      );
      for (final r in f.related) {
        var text = r.message;
        while (text.endsWith('.')) {
          text = text.substring(0, text.length - 1);
        }
        out.writeln(
          '${' ' * 10} - $text at ${r.place.display}:'
          '${r.place.startLine}:${r.place.startColumn}.',
        );
      }
    }
    out.writeln();
  }

  if (first.isNotEmpty) {
    out.writeln();
    out.writeln(
      "Errors were found in 'pubspec.yaml' and/or 'analysis_options.yaml' "
      'which might result in either invalid diagnostics being produced or '
      'valid diagnostics being missed.',
    );
    emit(first);
    if (rest.isNotEmpty) out.writeln('Errors in remaining files.');
  }
  if (rest.isNotEmpty) emit(rest);
  final count = findings.length;
  out.writeln('$count ${count == 1 ? 'issue' : 'issues'} found.');
  return out.toString();
}

/// [findings] as `dart analyze --format=json` writes them, in its order, each
/// file named by its [Place.path].
///
/// A context message's `offset` is its true offset, where `dart analyze`
/// writes 0: it looks the file up by its `file:` URI rather than its path.
Map<String, Object?> dartAnalyzeJson(List<Finding> findings) {
  int byJsonOrder(Finding a, Finding b) {
    for (final c in [
      _rank(a.severity) - _rank(b.severity),
      a.place.path.compareTo(b.place.path),
      a.place.startLine - b.place.startLine,
      a.place.startColumn - b.place.startColumn,
      a.message.compareTo(b.message),
    ]) {
      if (c != 0) return c;
    }
    return 0;
  }

  Map<String, Object?> location(Place place) => {
    'file': place.path,
    'range': {
      'start': {
        'offset': place.offset,
        'line': place.startLine,
        'column': place.startColumn,
      },
      'end': {
        'offset': place.offset + place.length,
        'line': place.endLine,
        'column': place.endColumn,
      },
    },
  };
  return {
    'version': 1,
    'diagnostics': [
      for (final f in [...findings]..sort(byJsonOrder))
        {
          'code': f.code,
          'severity': f.severity,
          'type': f.type,
          'location': location(f.place),
          'problemMessage': f.message,
          'correctionMessage': ?f.correction,
          if (f.related.isNotEmpty)
            'contextMessages': [
              for (final r in f.related)
                {'location': location(r.place), 'message': r.message},
            ],
          'documentation': ?f.url,
        },
    ],
  };
}

/// The start of each line of [content], as the analyzer's `LineInfo` finds
/// them: after `\n`, `\r\n` or a lone `\r`.
List<int> lineStarts(String content) {
  final starts = [0];
  for (var i = 0; i < content.length; i++) {
    final c = content.codeUnitAt(i);
    if (c == 0x0D) {
      if (i + 1 < content.length && content.codeUnitAt(i + 1) == 0x0A) i++;
      starts.add(i + 1);
    } else if (c == 0x0A) {
      starts.add(i + 1);
    }
  }
  return starts;
}
