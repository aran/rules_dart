/// Two awaits, the second ignored.
Future<void> waits(Future<void> f) async {
  await f;
  // ignore: fixture_plugin/no_await
  await f;
}

/// A class the lint rule reports.
class BadName {}

/// A class reported under a code its rule does not declare.
class StrayName {}

// ignore: fixture_plugin/stray_class
class StrayIgnored {}
