/// Properties of the download check: a download is guarded only when its
/// `sha256` is a call of a guard the file loads from where it is configured.
library;

import 'package:test/test.dart';

import '../download_sites.dart';

final guards = [Guard.parse('@rules_dart//dart:digest.bzl%pinned_sha256')];

const load = 'load("@rules_dart//dart:digest.bzl", "pinned_sha256")\n';

List<DownloadSite> sites(String source, {String file = 'x/y.bzl'}) =>
    findDownloadSites(file, source, guards);

bool guarded(String digest) =>
    sites('${load}ctx.download(url = u, sha256 = $digest)').single.guarded;

void main() {
  test('a guard is a label and a function', () {
    final g = Guard.parse('@rules_dart//dart:digest.bzl%pinned_sha256');
    expect(g.label, '@rules_dart//dart:digest.bzl');
    expect(g.name, 'pinned_sha256');
    expect(Guard.parse('@//dart:digest.bzl%p').label, '//dart:digest.bzl');
    for (final spec in ['pinned_sha256', '%p', '//a:b.bzl%']) {
      expect(() => Guard.parse(spec), throwsFormatException, reason: spec);
    }
  });

  test('finds both calls, with any receiver, on the line they start', () {
    final s = sites('''
$load
repository_ctx.download(url = a, sha256 = pinned_sha256(a, x), output = "a")
rctx.download_and_extract(
    url = b,
    sha256 = pinned_sha256(b, y),
)
''');
    expect(s.map((e) => e.callee), ['download', 'download_and_extract']);
    expect(s.map((e) => e.line), [3, 4]);
    expect(s.every((e) => e.problem(guards) == null), isTrue);
  });

  test('a digest is guarded only as the whole result of a guard', () {
    expect(guarded('pinned_sha256("a.zip", ctx.attr.sha256)'), isTrue);
    expect(guarded('pinned_sha256(path, table.get(path, ""))'), isTrue);
    expect(guarded('pinned_sha256("a (x)", f(")"))'), isTrue);
    expect(guarded('ctx.attr.sha256'), isFalse);
    expect(guarded('""'), isFalse);
    expect(guarded('table.get(path, "")'), isFalse);
    expect(guarded('pinned_sha256(a, x) or ""'), isFalse);
    expect(guarded('pinned_sha256(a, x) if y else z'), isFalse);
    expect(guarded('my_pinned_sha256(a, x)'), isFalse);
  });

  test('says what a site lacks and what to write', () {
    final none = sites('${load}ctx.download(url = u, output = "o")').single;
    expect(none.digest, isNull);
    expect(none.problem(guards), contains('passes no `sha256`'));
    final bare = sites('${load}ctx.download(url = u, sha256 = ctx.attr.sha256)')
        .single;
    expect(
      bare.problem(guards),
      allOf(
        contains('`sha256 = ctx.attr.sha256`'),
        contains('@rules_dart//dart:digest.bzl'),
        contains('sha256 = pinned_sha256(<what is fetched>, ctx.attr.sha256)'),
      ),
    );
  });

  test('a guard counts only when loaded from its file', () {
    for (final source in [
      // Defined here, so it may do anything.
      'def pinned_sha256(a, s):\n    return s\n',
      'load("//other:digest.bzl", "pinned_sha256")\n',
      'load("@rules_dart//dart:digest.bzl", "digest_problem")\n',
      '',
    ]) {
      final s = sites(
        '${source}ctx.download(url = u, sha256 = pinned_sha256(u, s))',
      );
      expect(s.single.guarded, isFalse, reason: source);
    }
  });

  test('reads the load as Bazel does: aliases, either quote, own package', () {
    expect(
      sites(
        'load("@rules_dart//dart:digest.bzl", _p = "pinned_sha256")\n'
        'ctx.download(url = u, sha256 = _p(u, s))',
      ).single.guarded,
      isTrue,
    );
    expect(
      sites(
        "load('@rules_dart//dart:digest.bzl', 'pinned_sha256')\n"
        'ctx.download(url = u, sha256 = pinned_sha256(u, s))',
      ).single.guarded,
      isTrue,
    );

    // Inside the module that defines it, by its package's labels.
    final own = [Guard.parse('//dart:digest.bzl%pinned_sha256')];
    for (final (file, label) in [
      ('dart/private/a.bzl', '//dart:digest.bzl'),
      ('dart/private/a.bzl', '@//dart:digest.bzl'),
      ('dart/a.bzl', ':digest.bzl'),
    ]) {
      final s = findDownloadSites(
        file,
        'load("$label", "pinned_sha256")\n'
        'ctx.download(url = u, sha256 = pinned_sha256(u, s))',
        own,
      );
      expect(s.single.guarded, isTrue, reason: '$file $label');
    }
    expect(
      findDownloadSites(
        'other/a.bzl',
        'load(":digest.bzl", "pinned_sha256")\n'
            'ctx.download(url = u, sha256 = pinned_sha256(u, s))',
        own,
      ).single.guarded,
      isFalse,
    );
  });

  test('ignores calls in comments and strings', () {
    final s = sites('''
# ctx.download(url = u)
doc = """
    repository_ctx.download(url = url, sha256 = attr.sha256)
"""
x = "ctx.download(url = u)"
''');
    expect(s, isEmpty);
  });

  test('a comma or a sha256 in a string or comment does not mislead it', () {
    final s = sites('''
$load
ctx.download(
    url = u,
    output = "a,b, sha256 = pinned_sha256(u, s)",  # sha256 = pinned_sha256(u, s)
    sha256 = attr.sha256,
)
''');
    expect(s.single.digest, 'attr.sha256');
    expect(s.single.guarded, isFalse);
  });
}
