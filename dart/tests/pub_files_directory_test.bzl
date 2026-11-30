"""A files root in a directory links in its own package's files, and only those."""

load("@bazel_skylib//lib:unittest.bzl", "analysistest", "asserts")

def _linked_files_test_impl(ctx):
    env = analysistest.begin(ctx)
    files = analysistest.target_under_test(env)[DefaultInfo].files.to_list()
    asserts.equals(
        env,
        ["lib/a.dart", "pubspec.yaml"],
        sorted([f.short_path.split("/", 2)[2] for f in files]),
    )
    return analysistest.end(env)

_linked_files_test = analysistest.make(_linked_files_test_impl)

def pub_files_directory_test_suite(name):
    """The test of `@pub_files_linked`, which links `packages/a` of a repository.

    Args:
        name: The suite's name.
    """
    _linked_files_test(name = name + "_linked", target_under_test = "@pub_files_linked//:files")
    native.test_suite(name = name, tests = [name + "_linked"])
