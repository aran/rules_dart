/// An await no plugin reports here.
Future<void> waits(Future<void> f) async {
  await f;
}

/// A class no plugin reports here.
class BadName {}
