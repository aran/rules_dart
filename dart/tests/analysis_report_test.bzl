"""The `dart_analyze` aspect's analysis reports, from every analyzer, against `dart analyze --format=json` from source.

`analysis_reports` builds, for each library it lists, the report
(`dart_analyze_sarif`) of each of the three ways the aspect analyzes: against
summaries, from source through the analysis server's worker, and from source
through a fresh `dart analyze`. Beside them it runs the SDK's own
`dart analyze --format=json` over the same staged sources, as the reference.
`analysis_report_test` compares them.
"""

load("//dart:providers.bzl", "DartInfo")
load("//dart/private:common.bzl", "SDK_ENV")
load("//dart/private:dart_analyze_aspect.bzl", "DartAnalysisConfigInfo", "dart_analyze", "governing_options", "stage_config_project")
load("//dart/private:dart_info.bzl", "analyzed_closure")
load("//dart/private:exec_groups.bzl", "PORTABLE", "PORTABLE_EXEC_GROUPS", "portable_sdk")
load("//dart/private:source_set.bzl", "COPY_TO_DIRECTORY_TOOLCHAINS")

_SUMMARIES = str(Label("//dart:analysis_summaries"))
_WORKER = str(Label("//dart:analysis_worker"))

# The three analyzers, by the flags that pick them.
_MODES = {
    "summaries": {_SUMMARIES: True, _WORKER: True},
    "server": {_SUMMARIES: False, _WORKER: True},
    "cli": {_SUMMARIES: False, _WORKER: False},
}

def _mode_transition(mode):
    def impl(_settings, _attr):
        return _MODES[mode]

    return transition(implementation = impl, inputs = [], outputs = [_SUMMARIES, _WORKER])

_TRANSITIONS = {mode: _mode_transition(mode) for mode in _MODES}

def _upstream_impl(target, ctx):
    """`dart analyze --format=json` over a library's own files staged as `dart_analyze` stages them from source, reporting those files and the options governing them, as the aspect's analyzers do."""
    if DartInfo not in target or ctx.label.repo_name:
        return []
    own = [f for f in target[DefaultInfo].files.to_list() if f.extension == "dart" and f.is_source]
    closure = analyzed_closure([target[DartInfo]])
    sdk = portable_sdk(ctx)
    name = ctx.label.name + ".upstream"
    config = ctx.attr._analysis_config[DartAnalysisConfigInfo]
    staged = stage_config_project(
        ctx,
        config,
        closure.packages.to_list(),
        closure.srcs.to_list() + closure.resources.to_list() + own,
        own,
        name,
        sdk,
    )
    out = ctx.actions.declare_file(name + ".json")
    args = ctx.actions.args()
    args.add("--dart", sdk.dart)
    args.add_all([staged.src_tree], before_each = "--project", map_each = _dirname, expand_directories = False)
    args.add_all(sorted([f.short_path for f in own]), before_each = "--own")
    args.add_all([f.short_path for f in governing_options(config, own)], before_each = "--governing-options")
    args.add("--out", out)
    ctx.actions.run(
        executable = ctx.executable._tool,
        arguments = [args],
        inputs = depset(staged.inputs, transitive = [sdk.files.analyze]),
        outputs = [out],
        mnemonic = "DartUpstreamAnalysis",
        exec_group = PORTABLE,
        env = SDK_ENV,
        progress_message = "Running `dart analyze --format=json` over %{label}",
    )
    return [OutputGroupInfo(upstream_analysis = depset([out]))]

def _dirname(f):
    return f.dirname

_upstream = aspect(
    implementation = _upstream_impl,
    attrs = {
        "_analysis_config": attr.label(
            default = "//dart:analysis_config",
            providers = [DartAnalysisConfigInfo],
        ),
        "_tool": attr.label(
            default = "//dart/private/tools:upstream_analysis",
            executable = True,
            cfg = config.exec(PORTABLE),
        ),
    },
    toolchains = COPY_TO_DIRECTORY_TOOLCHAINS,
    exec_groups = PORTABLE_EXEC_GROUPS,
)

def _single(ctx, target, group):
    files = getattr(target[OutputGroupInfo], group).to_list()
    if len(files) != 1:
        fail("%s: %s has %d files in `%s`, not one" % (ctx.label, target.label, len(files), group))
    return files[0]

def _rlocation(ctx, f):
    return ctx.workspace_name + "/" + f.short_path

def _analysis_reports_impl(ctx):
    entries = []
    files = []
    for i, label in enumerate([t.label for t in ctx.attr.targets]):
        entry = {"label": str(label)}
        for mode in _MODES:
            # One path per mode: the reports of the three configurations have
            # the same `short_path`, and would be one runfile.
            f = ctx.actions.declare_file("%s/%d.%s.sarif" % (ctx.label.name, i, mode))
            ctx.actions.symlink(
                output = f,
                target_file = _single(ctx, getattr(ctx.attr, mode)[i], "dart_analyze_sarif"),
            )
            entry[mode] = _rlocation(ctx, f)
            files.append(f)
        f = _single(ctx, ctx.attr.targets[i], "upstream_analysis")
        entry["upstream"] = _rlocation(ctx, f)
        files.append(f)
        entries.append(entry)
    manifest = ctx.actions.declare_file(ctx.label.name + ".json")
    ctx.actions.write(manifest, json.encode_indent(entries) + "\n")
    return [DefaultInfo(
        files = depset([manifest]),
        runfiles = ctx.runfiles(files = [manifest] + files),
    )]

def _modes(targets):
    return {mode: targets for mode in _MODES}

analysis_reports = rule(
    implementation = _analysis_reports_impl,
    attrs = {
        "targets": attr.label_list(
            doc = "Libraries to analyze, each the reference's: `dart analyze --format=json` over their own files from source.",
            aspects = [_upstream],
            mandatory = True,
        ),
        # The same libraries, each analyzed as one mode of the aspect has it.
        "summaries": attr.label_list(aspects = [dart_analyze], cfg = _TRANSITIONS["summaries"]),
        "server": attr.label_list(aspects = [dart_analyze], cfg = _TRANSITIONS["server"]),
        "cli": attr.label_list(aspects = [dart_analyze], cfg = _TRANSITIONS["cli"]),
    },
    doc = "A JSON manifest of each library's reports: its label, the runfiles path of the report of each analyzer (`summaries`, `server`, `cli`), and of the reference (`upstream`).",
)

def analysis_report_set(name, targets, **kwargs):
    """`analysis_reports` of `targets`, analyzed by every analyzer.

    Args:
      name: The manifest's target.
      targets: The libraries.
      **kwargs: Common attributes.
    """
    analysis_reports(name = name, targets = targets, **(_modes(targets) | kwargs))
