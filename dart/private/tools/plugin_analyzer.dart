// The summary analyzer with analyzer plugins compiled in: what
// `dart_analysis_config(plugins = ...)` analyzes with. Its commands are the
// summary analyzer's (`summary_analyzer.dart`), its analysis running the rules
// of every plugin the options of a library enable, and two more:
//
//   plugin_analyzer analyze-plugins --project <dir> --sdk <dir>
//       --sdk-version <version> [--own <path>]... --report <file>
//   plugin_analyzer check-plugins --project <dir> --config <label>
//       [--listed-options <path>]... --stamp <file>
//
// `analyze-plugins` writes what the plugins alone report on the project's
// own files, analyzing every dependency from its source, for an analysis
// that is not against summaries; `check-plugins` checks that the listed
// options files enable exactly the plugins compiled in.
//
// `package:rules_dart_analysis_plugins` is generated for each configuration:
// its `plugins` maps each plugin's name to its top-level `plugin`, and its
// `versions` to its package's version, where known.
import 'package:rules_dart_analysis_plugins/plugins.dart' as configured;

import 'summary_analyzer/commands.dart';
import 'summary_analyzer/plugin_rules.dart';

Future<void> main(List<String> args) async => runMain(
  args,
  plugins: await PluginRules.start(configured.plugins, configured.versions),
);
