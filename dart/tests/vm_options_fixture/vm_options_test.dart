import 'dart:convert';
import 'dart:ffi' show Abi;
import 'dart:io';

import 'package:runfiles/runfiles.dart';
import 'package:test/test.dart';

/// A `dart_binary`'s `vm_options`, and `--vm_option=` on its command line, are
/// the VM's and not the program's; `@rules_dart//dart` takes no such flag.
///
/// The arguments are the runfiles paths of the binary in the `kernel` and
/// `aot-snapshot` modes, and of `@rules_dart//dart`.
void main(List<String> args) {
  final runfiles = Runfiles.create();
  final [kernel, aot, dart] = args.map(runfiles.rlocation).toList();

  Future<Map<String, Object?>> run(List<String> args) async {
    final result = await Process.run(kernel, args);
    expect(result.exitCode, 0, reason: '${result.stderr}');
    final line = (result.stdout as String)
        .split('\n')
        .firstWhere((l) => l.startsWith('{'));
    return jsonDecode(line) as Map<String, Object?>;
  }

  test("the attribute's options reach the VM alone", () async {
    final ran = await run(['a', '--b']);
    expect(ran['args'], ['a', '--b']);
    expect(ran['vm'], contains('--old_gen_heap_size=512'));
  });

  test("the command line's follow the attribute's", () async {
    final ran = await run(['a', '--vm_option=--old_gen_heap_size=256', 'b']);
    expect(ran['args'], ['a', 'b']);
    expect((ran['vm']! as List).where((o) => '$o'.contains('heap_size')), [
      '--old_gen_heap_size=512',
      '--old_gen_heap_size=256',
    ]);
  });

  test('after `--` the flag is the program\'s', () async {
    final ran = await run(['--', '--vm_option=--observe']);
    expect(ran['args'], ['--', '--vm_option=--observe']);
  });

  test(
    'the VM service a debugger attaches to can be turned on',
    () async {
      expect((await run([]))['service'], isFalse);
      final ran = await run([
        '--vm_option=--enable-vm-service=0',
        '--vm_option=--no-dds',
      ]);
      expect(ran['service'], isTrue);
      expect(ran['args'], isEmpty);
    },
    skip: Abi.current() == Abi.windowsArm64
        ? "the SDK lacks the service's snapshot"
        : false,
  );

  test('an AOT snapshot\'s runtime gets them', () async {
    final result = await Process.run(aot, ['--vm_option=--unknown_vm_flag']);
    expect(result.exitCode, isNot(0));
    expect('${result.stdout}${result.stderr}', contains('unknown_vm_flag'));
    expect((await Process.run(aot, [])).exitCode, 0);
  });

  test('what is no option is refused', () async {
    final result = await Process.run(kernel, ['--vm_option=observe']);
    expect(result.exitCode, 64);
    expect(result.stderr, contains('--vm_option=observe'));
  });

  test('@rules_dart//dart passes the flag to `dart`', () async {
    final result = await Process.run(dart, ['--vm_option=--version']);
    expect(result.exitCode, isNot(0));
    expect('${result.stdout}${result.stderr}', contains('vm_option'));
  });
}
