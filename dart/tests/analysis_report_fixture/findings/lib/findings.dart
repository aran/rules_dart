import 'dart:async';

import 'package:dep/dep.dart';

/// Unused, printed and quoted findings, one ignored.
void report() {
  var unused = one();
  // ignore: unused_local_variable
  var ignored = 2;
  print("double");
}

/// A context message, in this file.
int before() {
  print(value);
  var value = 1;
  return value;
}

/// Extends a dependency's class.
class Right extends Base {
  @override
  void take(int x) {}
}
