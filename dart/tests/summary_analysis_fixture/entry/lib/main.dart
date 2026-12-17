import 'dart:io';

import 'package:summary_analysis_entry/greeting.dart';

/// Resolved by the fixture's tool in the library's analysis.
final greeted = greeting();

void main() => stdout.writeln(greeted);
