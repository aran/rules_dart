/// The second deferred library's output: enough code that the compiler splits
/// it into a part of its own.
String sums() => 'doubled: ${[1, 2, 3].map((n) => n * 2).join(',')}';
