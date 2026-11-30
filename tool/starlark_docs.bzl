"""The check that a package's public .bzl files document every public symbol."""

load("//dart:defs.bzl", "dart_test")

def starlark_docs_test(name, docs = None, **kwargs):
    """Fails when a public symbol of a .bzl file of this package has no doc.

    Each file's docs are the `starlark_doc_extract` target that
    `@bazel_lib//:bzl_library.bzl`'s `bzl_library` named after the file makes,
    so a file without one fails the build.

    Args:
        name: The test's name.
        docs: The docs of another package's .bzl files to check instead, a
            target its package lists them in, for a package that must not load
            this macro (it loads rules_dart's rules).
        **kwargs: Passed to the `dart_test`.
    """
    docs = [docs] if docs else [
        ":%s.doc_extract.binaryproto" % f.removesuffix(".bzl")
        for f in native.glob(["*.bzl"])
    ]
    dart_test(
        name = name,
        size = "small",
        srcs = [Label(":starlark_docs.dart")],
        main = Label(":starlark_docs_check.dart"),
        args = ["$(rlocationpaths %s)" % d for d in docs],
        data = docs,
        deps = [
            Label("//dart/runfiles"),
            Label("@ext_pub_deps//:protobuf"),
        ],
        **kwargs
    )
