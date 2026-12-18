import 'package:analysis_server_plugin/plugin.dart';
import 'package:analysis_server_plugin/registry.dart';

/// A plugin registering nothing.
final plugin = _Plugin();

class _Plugin extends Plugin {
  @override
  String get name => 'excluding_plugin';

  @override
  void register(PluginRegistry registry) {}
}
