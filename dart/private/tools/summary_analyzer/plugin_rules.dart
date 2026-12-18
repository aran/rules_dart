// Runs the rules of analyzer plugins compiled into the summary analyzer over
// a resolved library, as the analysis server's plugin isolate does
// (`analysis_server_plugin`'s `PluginServer`): each plugin the library's
// options enable, with the rules its `diagnostics:` settings enable, visiting
// every unit of the library the context analyzes, then `afterLibrary`. A
// diagnostic an `// ignore: <plugin>/<code>` comment names is dropped; the
// rest are reported as the server reports a plugin's diagnostics: the code's
// name, its `diagnostics:` severity or else its own, type `STATIC_WARNING`
// and no documentation. A diagnostic belongs to the plugin whose rule
// reported it, whether or not the rule declares its code. An undeclared code
// is an info, as the server has it; unlike the server, an ignore comment
// naming the plugin drops it.
//
// Each plugin registers into a registry of its own, never into the analyzer's
// global one: there its rules would be the analyzer's own lints, which the
// options' `linter:` section could enable. Its fixes and assists are not
// kept: analysis reports, and does not fix.
import 'dart:async';

import 'package:analysis_server_plugin/src/correction/fix_generators.dart';
import 'package:analysis_server_plugin/plugin.dart' as plugin_api;
import 'package:analysis_server_plugin/registry.dart';
import 'package:analyzer/analysis_rule/rule_context.dart';
import 'package:analyzer/dart/analysis/analysis_context.dart';
import 'package:analyzer/dart/analysis/results.dart';
import 'package:analyzer/diagnostic/diagnostic.dart';
import 'package:analyzer/error/error.dart';
import 'package:analyzer/error/listener.dart';
import 'package:analyzer/source/line_info.dart';
import 'package:analyzer/src/analysis_options/analysis_options.dart';
import 'package:analyzer/src/analysis_rule/rule_context.dart';
import 'package:analyzer/src/dart/element/element.dart';
import 'package:analyzer/src/dart/element/type_system.dart';
import 'package:analyzer/src/ignore_comments/ignore_info.dart';
import 'package:analyzer/src/lint/config.dart';
import 'package:analyzer/src/lint/linter_visitor.dart';
import 'package:analyzer/src/lint/registry.dart';

import 'library_plugins.dart';
import 'report.dart';
import 'sarif.dart' show Plugin;

/// The plugins of a program, by name.
final class PluginRules implements LibraryPlugins {
  PluginRules._(this._registries, this._versions);

  final Map<String, _Registry> _registries;
  final Map<String, String> _versions;

  /// Registers each of [plugins], keyed by the name options enable it by,
  /// and starts them, as the server's plugin isolate does. [versions] has the
  /// version of each plugin's package that has one.
  static Future<PluginRules> start(
    Map<String, plugin_api.Plugin> plugins,
    Map<String, String> versions,
  ) async {
    final registries = <String, _Registry>{};
    for (final MapEntry(key: name, value: plugin) in plugins.entries) {
      final registry = registries[name.toLowerCase()] = _Registry();
      await plugin.register(registry);
    }
    await Future.wait(
      plugins.values.map((p) => p.start()).whereType<Future<Object?>>(),
    );
    return PluginRules._(registries, versions);
  }

  @override
  Set<String> get names => _registries.keys.toSet();

