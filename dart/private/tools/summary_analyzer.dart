// The analyzer that `--@rules_dart//dart:analysis_summaries` runs: the
// `package:analyzer` and linter of the SDK release it is built for, unpatched,
// reading each dependency from the summary its own action wrote rather than
// from its source.
//
//   summary_analyzer sdk-summary --sdk <dir> --out <file>
//   summary_analyzer summarize --project <dir> --sdk-summary <file>
//       [--summary <file>]... --out <file>
//   summary_analyzer analyze --project <dir> --sdk-summary <file>
//       [--summary <file>]... [--own <path>]... [--governing-options <path>]...
//       --sdk-version <version> --report <file>
//
// Arguments may come in an `@file`, one per line. With `--persistent_worker`,
// it serves Bazel's worker protocol, every request a command line of its own
// and a fresh analysis context: one request can never see another's files.
import 'summary_analyzer/commands.dart';

Future<void> main(List<String> args) => runMain(args);
