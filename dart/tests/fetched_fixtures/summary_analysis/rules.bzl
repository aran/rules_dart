"""A rule of a repository other than the main one, analyzing a target on `summary_analysis_inputs`."""

load(
    "@rules_dart//dart:utils.bzl",
    "COPY_TO_DIRECTORY_TOOLCHAINS",
    "PORTABLE",
    "PORTABLE_EXEC_GROUPS",
    "SUMMARY_ANALYSIS_ATTRS",
)
load("@rules_dart//dart/tests/summary_analysis_fixture:rules.bzl", "rule_resolution_impl", "summaries_on")

# The resolutions of `lib`'s own files, by the program the aspect of
# `@rules_dart//dart/tests/summary_analysis_fixture` runs.
rule_resolution = rule(
    implementation = rule_resolution_impl,
    cfg = summaries_on,
    attrs = SUMMARY_ANALYSIS_ATTRS | {
        "lib": attr.label(mandatory = True),
        "_resolve": attr.label(
            default = "@rules_dart//dart/tests/summary_analysis_fixture/tool:resolve",
            executable = True,
            cfg = config.exec(PORTABLE),
        ),
    },
    exec_groups = PORTABLE_EXEC_GROUPS,
    toolchains = COPY_TO_DIRECTORY_TOOLCHAINS,
)
