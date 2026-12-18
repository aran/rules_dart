// The analyzer plugins an analysis runs over each library it checks, when the
// summary analyzer is built with some (`plugin_analyzer.dart`). Without, it
// builds on `package:analyzer` and the linter alone.
import 'package:analyzer/dart/analysis/analysis_context.dart';

import 'report.dart';

/// Analyzer plugins compiled into the analysis.
abstract interface class LibraryPlugins {
  /// Each plugin's name, which options enable it by: its package's.
  Set<String> get names;

  /// What the plugins the options of the library at [path] enable report on
  /// its files among [checked] (absolute paths), as `dart analyze` reports
  /// them.
  Future<List<Reported>> diagnose(
    AnalysisContext context,
    String path,
    Set<String> checked,
  );
}

/// A plugin's rule threw: the library it was visiting has no diagnostics
/// from it.
final class PluginCrash implements Exception {
  PluginCrash(this.plugin, this.path, this.error, this.stack);
  final String plugin, path;
  final Object error;
  final StackTrace stack;

  @override
  String toString() =>
      'The analyzer plugin `$plugin` crashed on $path, so the library has no '
      'diagnostics from it: $error\n'
      '${stack.toString().split('\n').take(8).join('\n')}';
}
