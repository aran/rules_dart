import 'package:analysis_server_plugin/plugin.dart';
import 'package:analysis_server_plugin/registry.dart';

import 'src/rules.dart';

/// The plugin the analysis server, or the plugin analyzer, runs.
final plugin = FixturePlugin();

/// Reports `await` expressions, a warning on by default, classes whose name
/// starts with `Bad`, a lint the options must enable, and classes whose name
/// starts with `Stray`, a warning under a code it does not declare.
class FixturePlugin extends Plugin {
  @override
  String get name => 'fixture_plugin';

  @override
  void register(PluginRegistry registry) {
    registry.registerWarningRule(NoAwait());
    registry.registerLintRule(NoBadNames());
    registry.registerWarningRule(NoStrays());
  }
}
