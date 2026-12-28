// `analyze`: what `dart analyze --fatal-infos <project>` reports, with every
// dependency read from its summary, and a refusal wherever summaries are known
// to change the answer.
import 'dart:io';

import 'package:analyzer/dart/analysis/results.dart';
import 'package:analyzer/diagnostic/diagnostic.dart';
import 'package:analyzer/error/error.dart';
import 'package:analyzer/file_system/physical_file_system.dart';
import 'package:analyzer/source/error_processor.dart';
import 'package:analyzer/source/file_source.dart';
import 'package:analyzer/source/line_info.dart';
import 'package:analyzer/src/analysis_options/analysis_options_parser.dart';
import 'package:analyzer/src/dart/analysis/analysis_context_collection.dart';
import 'package:analyzer/src/dart/analysis/byte_store.dart';
import 'package:analyzer/src/dart/analysis/driver_based_analysis_context.dart';
import 'package:analyzer/src/generated/engine.dart';
import 'package:analyzer/src/lint/registry.dart';
import 'package:analyzer/src/manifest/manifest_validator.dart';
import 'package:analyzer/src/pubspec/pubspec_validator.dart';
import 'package:analyzer/src/summary/package_bundle_reader.dart';
import 'package:analyzer/src/util/file_paths.dart' as file_paths;
import 'package:analyzer/src/workspace/pub.dart';
import 'package:linter/src/rules.dart';
import 'package:path/path.dart' as p;
import 'package:yaml/yaml.dart';

import 'args.dart';
import 'context.dart';
import 'doc_imports.dart';
import 'guards.dart';
import 'library_plugins.dart';
import 'plugins.dart';
import 'relative_imports.dart';
import 'report.dart';
import 'sarif.dart';

var _rulesRegistered = false;

/// Analyzes `--project`, writing what it finds to `--report`
/// (`sarif.dart`), with what [plugins] report: fails only where the report
/// could not be trusted.
Future<Result> analyze(Args args, {LibraryPlugins? plugins}) async {
  final project = args.one('project');
  final reportPath = args.one('report');
  final version = args.one('sdk-version');
  if (pluginRefusal(
        project,
        args.all('governing-options'),
        supplied: plugins?.names ?? const {},
      )
      case final r?) {
    return (exitCode: 4, output: r);
  }
  if (!_rulesRegistered) {
    registerLintRules();
    Registry.ruleRegistry.registerLintRule(
      PreferRelativeImportsAcrossTargets(),
    );
    _rulesRegistered = true;
  }
  final exceptions = ExceptionRecorder();
  final previous = AnalysisEngine.instance.instrumentationService;
  AnalysisEngine.instance.instrumentationService = exceptions;
  final collection = newCollection(args);
  final diagnostics = <Reported>[];
  final pluginDiagnostics = <Reported>[];
  final refusals = <String>[];
  final checked = _checked(args, project);
  try {
    for (final context in collection.contexts) {
      final libraries = await _analyzeContext(
        context,
        checked,
        diagnostics,
        refusals,
      );
      if (plugins != null) {
        await _diagnose(
          plugins,
          context,
          libraries,
          checked,
          pluginDiagnostics,
          refusals,
        );
      }
    }
  } catch (e, stack) {
    refusals.add(crashed(e, stack));
  } finally {
    AnalysisEngine.instance.instrumentationService = previous;
    await collection.dispose();
  }
  refusals.addAll(exceptions.refusals);

  final staging = Staging(project);
  final found = findings([
    ...withoutUnresolvedDocImports(
      diagnostics,
      project: project,
      code: (d) => d.code,
      file: (d) => d.file,
      message: (d) => d.message,
      line: (d) => d.line,
      column: (d) => d.column,
    ),
    ...pluginDiagnostics,
  ], staging);
  if (refusals.isNotEmpty) {
    // What it found besides, which the refusals leave in doubt.
    final out = StringBuffer(found.isEmpty ? '' : '${report(found)}\n');
    for (final r in refusals) {
      out.writeln(r);
    }
    out.write(turnOff);
    return (exitCode: 4, output: staging.unstage(out.toString()));
  }
  File(reportPath).writeAsStringSync(writeSarif(found, version: version));
  return (exitCode: 0, output: '');
}

