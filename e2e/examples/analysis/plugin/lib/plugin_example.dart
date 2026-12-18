/// A greeting built by a cascade whose sections differ, which the
/// `many_lints` plugin's `avoid_duplicate_cascades` accepts.
String greeting() {
  final buffer = StringBuffer()
    ..write('hello')
    ..write(', world');
  return buffer.toString();
}
