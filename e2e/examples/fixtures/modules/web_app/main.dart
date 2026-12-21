import 'package:web_app/greeting.dart' deferred as greeting;

import 'words.dart';

Future<void> main() async {
  print('before loading');
  await greeting.loadLibrary();
  print(greeting.greet(word()));
}