/// The files an analysis checks, by the absolute paths the analyzer gives
/// them: the project's own files (`--own`) and the options governing
/// them (`--governing-options`). A legacy plugin's options make an analysis
/// context the staged exclusions do not reach, of files that are not this
/// target's.
Set<String> _checked(Args args, String project) {
  if (args.all('own').isEmpty) throw ArgsException('give `--own`');
  final staged = StagedProject(project);
  return {
    for (final path in [...args.all('own'), ...args.all('governing-options')])
      staged.pathOf(path),
  };
}

/// Adds what [plugins] report on each of [libraries] to [out], or a refusal
/// for a plugin that crashed.
Future<void> _diagnose(
  LibraryPlugins plugins,
  DriverBasedAnalysisContext context,
  List<String> libraries,
  Set<String> checked,
  List<Reported> out,
  List<String> refusals,
) async {
  for (final library in libraries) {
    try {
      out.addAll(await plugins.diagnose(context, library, checked));
    } on PluginCrash catch (e) {
      refusals.add('$e');
    } catch (e, stack) {
      refusals.add(crashed(e, stack, path: library));
    }
  }
}

/// What [plugins] alone report on `--project`'s own files (`--own`), every
/// dependency analyzed from its source with the SDK at `--sdk`, written to
/// `--report`: for an analysis whose analyzer, the analysis server, runs no
/// plugin. Fails only where the report could not be trusted.
Future<Result> analyzePlugins(Args args, LibraryPlugins plugins) async {
  final project = args.one('project');
  final sdk = args.one('sdk');
  final version = args.one('sdk-version');
  if (sdkMismatch(sdk, version) case final mismatch?) {
    return (exitCode: 4, output: mismatch);
  }
  final exceptions = ExceptionRecorder();
  final previous = AnalysisEngine.instance.instrumentationService;
  AnalysisEngine.instance.instrumentationService = exceptions;
  final checked = _checked(args, project);
  final collection = AnalysisContextCollectionImpl(
    includedPaths: [p.normalize(p.absolute(project))],
    sdkPath: sdk,
    byteStore: MemoryByteStore(),
    resourceProvider: PhysicalResourceProvider.INSTANCE,
  );
  final diagnostics = <Reported>[];
  final refusals = <String>[];
  try {
    for (final context in collection.contexts) {
      final libraries = <String>[];
      for (final path in context.contextRoot.analyzedFiles().toList()..sort()) {
        if (!checked.contains(path) || !file_paths.isDart(p.context, path)) {
          continue;
        }
        final file = context.currentSession.getFile(path);
        if (file is FileResult && !file.isLibrary) continue;
        libraries.add(path);
      }
      await _diagnose(
        plugins,
        context,
        libraries,
        checked,
        diagnostics,
        refusals,
      );
    }
  } catch (e, stack) {
    refusals.add(crashed(e, stack));
  } finally {
    AnalysisEngine.instance.instrumentationService = previous;
    await collection.dispose();
  }
  refusals.addAll(exceptions.refusals);
  final staging = Staging(project);
  if (refusals.isNotEmpty) {
    return (exitCode: 4, output: staging.unstage('${refusals.join('\n')}\n'));
  }
  File(args.one('report')).writeAsStringSync(
    writeSarif(findings(diagnostics, staging), version: version),
  );
  return (exitCode: 0, output: '');
}

