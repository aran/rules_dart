// Analyzer plugins in analysis options, which analysis runs only when the
// build supplies them, whichever analyzer runs.
//
// A plugin adds diagnostics of its own, so an analysis that does not run it
// reports less than the options ask for. A legacy plugin (`analyzer:
// plugins:`) is fetched with `pub` and run as a program of its own, neither of
// which a build action may do, so options enabling one are refused. A plugin
// of the top-level `plugins:` section runs only when the
// `dart_analysis_config` supplies its library (`plugins`), compiled into the
// analysis: options enabling any other are refused. The analysis server is
// always started with plugins off.
//
// Plugins are read as the analyzer reads them from an options file and what
// it includes, in the order it applies them: each `include:` in turn, then the
// file itself. A legacy plugin is enabled by any file of that chain naming
// one; a later `plugins:` section that is not a map clears the plugins
// (top-level `plugins:`) its includes enabled. This reads YAML alone, so that
// every analyzer refuses alike: the analysis server's path has no
// `package:analyzer` to ask.
import 'dart:convert';
import 'dart:io';

import 'package:yaml/yaml.dart';

/// How to supply a plugin, for a refusal of one the build does not supply.
const _supply =
    'Supply it: add the library of its package (its `lib/main.dart`) to the '
    '`plugins` of the `dart_analysis_config` that '
    '`--@rules_dart//dart:analysis_config` names. ';

/// Why analysis of [project] cannot run: an options file among [governing]
/// (each the workspace path of an options file staged at
/// `<project>/src/<path>`, governing a file analysis checks) enables a legacy
/// analyzer plugin, or a plugin not among [supplied], those the analysis
/// runs. Null when none does.
String? pluginRefusal(
  String project,
  List<String> governing, {
  Set<String> supplied = const {},
}) {
  final enabled = enabledPlugins(project, governing);
  final refusals = <String>[];
  var unsupplied = false;
  for (final MapEntry(key: path, value: plugins) in enabled.entries) {
    if (plugins.legacy.isNotEmpty) {
      refusals.add(
        '$path enables the legacy analyzer '
        '${_names(plugins.legacy.keys)} (`analyzer: plugins:`'
        '${_through(plugins.legacy.values)}). rules_dart does not run legacy '
        'analyzer plugins, which Dart has deprecated since 3.13.2.',
      );
    }
    final missing = {
      for (final MapEntry(key: name, value: via) in plugins.current.entries)
        if (!supplied.contains(name)) name: via,
    };
    if (missing.isNotEmpty) {
      unsupplied = true;
      refusals.add(
        '$path enables the analyzer ${_names(missing.keys)} '
        '(`plugins:`${_through(missing.values)}), which the build does not '
        'supply.',
      );
    }
  }
  if (refusals.isEmpty) return null;
  return '${refusals.join('\n')}\n'
      'Analysis would report less than these options ask for. '
      '${unsupplied ? '${_supply}Or r' : 'R'}emove the plugin from the '
      'options, or tag the targets they govern `no-dart-analyze`.\n';
}

/// The plugins each options file among [paths] enables, by its path: each
/// the workspace path of an options file staged at `<project>/src/<path>`.
Map<String, Plugins> enabledPlugins(String project, Iterable<String> paths) {
  final packages = _packages(project);
  return {
    for (final path in paths)
      path: (() {
        final plugins = Plugins();
        _apply(
          Directory(project).absolute.uri.resolve('src/$path'),
          plugins,
          packages,
          {},
          via: null,
        );
        return plugins;
      })(),
  };
}

String _names(Iterable<String> names) => names.length == 1
    ? 'plugin `${names.single}`'
    : 'plugins ${names.map((n) => '`$n`').join(', ')}';

/// Where the plugins come from, when an include brings them.
String _through(Iterable<String?> vias) {
  final included = {...vias.nonNulls};
  if (included.isEmpty) return '';
  return ', through `include: ${included.join('`, `include: ')}`';
}

/// The plugins an options file enables, each by name, with the `include:` of
/// the file that brought it, or null for the file itself.
class Plugins {
  /// Of `analyzer: plugins:`.
  final legacy = <String, String?>{};

