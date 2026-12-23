"""An aspect of the kind another module writes on `summary_analysis_inputs`, and its tests.

`resolve_aspect` runs `tool:resolve`, a program built on
`@rules_dart//dart:analyzer`, over each target along `deps`, reading the
target's own files against its dependencies' summaries.
"""

load("@bazel_skylib//lib:unittest.bzl", "analysistest", "asserts")
load(
    "//dart:utils.bzl",
    "COPY_TO_DIRECTORY_TOOLCHAINS",
    "PORTABLE",
    "PORTABLE_EXEC_GROUPS",
    "SUMMARY_ANALYSIS_ATTRS",
    "summary_analysis_inputs",
)

_CONFIG = str(Label("//dart:analysis_config"))
_SUMMARIES = str(Label("//dart:analysis_summaries"))

ResolvedInfo = provider(
    doc = "What `resolve_aspect` made of one target.",
    fields = {
        "applies": "bool: Whether the target has files of its own to analyze.",
        "error": "str or None: Why its analysis cannot run.",
        "own": "File or None: The target's resolutions.",
    },
)

def _project_dir(src):
    return src.dirname

def _resolve(ctx, target):
    """Resolves `target`'s own files; returns the `ResolvedInfo`."""
    inputs = summary_analysis_inputs(ctx, target, ctx.label.name + ".resolve")
    if inputs == None:
        return ResolvedInfo(applies = False, error = None, own = None)
    if inputs.error != None:
        return ResolvedInfo(applies = True, error = inputs.error, own = None)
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
    return ResolvedInfo(applies = True, error = None, own = out)

def _resolve_aspect_impl(target, ctx):
    return [_resolve(ctx, target)]

_RESOLVE_ATTRS = SUMMARY_ANALYSIS_ATTRS | {
    "_resolve": attr.label(
        default = "//dart/tests/summary_analysis_fixture/tool:resolve",
        executable = True,
        cfg = config.exec(PORTABLE),
    ),
}

resolve_aspect = aspect(
    implementation = _resolve_aspect_impl,
    attr_aspects = ["deps"],
    attrs = _RESOLVE_ATTRS,
    exec_groups = PORTABLE_EXEC_GROUPS,
    toolchains = COPY_TO_DIRECTORY_TOOLCHAINS,
)

def rule_resolution_impl(ctx):
    """Resolves the own files of `lib`, for a rule here and one `@fetched_fixtures` defines.

    Args:
      ctx: The context of a rule with `SUMMARY_ANALYSIS_ATTRS`, `lib` and `_resolve`.

    Returns:
      The resolutions, as `DefaultInfo`.
    """
    info = _resolve(ctx, ctx.attr.lib)
    if info.own == None:
        fail("%s: %s" % (ctx.label, info.error or "no summary analysis inputs for %s" % ctx.attr.lib.label))
    return [DefaultInfo(files = depset([info.own]))]

def _summaries_on_impl(_settings, _attr):
    return {_SUMMARIES: True}

# Builds a `rule_resolution`, and so its `lib`, with analysis against summaries,
# whatever the command line says.
summaries_on = transition(
    implementation = _summaries_on_impl,
    inputs = [],
    outputs = [_SUMMARIES],
)

# The resolutions of `lib`'s own files, by a rule rather than an aspect. A
# package of this module cannot load the rule `@fetched_fixtures` defines: that
# repository is a development dependency, and a consumer's
# `bazel query @rules_dart//...` loads every package.
rule_resolution = rule(
    implementation = rule_resolution_impl,
    cfg = summaries_on,
    attrs = _RESOLVE_ATTRS | {"lib": attr.label(mandatory = True)},
    exec_groups = PORTABLE_EXEC_GROUPS,
    toolchains = COPY_TO_DIRECTORY_TOOLCHAINS,
)

def _analysis_transition_impl(_settings, attr):
    return {
        _CONFIG: str(Label("//dart/tests/summary_analysis_fixture:analysis_config")),
        _SUMMARIES: attr.summaries,
    }

# Builds `target` with analysis against summaries as `summaries` says, and
# with the fixture's options, whatever the command line says.
_analysis_transition = transition(
    implementation = _analysis_transition_impl,
    inputs = [],
    outputs = [_CONFIG, _SUMMARIES],
)

def _resolution_impl(ctx):
    info = ctx.attr.target[0][ResolvedInfo]
    return [info, DefaultInfo(files = depset([info.own] if info.own else []))]

# The resolutions of `target`'s own files.
resolution = rule(
    implementation = _resolution_impl,
    attrs = {
        "summaries": attr.bool(
            default = True,
            doc = "Whether `target` is built with analysis against summaries (`//dart:analysis_summaries`).",
        ),
        "target": attr.label(mandatory = True, aspects = [resolve_aspect], cfg = _analysis_transition),
    },
)

def _refused_without_summaries_test_impl(ctx):
    env = analysistest.begin(ctx)
    info = analysistest.target_under_test(env)[ResolvedInfo]
    asserts.true(env, info.applies)
    asserts.true(
        env,
        info.error != None and "--@rules_dart//dart:analysis_summaries=false" in info.error,
        "expected an error naming the flag, got %r" % info.error,
    )
    return analysistest.end(env)

# With summaries off, the inputs say why there are none, naming the flag.
refused_without_summaries_test = analysistest.make(_refused_without_summaries_test_impl)

def _no_inputs_test_impl(ctx):
    env = analysistest.begin(ctx)
    info = analysistest.target_under_test(env)[ResolvedInfo]
    asserts.false(env, info.applies)
    asserts.equals(env, None, info.error)
    return analysistest.end(env)

# A target with nothing of its own to analyze has no inputs: one that is not
# Dart, or an executable whose one file a library it depends on lists.
no_inputs_test = analysistest.make(_no_inputs_test_impl)
