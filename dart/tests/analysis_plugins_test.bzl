"""The `dart_analyze` aspect's reports with analyzer plugins, from every analyzer.

`analysis_plugin_reports` builds, for each library it lists, the report
(`dart_analyze_sarif`) of each way the aspect analyzes (against summaries, by
the plugin analyzer; from source, by the analysis server, as a worker and not,
with the plugin analyzer beside it), all under the `dart_analysis_config`
`config`, and hands on that config's plugin analyzer.
`analysis_plugins_test` reads them.
"""

load("//dart/private:dart_analyze_aspect.bzl", "dart_analyze")

_CONFIG = str(Label("//dart:analysis_config"))
_SUMMARIES = str(Label("//dart:analysis_summaries"))
_WORKER = str(Label("//dart:analysis_worker"))

_MODES = {
    "summaries": {_SUMMARIES: True, _WORKER: True},
    "server": {_SUMMARIES: False, _WORKER: True},
    "cli": {_SUMMARIES: False, _WORKER: False},
}

def _mode_transition(mode):
    def impl(_settings, attr):
        return _MODES[mode] | {_CONFIG: str(attr.config)}

    return transition(implementation = impl, inputs = [], outputs = [_SUMMARIES, _WORKER, _CONFIG])

_TRANSITIONS = {mode: _mode_transition(mode) for mode in _MODES}

def _single(ctx, target, group):
    files = getattr(target[OutputGroupInfo], group).to_list()
    if len(files) != 1:
        fail("%s: %s has %d files in `%s`, not one" % (ctx.label, target.label, len(files), group))
    return files[0]

def _rlocation(ctx, f):
    return ctx.workspace_name + "/" + f.short_path

def _reports_impl(ctx):
    entries = []
    files = []
    for i, label in enumerate([t.label for t in ctx.attr.summaries]):
        entry = {"label": str(label)}
        for mode in _MODES:
            f = ctx.actions.declare_file("%s/%d.%s.sarif" % (ctx.label.name, i, mode))
            ctx.actions.symlink(
                output = f,
                target_file = _single(ctx, getattr(ctx.attr, mode)[i], "dart_analyze_sarif"),
            )
            entry[mode] = _rlocation(ctx, f)
            files.append(f)
        entries.append(entry)
    manifest = ctx.actions.declare_file(ctx.label.name + ".json")
    ctx.actions.write(manifest, json.encode_indent(entries) + "\n")
    return [DefaultInfo(
        files = depset([manifest]),
        runfiles = ctx.runfiles(files = [manifest] + files),
    )]

analysis_plugin_reports_rule = rule(
    implementation = _reports_impl,
    attrs = {
        "config": attr.label(mandatory = True),
        "summaries": attr.label_list(aspects = [dart_analyze], cfg = _TRANSITIONS["summaries"]),
        "server": attr.label_list(aspects = [dart_analyze], cfg = _TRANSITIONS["server"]),
        "cli": attr.label_list(aspects = [dart_analyze], cfg = _TRANSITIONS["cli"]),
    },
    doc = "A JSON manifest of each library's reports under `config`: its label, and the runfiles path of the report of each analyzer (`summaries`, `server`, `cli`).",
)

def analysis_plugin_reports(name, config, targets, **kwargs):
    """`analysis_plugin_reports_rule` of `targets` under `config`, analyzed by every analyzer.

    Args:
      name: The manifest's target.
      config: The `dart_analysis_config` with `plugins`.
      targets: The libraries.
      **kwargs: Common attributes.
    """
    analysis_plugin_reports_rule(
        name = name,
        config = config,
        summaries = targets,
        server = targets,
        cli = targets,
        **kwargs
    )