  /// Of the top-level `plugins:` section.
  final current = <String, String?>{};
}

/// Applies the options file at [file] and its includes to [plugins], as the
/// analyzer does; [via] is the governing file's `include:` that reached it.
void _apply(
  Uri file,
  Plugins plugins,
  Map<String, Uri> packages,
  Set<Uri> chain, {
  required String? via,
}) {
  // A cycle, or a file that does not parse or exist: the analyzer reports it
  // as a diagnostic of the options, and enables nothing from it.
  if (!chain.add(file)) return;
  try {
    final YamlNode yaml;
    try {
      yaml = loadYamlNode(File.fromUri(file).readAsStringSync());
    } on Exception {
      return;
    }
    if (yaml is! YamlMap) return;
    final include = yaml.nodes['include'];
    final includes = switch (include) {
      YamlScalar(value: final String uri) => [uri],
      YamlList(:final nodes) => [
        for (final node in nodes)
          if (node case YamlScalar(value: final String uri)) uri,
      ],
      _ => const <String>[],
    };
    for (final uri in includes) {
      final target = _resolve(file, uri, packages);
      if (target != null) {
        _apply(target, plugins, packages, chain, via: via ?? uri);
      }
    }
    if (yaml.nodes['analyzer'] case YamlMap analyzer) {
      final names = switch (analyzer.nodes['plugins']) {
        YamlScalar(value: final String name) => [name],
        YamlList(:final nodes) => [
          for (final node in nodes)
            if (node case YamlScalar(value: final String name)) name,
        ],
        YamlMap(:final nodes) => [
          for (final key in nodes.keys)
            if (key case YamlScalar(value: final String name)) name,
        ],
        _ => const <String>[],
      };
      for (final name in names) {
        plugins.legacy.putIfAbsent(name, () => via);
      }
    }
    if (yaml.nodes.containsKey('plugins')) {
      switch (yaml.nodes['plugins']) {
        case YamlMap(:final nodes):
          for (final MapEntry(:key, :value) in nodes.entries) {
            if (key case YamlScalar(value: final String name)
                when name != 'dependency_overrides' && _hasSource(value)) {
              plugins.current.putIfAbsent(name, () => via);
            }
          }
        default:
          plugins.current.clear();
      }
    }
  } finally {
    chain.remove(file);
  }
}

/// Whether a plugin's entry under `plugins:` says where the plugin comes
/// from, as the analyzer requires of one it configures: a version
/// constraint, or a map with a `version`, `git` or `path`. An entry with
/// none (only `diagnostics:`, say) enables nothing.
bool _hasSource(YamlNode entry) {
  bool isString(YamlNode? node) => node is YamlScalar && node.value is String;
  if (entry is! YamlMap) return isString(entry);
  final git = entry.nodes['git'];
  return isString(entry.nodes['version']) ||
      isString(entry.nodes['path']) ||
      isString(git) ||
      (git is YamlMap && isString(git.nodes['url']));
}

/// The file [uri], as an `include:` of [from] names it.
Uri? _resolve(Uri from, String uri, Map<String, Uri> packages) {
  final Uri parsed;
  try {
    parsed = Uri.parse(uri);
  } on FormatException {
    return null;
  }
  if (parsed.scheme != 'package') return from.resolveUri(parsed);
  final segments = parsed.pathSegments;
  if (segments.length < 2) return null;
  final lib = packages[segments.first];
  return lib?.resolveUri(Uri(pathSegments: segments.skip(1)));
}

/// Each package's `lib/` directory, from the project's package config.
Map<String, Uri> _packages(String project) {
  final config = File('$project/.dart_tool/package_config.json');
  if (!config.existsSync()) return const {};
  final json = jsonDecode(config.readAsStringSync()) as Map<String, Object?>;
  final base = config.absolute.uri;
  return {
    for (final package in (json['packages'] as List? ?? const []))
      if (package case {
        'name': final String name,
        'rootUri': final String root,
      })
        name: base.resolve(root.endsWith('/') ? root : '$root/').resolve(
          switch (package['packageUri']) {
            final String lib => lib.endsWith('/') ? lib : '$lib/',
            _ => '',
          },
        ),
  };
}
