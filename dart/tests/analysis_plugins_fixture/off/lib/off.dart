/// An await the plugin's options leave unreported.
Future<void> waits(Future<void> f) async {
  await f;
}

/// A class the lint rule reports, at its own severity.
class BadName {}