/// Checks that the options files `--listed-options` names (each the
/// workspace path of one staged at `<--project>/src/<path>`) enable, in a top-level
/// `plugins:` section, every plugin of [supplied] and no other, and writes
/// `--stamp`: the `dart_analysis_config` `--config` supplies a plugin for the
/// options that enable it, and only for them.
Result checkPlugins(Args args, Set<String> supplied) {
  final config = args.one('config');
  final enabled = enabledPlugins(
    args.one('project'),
    args.all('listed-options'),
  );
  final problems = <String>[];
  final named = <String>{};
  for (final MapEntry(key: path, value: plugins) in enabled.entries) {
    named.addAll(plugins.current.keys);
    for (final name in plugins.current.keys) {
      if (!supplied.contains(name)) {
        problems.add(
          '$path enables the analyzer plugin `$name` (`plugins:`), which '
          '$config does not supply. Add the library of its package (its '
          '`lib/main.dart`) to that config\'s `plugins`, or remove the plugin '
          'from the options.',
        );
      }
    }
  }
  for (final name in supplied.difference(named).toList()..sort()) {
    problems.add(
      '$config supplies the analyzer plugin `$name`, which no options file '
      'it lists enables. Enable it in a top-level `plugins:` section of the '
      'options of the files it should check, or remove it from `plugins`.',
    );
  }
  if (problems.isNotEmpty) {
    return (exitCode: 4, output: '${problems.join('\n')}\n');
  }
  File(args.one('stamp')).writeAsStringSync('');
  return (exitCode: 0, output: '');
}

