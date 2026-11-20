/// Finds the downloads in Starlark sources whose digest does not pass through
/// a guard.
///
/// To Bazel's downloader an empty `sha256` means "do not check": the bytes are
/// taken on trust. A guard is a function that returns a digest it was given
/// only when it is well formed, and fails otherwise, such as rules_dart's
/// `pinned_sha256` (`@rules_dart//dart:digest.bzl`). A download site is
/// guarded when its call, `<ctx>.download(...)` or
/// `<ctx>.download_and_extract(...)`, passes `sha256 = <guard>(...)`, the
/// guard's call being the whole argument, and the file loads that guard from
/// the file it is configured as coming from: a function of the same name
/// defined elsewhere proves nothing.
///
/// This reads source text, so it holds the shapes of the code to the rule, not
/// what runs: a download made some other way (`http_archive`, a call built by
/// `getattr`) is invisible to it.
library;

/// A function that refuses a malformed digest: `<label>%<name>`, as
/// `--aspects` names a Starlark symbol.
class Guard {
  Guard(this.label, this.name);

  /// Parses `<label>%<name>`, such as `@rules_dart//dart:digest.bzl%pinned_sha256`.
  factory Guard.parse(String spec) {
    final i = spec.lastIndexOf('%');
    if (i <= 0 || i == spec.length - 1) {
      throw FormatException(
        'A guard is <label of its .bzl>%<function>, such as '
        '@rules_dart//dart:digest.bzl%pinned_sha256',
        spec,
      );
    }
    return Guard(_canonical(spec.substring(0, i), null), spec.substring(i + 1));
  }

  /// The `.bzl` file defining it, as a load names it from another package.
  final String label;

  /// The function's name in that file.
  final String name;

  @override
  String toString() => '$label%$name';
}

/// One call of `*.download(...)` or `*.download_and_extract(...)`.
class DownloadSite {
  const DownloadSite({
    required this.file,
    required this.line,
    required this.callee,
    required this.digest,
    required this.guarded,
  });

  final String file;

  /// 1-based line of the call.
  final int line;

  /// `download` or `download_and_extract`.
  final String callee;

  /// The text of the `sha256` argument, or null if there is none.
  final String? digest;

  /// Whether the digest is the result of a guard's call.
  final bool guarded;

  String get where => '$file:$line';

  /// Why the site can fetch unchecked bytes, or null if it cannot.
  String? problem(List<Guard> guards) {
    if (guarded) return null;
    final names = guards.map((g) => '`${g.name}`').join(' or ');
    final d = digest;
    if (d == null) {
      return '$callee passes no `sha256`. Pass one, through $names: '
          'sha256 = ${guards.first.name}(<what is fetched>, <digest>).';
    }
    return '$callee passes `sha256 = $d`, which does not go through $names, '
        'loaded from ${guards.map((g) => g.label).toSet().join(' or ')}. '
        'Write sha256 = ${guards.first.name}(<what is fetched>, $d).';
  }
}

/// The download calls in [source], which was read from [file], a path relative
/// to the repository root, and whether each is guarded by one of [guards].
List<DownloadSite> findDownloadSites(
  String file,
  String source,
  List<Guard> guards,
) {
  final masked = _mask(source);
  final package = file.contains('/')
      ? file.substring(0, file.lastIndexOf('/'))
      : '';
  final guardNames = _loadedGuards(source, masked, package, guards);
  final calls = RegExp(r'\.(download_and_extract|download)\s*\(');
  final sites = <DownloadSite>[];
  for (final m in calls.allMatches(masked)) {
    final open = m.end - 1;
    final close = _closing(masked, open);
    if (close < 0) continue;
    final bodyMasked = masked.substring(open + 1, close);
    final body = source.substring(open + 1, close);
    String? digest;
    var guarded = false;
    for (final (s, e) in _splitArgs(bodyMasked)) {
      final named = RegExp(r'^\s*sha256\s*=(?!=)')
          .firstMatch(bodyMasked.substring(s, e));
      if (named == null) continue;
      digest = body.substring(s + named.end, e).trim();
      final expr = bodyMasked.substring(s + named.end, e).trim();
      guarded = guardNames.any((name) => _isWholeCall(expr, name));
    }
    sites.add(
      DownloadSite(
        file: file,
        line: '\n'.allMatches(source.substring(0, m.start)).length + 1,
        callee: m.group(1)!,
        digest: digest,
        guarded: guarded,
      ),
    );
  }
  return sites;
}

