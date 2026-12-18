import 'package:dep/dep.dart';

/// Runs twice.
class Twice extends Base {
  @override
  void run() {
    super.run();
    super.run();
  }
}

/// Two.
int two() => one() + one();