  @override
  Future<List<Reported>> diagnose(
    AnalysisContext context,
    String path,
    Set<String> checked,
  ) async {
    final options = context.getAnalysisOptionsForFile(
      context.currentSession.resourceProvider.getFile(path),
    ) as AnalysisOptionsImpl;
    final configurations = [
      for (final c in options.pluginConfigurations)
        if (c.isEnabled) c,
    ];
    if (configurations.isEmpty) return const [];
    final library = await context.currentSession.getResolvedLibrary(path);
    if (library is! ResolvedLibraryResult) {
      throw StateError('the analyzer did not resolve $path: $library');
    }

    final units = <RuleContextUnit>[];
    final listeners = <RuleContextUnit, RecordingDiagnosticListener>{};
    final lineInfos = <RuleContextUnit, LineInfo>{};
    RuleContextUnit? defining;
    final definingFragment =
        (library.element as LibraryElementImpl).firstFragment;
    for (final unit in library.units) {
      final listener = RecordingDiagnosticListener();
      final contextUnit = RuleContextUnit(
        file: unit.file,
        content: unit.content,
        diagnosticReporter: DiagnosticReporter(
          listener,
          unit.libraryElement.firstFragment.source,
        ),
        unit: unit.unit,
      );
      units.add(contextUnit);
      listeners[contextUnit] = listener;
      lineInfos[contextUnit] = unit.lineInfo;
      if (unit.unit.declaredFragment == definingFragment) {
        defining = contextUnit;
      }
    }
    defining ??= units.first;
    final ruleContext = RuleContextWithResolvedResults(
      units,
      defining,
      library.element.typeProvider,
      library.element.typeSystem as TypeSystemImpl,
      context.contextRoot.workspace.findPackageFor(path),
    );

    // The plugin that reported each diagnostic of a unit, by its index among
    // the unit's: a rule may report a code it does not declare.
    final reportedBy = {for (final unit in units) unit: <String>[]};
    final severityOf = <DiagnosticCode, DiagnosticSeverity>{};
    for (final configuration in configurations) {
      final registry = _registries[configuration.name.toLowerCase()];
      if (registry == null) {
        throw StateError(
          'the options of $path enable the analyzer plugin '
          '`${configuration.name}`, which this analysis does not run',
        );
      }
      final rules = registry.enabled({
        for (final MapEntry(:key, :value)
            in configuration.diagnosticConfigs.entries)
          key.toLowerCase(): value,
      });
      for (final code in rules.expand((r) => r.diagnosticCodes)) {
        severityOf.putIfAbsent(code, () => _severity(configuration, code));
      }
      final visitors = RuleVisitorRegistryImpl(enableTiming: false);
      try {
        for (final rule in rules) {
          rule.registerNodeProcessors(visitors, ruleContext);
        }
        for (final unit in units) {
          if (!context.contextRoot.isAnalyzed(unit.file.path)) continue;
          for (final rule in rules) {
            rule.reporter = unit.diagnosticReporter;
          }
          ruleContext.currentUnit = unit;
          unit.unit.accept(
            AnalysisRuleVisitor(visitors, shouldPropagateExceptions: true),
          );
        }
        ruleContext.currentUnit = ruleContext.definingUnit;
        AnalysisRuleVisitor(
          visitors,
          shouldPropagateExceptions: true,
        ).afterLibrary();
      } catch (e, stack) {
        throw PluginCrash(configuration.name, path, e, stack);
      }
      for (final unit in units) {
        final by = reportedBy[unit]!;
        final count = listeners[unit]!.diagnostics.length;
        by.addAll(List.filled(count - by.length, configuration.name));
      }
    }

    final reported = <Reported>[];
    for (final unit in units) {
      if (!checked.contains(unit.file.path)) continue;
      final ignores = IgnoreInfo.forDart(unit.unit, unit.content);
      final lineInfo = lineInfos[unit]!;
      for (final (i, d) in listeners[unit]!.diagnostics.indexed) {
        final plugin = reportedBy[unit]![i];
        if (ignores.ignored(d, pluginName: plugin)) continue;
        reported.add(
          Reported(
            severity: severityOf[d.diagnosticCode] ?? DiagnosticSeverity.INFO,
            code: d.diagnosticCode.lowerCaseName,
            type: 'STATIC_WARNING',
            span: _span(lineInfo, unit.file.path, d.offset, d.length),
            message: d.message,
            correction: d.correctionMessage,
            url: null,
            plugin: Plugin(plugin, _versions[plugin]),
            context: [
              for (final m in d.contextMessages)
                if (_lineInfo(context, m, unit.file.path, lineInfo)
                    case final li?)
                  if (m.offset >= 0)
                    Context(
                      m.messageText(includeUrl: true),
                      _span(li, m.filePath, m.offset, m.length),
                    ),
            ],
          ),
        );
      }
    }
    return reported;
  }
}

/// The severity the server gives [code] of [configuration]'s plugin: its
/// `diagnostics:` setting, or else the code's own.
DiagnosticSeverity _severity(
  PluginConfiguration configuration,
  DiagnosticCode code,
) {
  final configured = configuration.diagnosticConfigs[code.lowerCaseName];
  return switch (configured?.severity) {
    ConfiguredSeverity.error => DiagnosticSeverity.ERROR,
    ConfiguredSeverity.warning => DiagnosticSeverity.WARNING,
    ConfiguredSeverity.info => DiagnosticSeverity.INFO,
    _ => code.severity,
  };
}

LineInfo? _lineInfo(
  AnalysisContext context,
  DiagnosticMessage message,
  String path,
  LineInfo lineInfo,
) {
  if (message.filePath == path) return lineInfo;
  final file = context.currentSession.getFile(message.filePath);
  return file is FileResult ? file.lineInfo : null;
}

Span _span(LineInfo lines, String file, int offset, int length) {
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

/// A plugin's rules, apart from the analyzer's global registry.
final class _Registry extends PluginRegistry with RegistryMixin {
  @override
  final Map<String, AbstractAnalysisRule> warningRules = {};

  @override
  final Map<String, AbstractAnalysisRule> lintRules = {};

  @override
  final Map<String, DiagnosticCode> codeMap = {};

  @override
  void registerAssist(ProducerGenerator generator) {}

  @override
  void registerFixForRule(DiagnosticCode code, ProducerGenerator generator) {}
}
