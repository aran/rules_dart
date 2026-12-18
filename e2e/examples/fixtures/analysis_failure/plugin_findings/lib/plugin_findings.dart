/// A cascade writing the same thing twice, which `avoid_duplicate_cascades`
/// reports.
String twice() {
  final buffer = StringBuffer()
    ..write('hello')
    ..write('hello');
  return buffer.toString();
}
