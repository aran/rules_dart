"""Unit tests of the repository a hosted or git package's member is made in.

Bazel's repository contents cache takes a repository whose rule returns
`reproducible = True`, and not one that links out of itself. `pub_lock_package`'s
implementation runs here, with the files root in a subdirectory of its
repository, against a context that has only the calls a member makes and no
`symlink`: any other call, a link included, stops the test's analysis with
"'struct' value has no field or method".
"""

load("@bazel_skylib//lib:unittest.bzl", "asserts", "unittest")
load("//dart/pub:pub_lock_package.bzl", "pub_lock_package_impl")
load(":small_suite.bzl", "small_unittest_suite")

_FILES = Label("@@+r+files//packages/a:BUILD.bazel")
_FETCHED = {
    "source": "hosted",
    "package_name": "a",
    "version": "1.0.0",
    "sha256": "0" * 64,
    "base_url": "https://pub.dev",
}
_OK = {"ok": {
    "name": "a",
    "dependencies": [],
    "sdk": "^3.4.0",
    "language_version": "3.4",
    "flutter": None,
    "flutter_minimum": None,
    "constraints": {},
    "unsatisfied": {},
    "fields": {},
}}

def _member(root, reader_says, entries):
    """Runs `pub_lock_package`'s implementation; returns what it did."""
    written = {}
    executed = []
    watched = []

    def child(name):
        return struct(exists = name in entries)

    directory = struct(
        path = root,
        get_child = child,
        readdir = lambda: [struct(basename = e, is_dir = "/" in e) for e in entries],
    )

    def execute(args, **kwargs):
        executed.append(struct(args = args[1:], working_directory = kwargs.get("working_directory")))
        return struct(return_code = 0, stdout = json.encode(reader_says), stderr = "")

    # No `symlink`, `rename` or `extract`: calling one fails the test.
    ctx = struct(
        attr = struct(files = _FILES, code_assets = [], ignore_hook = False),
        original_name = "a",
        os = struct(name = "Linux", arch = "amd64"),
        path = lambda target: struct(dirname = directory) if target == _FILES else struct(),
        read = lambda *_args, **_kwargs: "FILES = " + json.encode(_FETCHED) + "\n",
        watch = watched.append,
        file = lambda path, content = "": written.update({path: content}),
        execute = execute,
        repo_metadata = lambda reproducible: struct(reproducible = reproducible),
    )
    return struct(
        metadata = pub_lock_package_impl(ctx),
        written = written,
        executed = executed,
        watched = [str(w) for w in watched],
        root = directory,
    )

def _reproducible_member_test_impl(ctx):
    env = unittest.begin(ctx)
    made = _member("/out/external/+r+files/packages/a", _OK, ["pubspec.yaml", "LICENSE", "hook/link.dart"])
    asserts.true(env, made.metadata.reproducible, "a member of a pinned files repository is cached")

    # It names the files where they are, in a subdirectory of their repository,
    # and holds none of them.
    build = made.written["BUILD.bazel"]
    prefix = "@@+r+files//packages/a:"
    for fragment in [
        '    srcs = ["%slib_srcs"],\n' % prefix,
        '    resources = ["%slib_resources"],\n' % prefix,
        '    root = "%sBUILD.bazel",\n' % prefix,
        '    license_file = "%sLICENSE",\n' % prefix,
        '    link_hook = "%shook/link.dart",\n' % prefix,
    ]:
        asserts.true(env, fragment in build, "expected {} in:\n{}".format(repr(fragment), build))
    asserts.true(env, "glob(" not in build, build)
    return unittest.end(env)

def _refused_member_is_not_cached_test_impl(ctx):
    env = unittest.begin(ctx)

    # A refusal may be this host's, with no Dart SDK to read the pubspec: it
    # is not the files' to say, so other hosts must not take it from the cache.
    made = _member("/out/external/+r+files/packages/a", {"error": "no"}, ["pubspec.yaml"])
    asserts.false(env, made.metadata.reproducible)
    asserts.true(env, [v for v in made.written.values() if v.endswith(":\nno")], str(made.written))
    return unittest.end(env)

def _pubspec_read_in_its_directory_test_impl(ctx):
    env = unittest.begin(ctx)

    # The reader runs in the files directory and gets the pubspec's name, not
    # its path: messages name it as given, and this output base's path would
    # reach every user of the cached repository.
    made = _member("/out/external/+r+files/packages/a", _OK, ["pubspec.yaml"])
    asserts.equals(env, 1, len(made.executed))
    asserts.equals(env, ["pubspec.yaml", "a"], made.executed[0].args)
    asserts.equals(env, str(made.root), made.executed[0].working_directory)
    return unittest.end(env)

_reproducible_member_test = unittest.make(_reproducible_member_test_impl)
_refused_member_is_not_cached_test = unittest.make(_refused_member_is_not_cached_test_impl)
_pubspec_read_in_its_directory_test = unittest.make(_pubspec_read_in_its_directory_test_impl)

def pub_member_repository_test_suite(name):
    small_unittest_suite(name, _reproducible_member_test, _refused_member_is_not_cached_test, _pubspec_read_in_its_directory_test)
