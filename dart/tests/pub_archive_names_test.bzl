"""A pub archive's entry names keep the archive's bytes when extracted."""

load("@bazel_skylib//lib:unittest.bzl", "analysistest", "asserts")
load(":recorded_values.bzl", "RecordedValuesInfo")

def _names_kept_test_impl(ctx):
    env = analysistest.begin(ctx)
    names = analysistest.target_under_test(env)[RecordedValuesInfo].values

    # Precomposed, as the archive and the pubspec naming the file spell it; on
    # macOS a UTF-8 locale would extract it decomposed (`u` and U+0308).
    asserts.equals(env, ["üñí.txt"], names)
    return analysistest.end(env)

_names_kept_test = analysistest.make(_names_kept_test_impl)

def pub_archive_names_test_suite(name):
    _names_kept_test(name = name, size = "small", target_under_test = "@pub_archive_names//:names")
