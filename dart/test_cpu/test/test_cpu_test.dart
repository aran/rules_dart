import 'dart:convert';
import 'dart:io';

import 'package:test/test.dart';
import 'package:test_cpu/test_cpu.dart';

void main() {
  test('measures nothing outside bazel test', () {
    expect(TestCpu.start(const {}), isNull);
    expect(
      TestCpu.start(const {'TEST_UNDECLARED_OUTPUTS_ANNOTATIONS_DIR': ''}),
      isNull,
    );
  });

  test('the process time grows with work done', () {
    final before = processCpu();
    final clock = Stopwatch()..start();
    var x = 0;
    while (clock.elapsedMilliseconds < 200) {
      x = (x * 31 + 7) & 0xffff;
    }
    expect(x, isNonNegative);
    final after = processCpu();
    expect(after.user + after.system, greaterThan(before.user + before.system));
  });

  test('annotates at least the CPU of this process as one JSON line', () {
    final directory = Directory.systemTemp.createTempSync('annotations.');
    addTearDown(() => directory.deleteSync(recursive: true));
    final cpu = TestCpu.start({
      'TEST_UNDECLARED_OUTPUTS_ANNOTATIONS_DIR': directory.path,
    })!;
    final self = processCpu();
    cpu.annotate();

    final text = File('${directory.path}/${TestCpu.fileName}')
        .readAsStringSync();
    expect(text, endsWith('\n'));
    expect(LineSplitter.split(text), hasLength(1));
    final annotation = jsonDecode(text) as Map<String, Object?>;
    final times = annotation['test_cpu'] as Map<String, Object?>;
    expect(times['user_ms'], greaterThanOrEqualTo(self.user.inMilliseconds));
    expect(
      times['system_ms'],
      greaterThanOrEqualTo(self.system.inMilliseconds),
    );
  });
}
