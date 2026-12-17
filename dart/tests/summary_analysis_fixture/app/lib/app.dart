import 'package:summary_analysis_dep/greeting.dart';

/// Resolved by the fixture's tool from `dep`'s summary.
final greeter = Greeter();

/// Resolved from the SDK's summary.
final length = greeter.greet().length;
