"""A pub archive's entry names keep the archive's bytes when extracted."""

load("@bazel_skylib//lib:unittest.bzl", "asserts", "unittest")
load("@pub_archive_names//:names.bzl", "NAMES")
load(":small_suite.bzl", "small_unittest_suite")

def _names_kept_test_impl(ctx):
    env = unittest.begin(ctx)

    # Precomposed, as the archive and the pubspec naming the file spell it; on
    # macOS a UTF-8 locale would extract it decomposed (`u` and U+0308).
    asserts.equals(env, ["üñí.txt"], NAMES)
    return unittest.end(env)

_names_kept_test = unittest.make(_names_kept_test_impl)

def pub_archive_names_test_suite(name):
    small_unittest_suite(name, _names_kept_test)
