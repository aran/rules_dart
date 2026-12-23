import 'dart:convert';
import 'dart:developer';
import 'dart:io';

/// Prints what `vm_options_test` checks: the program's arguments, its VM's
/// options, and whether the VM service is on.
Future<void> main(List<String> args) async {
  final service = await Service.getInfo();
  stdout.writeln(
    jsonEncode({
      'args': args,
      'vm': Platform.executableArguments,
      'service': service.serverUri != null,
    }),
  );
}
