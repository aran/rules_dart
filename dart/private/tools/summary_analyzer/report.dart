// The diagnostics the summary analyzer keeps, and the findings of its report
// (`sarif.dart`) they become, each staged file named by the workspace path it
// was copied from.
import 'package:analyzer/error/error.dart';

import 'sarif.dart';

/// Where a [Reported] diagnostic or one of its context messages is.
class Span {
  Span({
    required this.file,
    required this.offset,
    required this.length,
    required this.line,
    required this.column,
    required this.endLine,
    required this.endColumn,
  });

  final String file;
  final int offset, length, line, column, endLine, endColumn;
}

/// A context message of a [Reported] diagnostic.
class Context {
  Context(this.text, this.span);
  final String text;
  final Span span;
}

/// One diagnostic as `dart analyze` keeps it.
class Reported {
  Reported({
    required this.severity,
    required this.code,
    required this.type,
    required this.span,
    required this.message,
    required this.correction,
    required this.url,
    required this.context,
    this.plugin,
  });

  final DiagnosticSeverity severity;
  final String code, type, message;
  final String? correction, url;
  final Span span;
  final List<Context> context;

  /// The analyzer plugin that reported it, or null for the analyzer.
  final Plugin? plugin;

  String get file => span.file;
  int get offset => span.offset;
  int get length => span.length;
  int get line => span.line;
  int get column => span.column;
}

/// [diagnostics] as the findings of the report, each file named as [staging]
/// names it.
List<Finding> findings(List<Reported> diagnostics, Staging staging) {
  Place place(Span span) {
    final (:path, :base) = staging.locate(span.file);
    return Place(
      path: path,
      base: base,
      offset: span.offset,
      length: span.length,
      startLine: span.line,
      startColumn: span.column,
      endLine: span.endLine,
      endColumn: span.endColumn,
    );
  }

  return [
    for (final d in diagnostics)
      Finding(
        code: d.code,
        severity: d.severity.name,
        type: d.type,
        message: staging.unstage(d.message),
        correction: switch (d.correction) {
          final c? => staging.unstage(c),
          null => null,
        },
        url: d.url,
        plugin: d.plugin,
        place: place(d.span),
        related: [
          for (final c in d.context)
            Related(staging.unstage(c.text), place(c.span)),
        ],
      ),
  ];
}
