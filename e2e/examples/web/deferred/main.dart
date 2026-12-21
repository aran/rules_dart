import 'dart:js_interop';

import 'greeting.dart' deferred as greeting;
import 'sums.dart' deferred as sums;

@JS('console.log')
external void _log(JSString message);

/// Prints a line, then one from each deferred library once it is loaded:
/// `deferred_test` expects all three, in order.
Future<void> main() async {
  _log('before loading'.toJS);
  await greeting.loadLibrary();
  _log(greeting.greeting().toJS);
  await sums.loadLibrary();
  _log(sums.sums().toJS);
}
