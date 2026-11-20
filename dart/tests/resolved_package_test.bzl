"""Analysis tests for `pub_resolved_package`, the label a `resolve`-mapped package is.

The label is the user's target to whatever reads it, so every provider of
Dart's the target carries is handed on, and a target that is another package
is refused, naming the fix.
"""

load("@bazel_skylib//lib:unittest.bzl", "analysistest", "asserts")
load("//dart:providers.bzl", "DartAnalyzableInfo", "DartInfo", "DartPackageInfo")
load("//dart/private:dart_info.bzl", "dart_analyzable_info_no_package")
load("//dart/private:dart_summary.bzl", "SUMMARY_ATTRS", "dart_info")
load("//dart/private:dart_test_runner.bzl", "DartTestRunnerInfo")
load("//dart/private:exec_groups.bzl", "PORTABLE_EXEC_GROUPS")
load("//dart/private:source_set.bzl", "COPY_TO_DIRECTORY_TOOLCHAINS")

# buildifier: disable=bzl-visibility
load("//dart/pub/private:pub_resolved_package.bzl", "pub_resolved_package")

def _dart_target_impl(ctx):
    runner = ctx.actions.declare_file(ctx.label.name + ".dill")
    ctx.actions.write(runner, "")
    return [
        DefaultInfo(files = depset([runner])),
        dart_info(
            ctx = ctx,
            packages = [DartPackageInfo(
                label = ctx.label,
                package_name = ctx.attr.package_name,
                package_root = ctx.label.package,
                language_version = "",
            )],
        ),
        dart_analyzable_info_no_package(),
        DartTestRunnerInfo(runner = runner, digest = runner),
        OutputGroupInfo(probe = depset([runner])),
    ]

_dart_target = rule(
    implementation = _dart_target_impl,
    attrs = {"package_name": attr.string(mandatory = True)} | SUMMARY_ATTRS,
    exec_groups = PORTABLE_EXEC_GROUPS,
    toolchains = COPY_TO_DIRECTORY_TOOLCHAINS,
    doc = "A Dart target carrying every provider a forwarder hands on.",
)

def _forwards_impl(ctx):
    env = analysistest.begin(ctx)
    target = analysistest.target_under_test(env)
    for provider, name in ((DartInfo, "DartInfo"), (DartAnalyzableInfo, "DartAnalyzableInfo"), (DartTestRunnerInfo, "DartTestRunnerInfo")):
        asserts.true(env, provider in target, "%s is not handed on" % name)
    asserts.true(env, hasattr(target[OutputGroupInfo], "probe"), "the target's output groups are not handed on")
    asserts.equals(env, ["mapped"], [p.package_name for p in target[DartInfo].packages])
    return analysistest.end(env)

_forwards_test = analysistest.make(_forwards_impl)

def _refuses_impl(ctx):
    env = analysistest.begin(ctx)
    asserts.expect_failure(env, "`resolve` maps package `other` to")
    asserts.expect_failure(env, "which is the Dart package `mapped`. Map `other` to the target that builds that package.")
    return analysistest.end(env)

_refuses_test = analysistest.make(_refuses_impl, expect_failure = True)

def resolved_package_test_suite(name):
    """The forwarding and refusal tests, with their fixtures.

    Args:
      name: The test suite's name, and the prefix of every target.
    """
    _dart_target(name = name + "_target", package_name = "mapped", tags = ["manual"])
    pub_resolved_package(name = name + "_mapped", package_name = "mapped", deps = ":" + name + "_target", tags = ["manual"])
    pub_resolved_package(name = name + "_wrong", package_name = "other", deps = ":" + name + "_target", tags = ["manual"])
    _forwards_test(name = name + "_forwards", size = "small", target_under_test = ":" + name + "_mapped")
    _refuses_test(name = name + "_refuses", size = "small", target_under_test = ":" + name + "_wrong")
    native.test_suite(name = name, tests = [":" + name + "_forwards", ":" + name + "_refuses"])