/// The names [source] binds to one of [guards] by its `load` statements.
Set<String> _loadedGuards(
  String source,
  String masked,
  String package,
  List<Guard> guards,
) {
  final names = <String>{};
  for (final m in RegExp(r'(?<![\w.])load\s*\(').allMatches(masked)) {
    final close = _closing(masked, m.end - 1);
    if (close < 0) continue;
    final args = _splitArgs(masked.substring(m.end, close));
    if (args.isEmpty) continue;
    String text((int, int) a) =>
        source.substring(m.end + a.$1, m.end + a.$2).trim();
    final label = _stringValue(text(args.first));
    if (label == null) continue;
    final loaded = _canonical(label, package);
    for (final arg in args.skip(1)) {
      final t = text(arg);
      final alias = RegExp(r'^(\w+)\s*=\s*(.*)$', dotAll: true).firstMatch(t);
      final symbol = _stringValue(alias == null ? t : alias.group(2)!.trim());
      if (symbol == null) continue;
      final bound = alias?.group(1) ?? symbol;
      if (guards.any((g) => g.label == loaded && g.name == symbol)) {
        names.add(bound);
      }
    }
  }
  return names;
}

/// A label as a load from another package writes it: `@//` and a package's
/// own `:file` resolved; `@repo//` kept.
String _canonical(String label, String? package) {
  if (label.startsWith('@//')) return label.substring(1);
  if (label.startsWith(':') && package != null) return '//$package$label';
  return label;
}

/// The contents of a plain string literal, or null if [text] is none.
String? _stringValue(String text) {
  final m = RegExp(r'''^(?:"([^"\\]*)"|'([^'\\]*)')$''').firstMatch(text);
  return m == null ? null : (m.group(1) ?? m.group(2));
}

/// Whether [masked] is one call of [name], its parentheses closing at its end:
/// `pinned(a) or ""` is not.
bool _isWholeCall(String masked, String name) {
  final m = RegExp('^${RegExp.escape(name)}\\s*\\(').firstMatch(masked);
  if (m == null) return false;
  return _closing(masked, m.end - 1) == masked.length - 1;
}

/// The index of the parenthesis closing the one at [open], or -1.
int _closing(String masked, int open) {
  var depth = 0;
  for (var i = open; i < masked.length; i++) {
    if (masked[i] == '(') depth++;
    if (masked[i] == ')') {
      depth--;
      if (depth == 0) return i;
    }
  }
  return -1;
}

/// Source with comments blanked and string contents replaced by `x`, with the
/// same length and line breaks as [source], so offsets match.
String _mask(String source) {
  final out = StringBuffer();
  var i = 0;
  while (i < source.length) {
    final c = source[i];
    if (c == '#') {
      while (i < source.length && source[i] != '\n') {
        out.write(' ');
        i++;
      }
    } else if (c == '"' || c == "'") {
      final quote = source.startsWith(c * 3, i) ? c * 3 : c;
      out.write(quote);
      i += quote.length;
      while (i < source.length) {
        if (source[i] == '\\' && i + 1 < source.length) {
          out.write(source[i + 1] == '\n' ? 'x\n' : 'xx');
          i += 2;
        } else if (source.startsWith(quote, i)) {
          out.write(quote);
          i += quote.length;
          break;
        } else {
          out.write(source[i] == '\n' ? '\n' : 'x');
          i++;
        }
      }
    } else {
      out.write(c);
      i++;
    }
  }
  return out.toString();
}

/// Splits [masked] (the text between a call's parentheses) at top-level
/// commas, returning (start, end) offsets into it. Strings are masked, so a
/// comma or bracket inside one is gone.
List<(int, int)> _splitArgs(String masked) {
  final parts = <(int, int)>[];
  var depth = 0;
  var start = 0;
  for (var i = 0; i < masked.length; i++) {
    final c = masked[i];
    if ('([{'.contains(c)) {
      depth++;
    } else if (')]}'.contains(c)) {
      depth--;
    } else if (c == ',' && depth == 0) {
      parts.add((start, i));
      start = i + 1;
    }
  }
  if (masked.substring(start).trim().isNotEmpty) {
    parts.add((start, masked.length));
  }
  return parts;
}