/// Analyzes the files of [context] among [checked] into [diagnostics],
/// adding to [refusals] what makes the answer untrustworthy; returns the
/// libraries among them (not their parts).
Future<List<String>> _analyzeContext(
  DriverBasedAnalysisContext context,
  Set<String> checked,
  List<Reported> diagnostics,
  List<String> refusals,
) async {
  final driver = context.driver;
  final rp = PhysicalResourceProvider.INSTANCE;
  final parseSession = AnalysisOptionsParseSession();
  final libraries = <String>[];
  for (final path in context.contextRoot.analyzedFiles().toList()..sort()) {
    if (!checked.contains(path)) continue;
    if (file_paths.isAnalysisOptionsYaml(p.context, path)) {
      final package = context.contextRoot.workspace.findPackageFor(path);
      final r = parseSession.parse(
        sourceFactory: driver.sourceFactory,
        contextRoot: context.contextRoot.root,
        file: rp.getFile(path),
        sdkVersionConstraint: package is PubPackage
            ? package.sdkVersionConstraint
            : null,
      );
      final content = r.content;
      if (content != null) {
        convert(
          diagnostics,
          r.diagnostics,
          content.lineInfo,
          r.analysisOptions,
        );
      }
    } else if (file_paths.isAndroidManifestXml(p.context, path)) {
      final file = rp.getFile(path);
      final content = file.readAsStringSync();
      final options = driver.getAnalysisOptionsForFile(file);
      convert(
        diagnostics,
        ManifestValidator(FileSource(file))
            .validate(content, options.chromeOsManifestChecks),
        LineInfo.fromContent(content),
        options,
      );
    } else if (file_paths.isPubspecYaml(p.context, path)) {
      final file = rp.getFile(path);
      final content = file.readAsStringSync();
      var node = loadYamlNode(content, sourceUrl: file.toUri());
      if (node is! YamlMap) node = YamlMap();
      final options = driver.getAnalysisOptionsForFile(file);
      convert(
        diagnostics,
        validatePubspec(
          contents: node,
          source: FileSource(file),
          provider: rp,
          analysisOptions: options,
        ),
        LineInfo.fromContent(content),
        options,
      );
    } else if (file_paths.isDart(p.context, path)) {
      final SomeErrorsResult result;
      try {
        result = await context.currentSession.getErrors(path);
      } catch (e, stack) {
        // One library's crash costs that library alone.
        refusals.add(
          notPromotedCrash(path, stack) ?? crashed(e, stack, path: path),
        );
        continue;
      }
      if (result is! ErrorsResult) {
        final uri = driver.sourceFactory.pathToUri(path);
        // With `/` on Windows too, which `Staging.unstage` turns into the
        // workspace path.
        final named = path.replaceAll(r'\', '/');
        refusals.add(
          uri != null && driver.sourceFactory.forUri2(uri) is InSummarySource
              ? '$named is $uri, a library the summary of a dependency holds, '
                    'so the analyzer reads it from that summary and cannot '
                    'check the file here. The target whose summary holds it '
                    'checks it: list it among that target\'s files only.'
              : 'the analyzer gave no diagnostics for $named ($result).',
        );
        continue;
      }
      final options = context.getAnalysisOptionsForFile(result.file);
      convert(
        diagnostics,
        result.diagnostics,
        result.lineInfo,
        options,
        result: result,
      );
      if (!result.isPart) libraries.add(path);
    }
  }
  final fixData = File(
    p.join(context.contextRoot.root.path, 'lib', file_paths.fixDataYaml),
  );
  if (fixData.existsSync()) {
    refusals.add(
      '${fixData.path}: data-driven fixes are validated by the analysis '
      'server alone, which cannot read summaries.',
    );
  }
  refusals.addAll(await summaryLosses(context, libraries, diagnostics));
  return libraries;
}

/// What an analyzer crash leaves: no diagnostics for its library at all.
/// [path] is the file it was analyzing, when known.
String crashed(Object e, StackTrace stack, {String? path}) =>
    'The analyzer crashed${path == null ? '' : ' on $path'}, so the library '
    'it was analyzing has no diagnostics: $e\n'
    '${stack.toString().split('\n').take(8).join('\n')}';

/// The severity a processor gives [d] under [options], or the code's own.
DiagnosticSeverity? severityOf(AnalysisOptions? options, Diagnostic d) {
  final processor = ErrorProcessor.getProcessor(options, d);
  if (processor != null) return processor.severity;
  return d.diagnosticCode.severity;
}

/// Adds [diagnostics] to [out] as `dart analyze` keeps them: processors
/// applied, ignored ones and TODOs dropped.
void convert(
  List<Reported> out,
  List<Diagnostic> diagnostics,
  LineInfo lineInfo,
  AnalysisOptions? options, {
  ErrorsResult? result,
}) {
  Span span(LineInfo lines, String file, int offset, int length) {
    final start = lines.getLocation(offset);
    final end = lines.getLocation(offset + length);
    return Span(
      file: file,
      offset: offset,
      length: length,
      line: start.lineNumber,
      column: start.columnNumber,
      endLine: end.lineNumber,
      endColumn: end.columnNumber,
    );
  }

  for (final d in diagnostics) {
    final severity = severityOf(options, d);
    if (severity == null) continue;
    final code = d.diagnosticCode;
    if (code.type == DiagnosticType.TODO &&
        severity == DiagnosticSeverity.INFO) {
      continue;
    }
    final context = <Context>[];
    for (final m in d.contextMessages) {
      LineInfo? li;
      if (result == null) {
        li = lineInfo;
      } else if (m.filePath == result.path) {
        li = result.lineInfo;
      } else {
        final fr = result.session.getFile(m.filePath);
        if (fr is FileResult) li = fr.lineInfo;
      }
      // The server drops a message it cannot place, as here.
      if (li == null || m.offset < 0) continue;
      context.add(
        Context(
          m.messageText(includeUrl: true),
          span(li, m.filePath, m.offset, m.length),
        ),
      );
    }
    out.add(
      Reported(
        severity: severity,
        code: code.lowerCaseName,
        type: code.type.name,
        span: span(lineInfo, d.source.fullName, d.offset, d.length),
        message: d.message,
        correction: d.correctionMessage,
        // Only a Dart file's diagnostics carry their documentation: the
        // server converts the others with `AnalyzerConverter`, which leaves
        // it out.
        url: result == null ? null : code.url,
        context: context,
      ),
    );
  }
}
