// Analyzer plugins, which analysis refuses whichever analyzer runs.
//
// A plugin adds diagnostics of its own, so an analysis that does not run it
// reports less than the options ask for. Analysis never runs one: a plugin is
// fetched with `pub` and run as a program of its own, neither of which a build
// action may do, and the analysis server is always started with plugins off.
// So a project whose options enable one is refused rather than analyzed
// without it.
//
// Plugins are read as the analyzer reads them from an options file and what
// it includes, in the order it applies them: each `include:` in turn, then the
// file itself. A legacy plugin (`analyzer: plugins:`) is enabled by any file
// of that chain naming one; a later `plugins:` section that is not a map
// clears the plugins (top-level `plugins:`) its includes enabled. This reads
// YAML alone, so that both analyzers refuse alike: the analysis server's path
// has no `package:analyzer` to ask.
import 'dart:convert';
import 'dart:io';

import 'package:yaml/yaml.dart';

/// Why analysis of [project] cannot run: an options file among [governing]
/// (each the workspace path of an options file staged at
/// `<project>/src/<path>`, governing a file analysis checks) enables an
/// analyzer plugin. Null when none does.
String? pluginRefusal(String project, List<String> governing) {
  final packages = _packages(project);
  final refusals = <String>[];
  for (final path in governing) {
    final file = Directory(project).absolute.uri.resolve('src/$path');
    final plugins = _Plugins();
    _apply(file, plugins, packages, {}, via: null);
    if (plugins.legacy.isNotEmpty) {
      refusals.add(
        '$path enables the legacy analyzer '
        '${_names(plugins.legacy.keys)} (`analyzer: plugins:`'
        '${_through(plugins.legacy.values)}). rules_dart does not run legacy '
        'analyzer plugins, which Dart has deprecated since 3.13.2.',
      );
    }
    if (plugins.current.isNotEmpty) {
      refusals.add(
        '$path enables the analyzer ${_names(plugins.current.keys)} '
        '(`plugins:`${_through(plugins.current.values)}). Analysis under '
        'Bazel does not support analyzer plugins yet.',
      );
    }
  }
  if (refusals.isEmpty) return null;
  return '${refusals.join('\n')}\n'
      'Analysis never runs a plugin, and would report less than these options '
      'ask for. Remove the plugin from the options, or tag the targets they '
      'govern `no-dart-analyze`.\n';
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
/// the governing file that brought it, or null for the file itself.
class _Plugins {
  final legacy = <String, String?>{};
  final current = <String, String?>{};
}

/// Applies the options file at [file] and its includes to [plugins], as the
/// analyzer does; [via] is the governing file's `include:` that reached it.
void _apply(
  Uri file,
  _Plugins plugins,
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
          for (final key in nodes.keys) {
            if (key case YamlScalar(value: final String name)
                when name != 'dependency_overrides') {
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
