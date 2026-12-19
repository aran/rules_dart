"""A rule of a repository other than the main one, analyzing a target on `summary_analysis_inputs`."""

load(
    "@rules_dart//dart:utils.bzl",
    "COPY_TO_DIRECTORY_TOOLCHAINS",
    "PORTABLE",
    "PORTABLE_EXEC_GROUPS",
    "SUMMARY_ANALYSIS_ATTRS",
    "summary_analysis_inputs",
)

def _project_dir(src):
    return src.dirname

def _rule_resolution_impl(ctx):
    inputs = summary_analysis_inputs(ctx, ctx.attr.lib, ctx.label.name + ".resolve")
    if inputs == None:
        fail("%s: no summary analysis inputs for %s" % (ctx.label, ctx.attr.lib.label))
    if inputs.error != None:
        fail(inputs.error)
    out = ctx.actions.declare_file(ctx.label.name + ".resolved.txt")
    args = ctx.actions.args()
    args.add_all([inputs.project], before_each = "--project", map_each = _project_dir, expand_directories = False)
    args.add("--sdk-summary", inputs.sdk_summary)
    args.add_all(inputs.summaries, before_each = "--summary")
    args.add("--out", out)
    ctx.actions.run(
        executable = ctx.executable._resolve,
        arguments = [args],
        inputs = inputs.inputs,
        outputs = [out],
        mnemonic = "DartResolve",
        exec_group = PORTABLE,
        progress_message = "Resolving the Dart sources of %{label} against summaries",
    )
    return [DefaultInfo(files = depset([out]))]

# The resolutions of `lib`'s own files, by the program the aspect of
# `@rules_dart//dart/tests/summary_analysis_fixture` runs.
rule_resolution = rule(
    implementation = _rule_resolution_impl,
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
