import 'package:analysis_server_plugin/plugin.dart';
import 'package:analysis_server_plugin/registry.dart';
import 'package:unrecorded/unrecorded.dart';

/// A plugin registering nothing.
final plugin = _Plugin();

class _Plugin extends Plugin {
  @override
  String get name => 'unrecorded_plugin';

  @override
  void register(PluginRegistry registry) {
    assert(unrecorded == 0);
  }
}
