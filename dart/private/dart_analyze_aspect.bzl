"""The `dart_analyze` aspect: `dart analyze`, `dart format` and `dart fix` over one staged project.

Applied from the command line, in `.bazelrc`:

    test --aspects=@rules_dart//dart:analyze.bzl%dart_analyze
    test --output_groups=+dart_analyze
    test --output_groups=+dart_format
    common --@rules_dart//dart:analysis_config=//:analysis_config

it checks each Dart target named on the command line (it does not propagate
along `deps`), and only that target's *own* files: its `DefaultInfo` `.dart`
files plus its `DartAnalyzableInfo.entry_srcs`, less any a library it depends
on lists (an executable's `main` inside that library's `lib/`), which that
library's check covers. Each check is its own output group
and its own actions — `dart_analyze` for the analyzer, `dart_format` for the
format check — so a project runs whichever of the two its `--output_groups`
names, and only that one. Its in-repository dependencies are never re-checked
here — each is checked when it is itself a target of the build: under
`analysis_summaries` (the default) their imports resolve through the
dependencies' analyzer summaries and only the target's own files are staged;
with it off they are staged so their imports resolve, and excluded. Targets
in other repositories (pub packages, other Bazel modules) are never checked
here: the module that owns them checks them under its own options. Generated files
(anything not `is_source`) are never checked. The `no-dart-analyze` tag opts a
target out of analysis (its fixes stay available to
`@rules_dart//dart/fix`), and `no-dart-format` out of the format check and its
rewrites; each leaves the other in place.

Options come from the `dart_analysis_config` the `analysis_config` flag names.
Every `analysis_options.yaml` it lists is staged at its real workspace path,
and the SDK's own rule picks the nearest one for each file — exactly what the
IDE does with the same tree. Nothing on the Bazel side decides which options
govern which file. A relative `include:` resolves against the staged copy, so
it can only reach what is staged; the one way to share a yaml that governs no
directory is a `package:` include of a package in the options target's `deps`.
The formatter finds its `formatter:` section by the same walk, so both checks
read one file's options from the same place.

The format check names the target's own files individually and passes the
language version of the target's own package on the command line. That version
selects the formatting style (below 3.7 the old short one), and passing it
keeps the verdict off whatever `package_config.json` entry happens to cover a
staged file — an entrypoint outside `lib/`, say. An executable that states no
package of its own takes the version of the in-repo package whose root contains
its entrypoint, and one containing no such package is formatted at `latest`, as
`dart format` would with nothing to go on.

The format check is two actions. The first runs the formatter and records
what it would change, with the new content, in a changes file
(`changes.dart`), the `dart_format_changes` output group; the second fails when
that file proposes anything, and its stamp is the `dart_format` group. `bazel
run @rules_dart//dart/format` builds the same changes over target patterns
and writes them into the workspace, so the check and the rewrite are one
computation and cannot disagree.

Analysis is two actions the same way. The first writes what the analyzer found
as a SARIF 2.1.0 report (`summary_analyzer/sarif.dart`), the
`dart_analyze_sarif` output group, and fails only when the report could not be
trusted: options enabling an analyzer plugin, a refusal of analysis against
summaries, an analyzer that failed. The second fails when the report holds
anything `dart analyze --fatal-infos` fails on, printing it as `dart analyze`
does, and its stamp is the `dart_analyze` group.

The analyzer's staged project also feeds a `dart fix` action whose changes
file is the `dart_fix_changes` group, built only when asked for; `bazel run
@rules_dart//dart/fix` writes the same changes, so a fix and the analysis it answers can
never see different projects.

`dart_analysis_test` applies this aspect to targets a wildcard cannot reach.
"""

load("@bazel_skylib//rules:common_settings.bzl", "BuildSettingInfo")
load("//dart:providers.bzl", "DartAnalysisOptionsInfo", "DartAnalyzableInfo", "DartInfo")
load("//dart/private:analysis_plugins.bzl", "DartAnalysisPluginsInfo")
load("//dart/private:common.bzl", "PATH_MAPPING", "SDK_ENV", "default_language_version", "merge_package_records", "own_packages", "sdk_path_from_dart")
load("//dart/private:dart_import_check.bzl", "unloaded_srcs_report")
load("//dart/private:dart_info.bzl", "analyzed_closure")
load("//dart/private:dart_module.bzl", "KERNEL_TOOL_ATTR")
load("//dart/private:dart_summary.bzl", "DartSummaryAnalyzerInfo", "SUMMARIES_FLAG", "summary_analyzer_action", "summary_analyzer_execution")
load("//dart/private:exec_groups.bzl", "PORTABLE", "PORTABLE_EXEC_GROUPS", "portable_sdk")
load("//dart/private:project_staging.bzl", "project_layout", "pubspec_stub", "stage_dart_project", "staged_path", "staged_pubspec_paths")
load("//dart/private:resources.bzl", "source_analysis_resources")
load("//dart/private:source_set.bzl", "COPY_TO_DIRECTORY_TOOLCHAINS", "package_record_for_index", "package_record_index")

visibility("//dart/...")

# Analysis and formatting run on the build machine and produce nothing for the
# target, so they run in `PORTABLE`, whose SDK is chosen by the execution
# platform alone, as the codegen rules' is. With the target-platform type, a
# target that transitions to a platform no Dart SDK is registered for (an
# Android bundle, say) failed toolchain resolution before the aspect could even
# see it was not Dart.

_OPTIONS_BASENAME = "analysis_options.yaml"

# A target carrying this tag is not analyzed; `@rules_dart//dart/fix` can
# still fix it.
NO_ANALYZE_TAG = "no-dart-analyze"

# A target carrying this tag is not format-checked or formatted; analysis is
# unaffected.
NO_FORMAT_TAG = "no-dart-format"

DartAnalysisConfigInfo = provider(
    doc = "Every `analysis_options.yaml` in a repository, for the `dart_analyze` aspect.",
    fields = {
        "options_files": "list[File]: every listed `analysis_options.yaml`, staged at its workspace path.",
        "packages": "list[DartPackageInfo]: packages the listed files `include:` by `package:` URI.",
        "files": "list[File]: those packages' sources and resources, staged for resolution only.",
        "data": "list[File]: the listed options' `data`, staged at their workspace paths.",
        "plugins": "struct or None: the analyzer plugins the config supplies (`analysis_plugins.bzl`): `tool`, the plugin analyzer (FilesToRunProvider); `names`, each plugin's name (list[str]); and `agreed`, a File written once the listed options are found to enable exactly those plugins, an input of every analysis running them. None without `plugins`.",
    },
)

def _check_plugin_agreement(ctx, config, plugins):
    """Declares the check that the options `config` lists enable exactly `plugins`; returns the stamp it writes."""
    staged = stage_config_project(ctx, config, [], [], [], ctx.label.name + ".plugins_agree", portable_sdk(ctx))
    stamp = ctx.actions.declare_file(ctx.label.name + ".plugins_agree.stamp")
    args = ctx.actions.args()
    args.add("check-plugins")
    _add_project(args, staged)

    # As its user writes it, but for the canonical name of another repository.
    repo = "@@%s" % ctx.label.repo_name if ctx.label.repo_name else ""
    args.add("--config", "%s//%s:%s" % (repo, ctx.label.package, ctx.label.name))
    args.add_all([f.short_path for f in config.options_files], before_each = "--listed-options")
    args.add("--stamp", stamp)
    ctx.actions.run(
        executable = plugins.tool,
        arguments = [args],
        inputs = staged.inputs,
        outputs = [stamp],
        mnemonic = "DartAnalysisPlugins",
        exec_group = PORTABLE,
        progress_message = "Checking the analyzer plugins %{label} supplies",
        execution_requirements = PATH_MAPPING,
    )
    return stamp

def _dart_analysis_config_impl(ctx):
    options_files = []
    packages = []
    files = []
    data = []
    seen = {}
    for t in ctx.attr.options:
        opts = t[DartAnalysisOptionsInfo]
        f = opts.file

        # Options govern the files beneath them, and only this repository's
        # files are analyzed here. A shared ruleset from another module is used
        # the Dart way: `include:` it from an options file of this repository,
        # with the ruleset's package in that target's `deps`.
        if t.label.repo_name != ctx.label.repo_name or f.short_path.startswith("../"):
            fail(("%s: %s is in another repository, so the directory it would " +
                  "govern is never analyzed here. Include its ruleset from a " +
                  "`dart_analysis_options` in this repository instead.") % (ctx.label, t.label))

        # The analyzer finds options by name, walking up from each file. A file
        # named anything else would be staged and never read.
        if f.basename != _OPTIONS_BASENAME:
            fail(("%s: %s names `%s`. The analyzer only finds options files " +
                  "named `%s`, in the directory whose files they govern.") %
                 (ctx.label, t.label, f.short_path, _OPTIONS_BASENAME))
        if f.short_path in seen:
            fail("%s: `%s` is listed twice, by %s and %s." % (ctx.label, f.short_path, seen[f.short_path], t.label))
        seen[f.short_path] = t.label

        options_files.append(f)
        packages.extend(opts.packages)
        files.extend(opts.transitive_srcs.to_list() + opts.transitive_resources.to_list())
        for d in getattr(opts, "data", []):
            if d.short_path.startswith("../"):
                fail("%s: %s lists %s, of another repository, in `data`: only this repository's files are staged at their workspace paths." % (ctx.label, t.label, d.short_path))
            if d.basename in (_OPTIONS_BASENAME, "pubspec.yaml"):
                fail(("%s: %s lists `%s` in `data`. Analysis stages each `%s` from `options` and writes " +
                      "each package's `pubspec.yaml` itself.") % (ctx.label, t.label, d.short_path, d.basename))
            if d.short_path in seen:
                fail("%s: `%s` is listed twice, by %s and %s." % (ctx.label, d.short_path, seen[d.short_path], t.label))
            seen[d.short_path] = t.label
            data.append(d)

    config = struct(options_files = options_files, packages = packages, files = files, data = data)
    plugins = None
    if ctx.attr.plugin_analyzer:
        analyzer = ctx.attr.plugin_analyzer[DartAnalysisPluginsInfo]
        plugins = struct(
            tool = analyzer.tool,
            names = analyzer.names,
            agreed = _check_plugin_agreement(ctx, config, analyzer),
        )
    return [DartAnalysisConfigInfo(
        options_files = options_files,
        packages = packages,
        files = files,
        data = data,
        plugins = plugins,
    )]

# `dart_analysis_config` (`dart_analysis_config.bzl`), which declares the
# plugin analyzer it names.
dart_analysis_config_rule = rule(
    implementation = _dart_analysis_config_impl,
    attrs = {
        "options": attr.label_list(
            doc = (
                "Every `dart_analysis_options` in this repository. Each file " +
                "must be named `analysis_options.yaml`; it governs the files " +
                "below its directory up to the next listed one, as in the IDE."
            ),
            providers = [DartAnalysisOptionsInfo],
        ),
        "plugin_analyzer": attr.label(
            doc = "The plugin analyzer the macro declares for its `plugins`, built for the host analysis runs on.",
            providers = [DartAnalysisPluginsInfo],
            cfg = config.exec(PORTABLE),
        ),
    },
    exec_groups = PORTABLE_EXEC_GROUPS,
    toolchains = COPY_TO_DIRECTORY_TOOLCHAINS,
    provides = [DartAnalysisConfigInfo],
    doc = "Lists a repository's analysis options for the `dart_analyze` aspect; see `dart_analysis_config`.",
)

def _wrapper_options(excluded):
    """The `analysis_options.yaml` at the staged project root.

    It governs nothing the user wrote: every checked file sits under `src/`,
    where the nearest listed options file applies (or none, meaning the SDK
    defaults — it has no `formatter:` section either). What it contributes is
    its `exclude` list, which the analyzer applies across the nested options
    files below it, and a stop for the analyzer's and the formatter's otherwise
    unbounded walk up for options: without it, a file no listed options govern
    would be judged by whatever `analysis_options.yaml` sits above the staged
    project — nothing under a sandbox, the workspace's own in the execroot.
    """
    lines = ["# rules_dart: staged project root"]
    if excluded:
        lines.append("analyzer:")
        lines.append("  exclude:")
        for path in excluded:
            lines.append('    - "%s"' % path)
    return "\n".join(lines) + "\n"

def _write_options_excluding_unloaded(ctx, options, report, name, output):
    """Writes the project's options, `options`, leaving out what `report` says the program does not load."""
    base = ctx.actions.declare_file(name + ".unloaded_excluded_from")
    ctx.actions.write(base, options)
    args = ctx.actions.args()
    args.add("exclude-unloaded")
    args.add("--report", report)
    args.add("--options", base)
    args.add("--output", output)
    ctx.actions.run(
        executable = ctx.executable._kernel_tool,
        arguments = [args],
        inputs = [report, base],
        outputs = [output],
        mnemonic = "DartAnalysisOptions",
        exec_group = PORTABLE,
        progress_message = "Leaving out what the program of %{label} does not load",
        execution_requirements = PATH_MAPPING,
    )

def _own_file_args(f):
    return ["--own", f.path, "--own-short-path", f.short_path]

def _list_own_files(ctx, own, report, output):
    """Writes the `short_path` of each Dart file of `own`, a directory's among them, but those `report`, if any, says the program does not load."""
    args = ctx.actions.args()
    args.use_param_file("@%s", use_always = True)
    args.set_param_file_format("multiline")
    if report != None:
        args.add("--report", report)
    args.add_all(own, map_each = _own_file_args, expand_directories = False)
    args.add("--output", output)
    ctx.actions.run(
        executable = ctx.executable._kernel_tool,
        arguments = ["own-files", args],
        # A file is named by its path alone; a directory's files are listed.
        inputs = ([report] if report != None else []) + [f for f in own if f.is_directory],
        outputs = [output],
        mnemonic = "DartAnalysisOwnFiles",
        exec_group = PORTABLE,
        progress_message = "Listing the Dart sources of %{label}",
        execution_requirements = PATH_MAPPING,
    )

def _own_files_list(ctx, own, unloaded_report):
    """`own_files.txt`, as `stage_dart_project` takes an extra file: what `StagedProject.ownFiles` reads."""
    own = sorted(own, key = lambda f: f.short_path)
    if unloaded_report == None and not [f for f in own if f.is_directory]:
        return "".join([f.short_path + "\n" for f in own])
    return lambda output: _list_own_files(ctx, own, unloaded_report, output)

def governing_options(config, own):
    """The options files `config` lists that govern one of the Files `own`: for each, the nearest above it.

    They are the main repository's, and govern only its files: a file of
    another repository has the SDK's default options.

    Args:
      config: The `DartAnalysisConfigInfo` listing the options files.
      own: The Files being checked.

    Returns:
      Those options files, in `config`'s order.
    """
    by_dir = {f.short_path.rpartition("/")[0]: f for f in config.options_files}
    governing = {}
    for f in own:
        if f.short_path.startswith("../"):
            continue
        parts = f.short_path.split("/")[:-1]
        for n in range(len(parts), -1, -1):
            options = by_dir.get("/".join(parts[:n]))
            if options != None:
                governing[options.short_path] = options
                break
    return [f for f in config.options_files if f.short_path in governing]

def _add_checked_files(args, config, own):
    """Names to the analysis, each by its workspace path, the files it checks: `own`, and the options files governing them.

    It reports diagnostics of those files alone. The staged project excludes
    everything else, but options enabling a legacy analyzer plugin give their
    directory an analysis context of its own, which the exclusion does not
    reach. It refuses an options file among them enabling a plugin, which it
    never runs (`summary_analyzer/plugins.dart`), alike in either analyzer.
    """
    args.add_all(sorted([f.short_path for f in own]), before_each = "--own")
    args.add_all(
        [f.short_path for f in governing_options(config, own)],
        before_each = "--governing-options",
    )

def stage_config_project(ctx, config, packages, files, own, name, dart_sdk_info, unloaded_report = None, list_own = False):
    """Stages a project holding every options file `config` lists.

    The one place a project is laid out for options to be found in: the
    `dart_analyze` aspect stages its target here for analysis, fixes and the
    format check, so none of them can see different settings for the same
    file. Every listed `analysis_options.yaml`, and its `data`,
    sits at its workspace path under `src/`, with the packages its `include:`s
    resolve against, and the wrapper above them all ends the walk up for
    options inside the project.

    Args:
      ctx: The rule or aspect context (must carry `COPY_TO_DIRECTORY_TOOLCHAINS`).
      config: The `DartAnalysisConfigInfo` to stage.
      packages: `DartPackageInfo` records the staged files need, besides the
        config's own.
      files: Files to stage besides the config's.
      own: The Files being checked; everything else staged is excluded from
        analysis, but for the options files governing one of them.
      name: Prefix for the staged paths.
      dart_sdk_info: The toolchain's `DartSdkInfo` (see `pubspec_stub`).
      unloaded_report: The `unloaded_srcs_report` of an executable: those of
        `own` its program does not load are excluded too, since what they
        import need not resolve here. `None` excludes none.
      list_own: Whether to write `own_files.txt`, those of `own` its program
        loads, for a program of another rule set's to read: options may
        exclude some of them from the project's analyzed files.

    Returns:
      The `stage_dart_project` struct.
    """
    packages = merge_package_records(packages + config.packages)
    layout = project_layout(packages, files + config.files + config.options_files + config.data, own)
    own_set = {f.path: True for f in own}

    # Everything else under `src/` is there to resolve against, and excluded —
    # except the options files governing one of the own files. Their own
    # diagnostics (an `include:` that does not resolve, an unknown lint)
    # belong to every target whose files they govern, and to no other.
    governing = {f.path: True for f in governing_options(config, own)}
    excluded = {}
    for f in layout.src_files:
        if f.path in own_set or f.path in governing:
            continue
        excluded[staged_path(f.short_path)] = True
    excluded = sorted(excluded.keys()) + staged_pubspec_paths(layout)
    options = _wrapper_options(excluded)

    return stage_dart_project(
        ctx,
        layout,
        dart_sdk_info,
        extra_proj_files = {
            "pubspec.yaml": pubspec_stub(packages, dart_sdk_info),
            # A fetched package is staged whole, so analysis can tell a file
            # missing from it (`doc_imports.dart`).
            "fetched_packages.txt": "".join(sorted([
                pkg.package_name + "\n"
                for pkg in packages
                if pkg.fetched_identity != None
            ])),
            _OPTIONS_BASENAME: options if unloaded_report == None else (
                lambda output: _write_options_excluding_unloaded(ctx, options, unloaded_report, name, output)
            ),
        } | ({"own_files.txt": _own_files_list(ctx, own, unloaded_report)} if list_own else {}),
        name = name,
    )

def _project_dir(src_tree):
    return src_tree.dirname

def _add_project(args, staged):
    args.add_all([staged.src_tree], before_each = "--project", map_each = _project_dir, expand_directories = False)

def _analyzer(ctx):
    """How the analyze and fix actions run their analyzer.

    Under `analysis_worker` (the default), in a persistent worker that keeps
    the analysis server, hosted by `analysis_host.dart`, across requests: the
    host is the worker's own argument, and everything else is a request's.
    Off, a fresh `dart analyze` or `dart fix` per action.

    Args:
      ctx: The aspect's context.

    Returns:
      A struct: `startup` and `request` `Args`, the `tools` to add, and the
      `execution_requirements`.
    """
    startup = ctx.actions.args()
    request = ctx.actions.args()
    if not ctx.attr._analysis_worker[BuildSettingInfo].value:
        return struct(startup = startup, request = request, tools = [], execution_requirements = PATH_MAPPING)
    startup.add("--host", ctx.file._analysis_host)
    request.use_param_file("@%s", use_always = True)
    request.set_param_file_format("multiline")
    return struct(
        startup = startup,
        request = request,
        tools = [ctx.file._analysis_host],
        execution_requirements = PATH_MAPPING | {
            "requires-worker-protocol": "proto",
            "supports-workers": "1",
        },
    )

def _analyze_plugins(ctx, name, staged, own, sdk_inputs, resource_set, plugins):
    """Declares the action running the analyzer plugins `plugins` supplies over `own`, from source; returns the report it writes.

    The analysis server runs no plugin: what they report on the target's
    own files joins its report (`analyze_runner.dart`).
    """
    dart_sdk_info = portable_sdk(ctx)
    report = ctx.actions.declare_file(name + ".plugins.sarif")
    args = ctx.actions.args()
    args.add("analyze-plugins")
    _add_project(args, staged)
    args.add_all([dart_sdk_info.dart], before_each = "--sdk", map_each = sdk_path_from_dart)
    args.add("--sdk-version", dart_sdk_info.version)
    args.add_all(sorted([f.short_path for f in own]), before_each = "--own")
    args.add("--report", report)
    ctx.actions.run(
        executable = plugins.tool,
        arguments = [args],
        inputs = depset(direct = staged.inputs + [plugins.agreed], transitive = [sdk_inputs]),
        outputs = [report],
        mnemonic = "DartAnalyzePlugins",
        exec_group = PORTABLE,
        resource_set = resource_set,
        progress_message = "Running the analyzer plugins over the Dart sources of %{label}",
        env = SDK_ENV,
        execution_requirements = summary_analyzer_execution(ctx, args),
    )
    return report

def _analyze(ctx, name, staged, own, sdk_inputs, resource_set, plugins):
    """Declares the `dart analyze` action, and the plugins' beside it; returns the report it writes."""
    dart_sdk_info = portable_sdk(ctx)
    report = ctx.actions.declare_file(name + ".sarif")
    analyzer = _analyzer(ctx)
    args = analyzer.request
    args.add("--dart", dart_sdk_info.dart)
    _add_project(args, staged)
    _add_checked_files(args, ctx.attr._analysis_config[DartAnalysisConfigInfo], own)
    args.add("--sdk-version", dart_sdk_info.version)
    args.add("--report", report)
    plugin_reports = []
    if plugins:
        plugin_reports.append(_analyze_plugins(ctx, name, staged, own, sdk_inputs, resource_set, plugins))
        args.add_all(plugins.names, before_each = "--plugin")
        args.add_all(plugin_reports, before_each = "--plugin-report")
    ctx.actions.run(
        executable = ctx.executable._analyze_tool,
        arguments = [analyzer.startup, args],
        inputs = depset(direct = staged.inputs + plugin_reports, transitive = [sdk_inputs]),
        tools = analyzer.tools,
        outputs = [report],
        mnemonic = "DartAnalyze",
        exec_group = PORTABLE,
        resource_set = resource_set,
        progress_message = "Analyzing Dart sources of %{label}",
        env = SDK_ENV,
        execution_requirements = analyzer.execution_requirements,
    )
    return report

def _analyze_against_summaries(ctx, name, inputs, analyzer, plugins):
    """Declares the analysis of a target's own files against the summaries of what it depends on; returns the report it writes.

    `inputs` is the target's `summary_analysis_inputs`: an edit that leaves a
    dependency's summary unchanged does not re-run this action. With the
    analyzer plugins `plugins` supplies, the plugin analyzer runs in place of
    the summary analyzer.
    """
    report = ctx.actions.declare_file(name + ".sarif")
    all_inputs = inputs.inputs
    if plugins:
        analyzer = struct(tool = plugins.tool)
        all_inputs = depset([plugins.agreed], transitive = [all_inputs])
    args = ctx.actions.args()
    args.add("analyze")
    args.add_all([inputs.project], before_each = "--project", map_each = _project_dir, expand_directories = False)
    args.add("--sdk-summary", inputs.sdk_summary)
    args.add_all(inputs.summaries, before_each = "--summary")
    _add_checked_files(args, ctx.attr._analysis_config[DartAnalysisConfigInfo], inputs.srcs)
    args.add("--sdk-version", portable_sdk(ctx).version)
    args.add("--report", report)
    summary_analyzer_action(
        ctx,
        analyzer,
        args,
        all_inputs,
        [report],
        "DartAnalyze",
        "Analyzing Dart sources of %{label} against summaries",
    )
    return report

def _analysis_check(ctx, name, report):
    """Declares the analysis check over `report`; returns the stamp it writes when the report holds nothing `dart analyze --fatal-infos` fails on."""
    stamp = ctx.actions.declare_file(name + ".analyzed")
    args = ctx.actions.args()
    args.add("--report", report)
    args.add("--stamp", stamp)
    args.add("--fatal-infos")
    ctx.actions.run(
        executable = ctx.executable._analysis_check_tool,
        arguments = [args],
        inputs = [report],
        outputs = [stamp],
        mnemonic = "DartAnalysisCheck",
        exec_group = PORTABLE,
        progress_message = "Checking Dart analysis of %{label}",
        execution_requirements = PATH_MAPPING,
    )
    return stamp

def _format_language_versions(info, own_paths, default):
    """Groups a target's own files by the language version to format them at.

    The version is the one Dart itself would use: the version of the package
    whose root directory contains the file, `test/` and `bin/` included, not
    only `lib/`. A library states its package; an executable's entrypoint
    belongs to whichever in-repo package's root contains it — the package it
    sits in, not a dependency's — unless the executable states its own package,
    which then has a record like a library's. Formatting it at the SDK's newest version
    instead would demand a style the package's own `dart format` never produces
    once a package states a version below 3.7.

    Args:
      info: The target's `DartInfo` closure.
      own_paths: `short_path`s of the target's own files.
      default: The version of a package that states none
        (`default_language_version`).

    Returns:
      Dict of language version to the paths to format at it.
    """
    own = own_packages(info)
    if len(own) == 1:
        return {own[0].language_version or default: own_paths}

    # Several own packages are told apart by root like an entrypoint's.
    roots = own or [
        p
        for p in info.transitive_packages.to_list()
        if not p.package_root.startswith("../")
    ]
    groups = {}
    for path in own_paths:
        best = None
        for p in roots:
            if p.package_root == "" or path.startswith(p.package_root + "/"):
                if best == None or len(p.package_root) > len(best.package_root):
                    best = p
        version = (best.language_version if best else "") or default
        groups.setdefault(version, []).append(path)
    return groups

def _label(ctx):
    """The target's label as its user writes it: the aspect sees only this repository's."""
    return "//%s:%s" % (ctx.label.package, ctx.label.name)

def _format(ctx, name, staged, sdk_inputs, own_paths, language_version):
    """Declares a `dart format` action; returns the changes file it writes.

    Files are named individually rather than by handing the formatter the
    project: the staged tree also holds the rulesets the options include,
    none of which are this target's to format.

    `staged` is a project of its own, holding the target's files and the
    options alone. The formatter reads nothing else: its options come from the
    walk up from each file, and its language version from the command line.
    Staging the dependencies too, as the analyzer needs, would make an edit to
    any of them re-run this check on every target above it, with nothing it
    reads changed.
    """
    dart_sdk_info = portable_sdk(ctx)
    manifest = ctx.actions.declare_file(name + ".format_manifest")
    ctx.actions.write(
        output = manifest,
        content = "".join(["src/%s\n" % p for p in own_paths]),
    )
    changes = ctx.actions.declare_file(name + ".format.json")
    args = ctx.actions.args()
    args.add("--dart", dart_sdk_info.dart)
    _add_project(args, staged)
    args.add("--manifest", manifest)
    args.add("--changes", changes)
    args.add("--label", _label(ctx))

    # Always explicit, so no staged config can answer instead.
    args.add("--language-version", language_version)
    ctx.actions.run(
        executable = ctx.executable._format_tool,
        arguments = [args],
        inputs = depset(direct = staged.inputs + [manifest], transitive = [sdk_inputs]),
        outputs = [changes],
        mnemonic = "DartFormat",
        exec_group = PORTABLE,
        progress_message = "Formatting Dart sources of %{label}",
        env = SDK_ENV,
        execution_requirements = PATH_MAPPING,
    )
    return changes

def _format_check(ctx, name, changes):
    """Declares the format check over `changes`; returns the stamp it writes when they propose nothing."""
    stamp = ctx.actions.declare_file(name + ".formatted")
    args = ctx.actions.args()
    args.add_all(changes, before_each = "--changes")
    args.add("--stamp", stamp)
    ctx.actions.run(
        executable = ctx.executable._format_check_tool,
        arguments = [args],
        inputs = changes,
        outputs = [stamp],
        mnemonic = "DartFormatCheck",
        exec_group = PORTABLE,
        progress_message = "Checking Dart formatting of %{label}",
        execution_requirements = PATH_MAPPING,
    )
    return stamp

def _summaries_error(label, analyzer, info):
    """Why analysis against `info.summaries` cannot run, or None.

    Read from the provider the analysis stages, so a target reaches its
    libraries' summaries however its rule came by them (through another rule
    set's aspect, say), and an executable's analysis-only dependencies (a
    `sky_engine`) are among them.
    """
    if not analyzer.enabled:
        return ("%s: analysis against analyzer summaries is off " +
                "(`%s`), so no library's summary is built. Build without that flag.") % (label, SUMMARIES_FLAG)
    if analyzer.error != None:
        return analyzer.error
    summaries = getattr(info, "summaries", None)
    if summaries == None:
        return ("%s: its `DartInfo` was not built by `dart_info()` (or `DartAnalyzableInfo` by " +
                "`dart_analyzable_info()`) and carries no analyzer summaries, which analysis " +
                "against summaries (`--@rules_dart//dart:analysis_summaries`, on by default) " +
                "reads. Build it with the constructors in `@rules_dart//dart:utils.bzl`, or " +
                "build with %s.") % (label, SUMMARIES_FLAG)
    return summaries.error

def _listed_by_dependencies(info, own):
    """The paths among an executable's `own` that a library `info` reaches lists among its sources.

    That library's analysis checks such a file (an executable's `main` that
    the library it depends on also lists, say), and an analysis against
    summaries could not: the analyzer reads the file's library from that
    library's summary, not from the file. Only a file under the `lib/` of a
    package in the closure has the `package:` URI a summary is keyed by, and
    the target's own package sources are its own, so the closure's sources are
    flattened only when a file is both: an entrypoint inside a dependency's
    `lib/`. A file the executable lists among its own package sources, or a
    library's own source, is not left out even when a dependency lists it
    too; the summary analyzer refuses that, naming the file.
    """
    mine = {f.path: None for f in getattr(info, "srcs", [])}
    index = package_record_index(info.transitive_packages.to_list())
    candidates = [
        path
        for path, f in own.items()
        if path not in mine and package_record_for_index(f.short_path, index) != None
    ]
    if not candidates:
        return []
    listed = {f.path: None for f in info.transitive_srcs.to_list()}
    return [path for path in candidates if path in listed]

def _own_files(target, main_repository_only, generated):
    """What of `target` an analysis checks, or None for a target with nothing to check.

    A target's own files are its `DefaultInfo` Dart files — a library's
    sources, which for a `flutter_library` are its package's `lib/`, and with
    `generated` a directory among them, which holds what a generator names only
    as it runs or a whole package — plus an
    executable's entrypoints, which no package can name, less those a library
    it depends on lists, which that library checks. Which repositories'
    targets and which of their files to check is the caller's choice.

    Args:
      target: The target to check.
      main_repository_only: Whether to leave out files of other repositories
        than the main one, which `dart_analyze` never checks nor fixes.
      generated: Whether generated files are among the own files: their code
        is the target's to analyze, but not for `dart_analyze` to lint, fix
        or format.

    Returns:
      `struct(info, entry, own)`: the `DartInfo` closure the analysis stages,
      the executable's entrypoints, and the own Files, directories of them
      among them, by path.
    """

    # Checked here, not with `required_providers`: that matches only rules that
    # advertise the provider via `provides`, which dart_library and downstream
    # producers do not.
    if DartInfo not in target and DartAnalyzableInfo not in target:
        return None
    if DartAnalyzableInfo in target:
        info = target[DartAnalyzableInfo].dart_info
        entry = target[DartAnalyzableInfo].entry_srcs.to_list()

        # A package's own `lib/` files, which a target's `DefaultInfo` (a web
        # bundle, a test executable) need not list.
        package_srcs = list(info.srcs)
    else:
        info = target[DartInfo]
        entry = []
        package_srcs = []

    # Of the directories, those of sources: a web program's output is one too.
    source_dirs = {f.path: None for f in getattr(info, "srcs", []) if generated and f.is_directory}
    listed = [
        f
        for f in target[DefaultInfo].files.to_list()
        if f.path in source_dirs or (f.extension == "dart" and not f.is_directory)
    ]
    own = {}
    for f in listed + entry + package_srcs:
        if (generated or f.is_source) and not (main_repository_only and f.short_path.startswith("../")):
            own[f.path] = f
    if DartAnalyzableInfo in target:
        theirs = _listed_by_dependencies(info, own)
        for path in theirs:
            own.pop(path)
        entry = [f for f in entry if f.path not in theirs]
    if not own:
        return None
    return struct(info = info, entry = entry, own = own)

def _summary_inputs(ctx, target, name, selected, list_own = False):
    analyzer = ctx.attr._summary_analyzer[DartSummaryAnalyzerInfo]
    own = selected.own.values()
    error = _summaries_error(target.label, analyzer, selected.info)
    if error != None:
        return struct(error = error, project = None, inputs = None, sdk_summary = None, summaries = None, srcs = own)
    summaries = selected.info.summaries

    # The staged project holds the target's own files, generated ones among
    # them (no summary holds a target's own parts), and the options; every
    # other library resolves from a summary.
    mine = getattr(selected.info, "srcs", [])
    staged = stage_config_project(
        ctx,
        ctx.attr._analysis_config[DartAnalysisConfigInfo],
        selected.info.transitive_packages.to_list(),
        mine + selected.entry + own,
        own,
        name,
        portable_sdk(ctx),
        unloaded_report = unloaded_srcs_report(target),
        list_own = list_own,
    )
    sdk_summary = summaries.sdk or analyzer.sdk_summary
    return struct(
        error = None,
        project = staged.src_tree,
        inputs = depset(staged.inputs + [sdk_summary], transitive = [summaries.deps]),
        sdk_summary = sdk_summary,
        summaries = summaries.deps,
        srcs = own,
    )

def summary_analysis_inputs(ctx, target, name):
    """What an analysis of `target`'s own files against its dependencies' analyzer summaries reads.

    For a rule or an aspect of another rule set running a program of its own
    on the resolved Dart SDK's `package:analyzer` (`@rules_dart//dart:analyzer`,
    with `@rules_dart//dart/analysis` to build the context), as `dart_analyze`
    runs the summary analyzer: one action per target, reading only that
    target's own files, so it re-runs only when they or a declaration they can
    see change. The rule or aspect merges `SUMMARY_ANALYSIS_ATTRS` into its
    `attrs`, takes `exec_groups = PORTABLE_EXEC_GROUPS`, lists
    `COPY_TO_DIRECTORY_TOOLCHAINS` among its `toolchains`, and runs its
    program in the `PORTABLE` execution group, built with
    `cfg = config.exec(PORTABLE)`.

    It serves a target in any repository, the main one or another, and from a
    rule or aspect in any module. Which targets to analyze is the caller's
    choice: an aspect walking `deps` into pub packages, which it would not
    analyze, checks `target.label.repo_name` itself, as `dart_analyze` does.

    A summary is read only by the analyzer that wrote it, the summary analyzer
    of the SDK's analyzer toolchain, which is why the program is built on
    `@rules_dart//dart:analyzer` and nothing else. It holds a library's
    declarations and nothing informative: an element of a dependency has no
    doc comment and no offset into its source.

    The target's own files are the `.dart` files of its `DefaultInfo`,
    generated ones and those in a directory of its sources among them, and an
    executable's entrypoints, less a file a
    library it depends on lists (an executable's `main` inside that library's
    `lib/`): the analyzer would read that file's library from the library's
    summary, and the library's own analysis checks it. The program asks
    `StagedProject`, of `@rules_dart//dart/analysis`, for them
    (`ownFiles`) and for the `short_path` of each (`shortPathOf`): where the
    project holds a file is not for a caller to work out. Options listed by
    `--@rules_dart//dart:analysis_config` govern the main repository's files,
    and another repository's have the SDK's defaults; a file they `exclude:`
    is still the target's own. A caller after hand-written files alone, as a
    linter is, passes its program the `short_path` of each of `srcs` that
    `is_source`.

    Args:
      ctx: The rule's or aspect's context.
      target: The target to analyze: the target the aspect is applied to, or
        one of the rule's attributes.
      name: What the declared files' names start with, unique among the
        files declared in the package: `ctx.label.name + ".<your check>"`,
        and per target for a rule analyzing several.

    Returns:
      None for a target with nothing of its own to analyze: no `DartInfo` or
      `DartAnalyzableInfo`, or no own file (an executable whose one file a
      library it depends on lists). Otherwise a struct:

      - `error`: why the analysis cannot run (summaries off, no analyzer
        toolchain for the SDK, a dependency without summaries), naming the
        fix, or None. The other fields are None when it is set, but `srcs`;
        the caller fails with it or skips the target.
      - `project`: the staged project's `src` directory, a tree artifact. The
        project directory, which `summaryContextCollection` and
        `StagedProject` take, is `project.dirname`; under path mapping, pass
        it with `map_each` and `expand_directories = False`.
      - `sdk_summary`: the SDK's summary File (with Flutter's `sky_engine`
        reached, the one adding its `dart:ui`).
      - `summaries`: depset of the dependencies' summary Files.
      - `inputs`: depset of everything the analysis reads: the action's inputs.
      - `srcs`: the target's own Files, generated ones included. One may be a
        directory (`is_directory`), whose files only an action can list: the
        program finds each `.dart` file in it among `ownFiles`.
    """
    selected = _own_files(target, main_repository_only = False, generated = True)
    if selected == None:
        return None
    return _summary_inputs(ctx, target, name, selected, list_own = True)

# What a rule or aspect calling `summary_analysis_inputs` merges into its `attrs`.
SUMMARY_ANALYSIS_ATTRS = KERNEL_TOOL_ATTR | {
    "_summary_analyzer": attr.label(
        default = "//dart/private:summary_analyzer",
        providers = [DartSummaryAnalyzerInfo],
        cfg = config.exec(PORTABLE),
    ),
    "_analysis_config": attr.label(
        default = "//dart:analysis_config",
        providers = [DartAnalysisConfigInfo],
    ),
}

def _dart_analyze_aspect_impl(target, ctx):
    # The main repository's targets alone: another repository's are its
    # authors' to check, and fixes could not be written back to them.
    if target.label.repo_name:
        return []
    selected = _own_files(target, main_repository_only = True, generated = False)
    if selected == None:
        return []
    info = selected.info
    entry = selected.entry
    own = selected.own
    own_paths = sorted([f.short_path for f in own.values()])

    name = ctx.label.name + ".dart_analyze"
    config = ctx.attr._analysis_config[DartAnalysisConfigInfo]

    # From source, the analyzer reads what compiles the target and what only
    # it reads: a `sky_engine` named in a dependency's `analysis_deps`.
    closure = analyzed_closure([info])
    srcs = closure.srcs.to_list()

    # What analyzing the whole program reserves (resources.bzl), by how many
    # Dart files it can see.
    resource_set = source_analysis_resources(len({
        f.path: None
        for f in srcs + entry + own.values()
        if f.extension == "dart"
    }))
    unloaded_report = unloaded_srcs_report(target)
    staged = stage_config_project(
        ctx,
        config,
        closure.packages.to_list(),
        srcs + closure.resources.to_list() + entry + own.values(),
        own.values(),
        name,
        portable_sdk(ctx),
        unloaded_report = unloaded_report,
    )

    dart_sdk_info = portable_sdk(ctx)
    sdk_inputs = dart_sdk_info.files.analyze

    tags = getattr(ctx.rule.attr, "tags", [])
    groups = {}
    analyzer = ctx.attr._summary_analyzer[DartSummaryAnalyzerInfo]
    if NO_ANALYZE_TAG not in tags:
        if analyzer.enabled:
            inputs = _summary_inputs(ctx, target, name + ".summaries", selected)
            if inputs.error != None:
                fail(inputs.error)
            report = _analyze_against_summaries(ctx, name, inputs, analyzer, config.plugins)
        else:
            report = _analyze(ctx, name, staged, own.values(), sdk_inputs, resource_set, config.plugins)
        groups["dart_analyze_sarif"] = depset([report])
        groups["dart_analyze"] = depset([_analysis_check(ctx, name, report)])
    if NO_FORMAT_TAG not in tags:
        by_version = _format_language_versions(info, own_paths, default_language_version(dart_sdk_info))
        format_staged = stage_config_project(ctx, config, [], own.values(), own.values(), name + ".format", dart_sdk_info)
        changes = [
            _format(
                ctx,
                name if len(by_version) == 1 else "%s.%s" % (name, version),
                format_staged,
                dart_sdk_info.files.format,
                paths,
                version,
            )
            for version, paths in sorted(by_version.items())
        ]
        groups["dart_format_changes"] = depset(changes)
        groups["dart_format"] = depset([_format_check(ctx, name, changes)])

    # Write-back is limited to the target's own hand-written files, decided
    # from Bazel's record of what each file is rather than from its name:
    # `dart fix`'s built-in generated-file skip matches `*.g.dart` and nothing
    # else, so a `.freezed.dart` part would otherwise be rewritten.
    eligible = ctx.actions.declare_file(name + ".eligible")
    ctx.actions.write(
        output = eligible,
        content = "".join(["src/%s\t%s\n" % (p, p) for p in own_paths]),
    )

    # Named for the codes, since one build can also ask for every fix, through
    # a rule that applies `dart_analyze`.
    codes = [code for code in getattr(ctx.attr, "fix_codes", "").split(",") if code]
    fix_name = name + ("." + str(hash(",".join(codes))) if codes else "")
    fix_changes = ctx.actions.declare_file(fix_name + ".fix.json")
    scratch = ctx.actions.declare_directory(fix_name + ".scratch")
    fix_analyzer = _analyzer(ctx)
    fix_args = fix_analyzer.request
    fix_args.add("--dart", dart_sdk_info.dart)
    _add_project(fix_args, staged)
    fix_args.add_all([scratch], before_each = "--scratch", expand_directories = False)
    fix_args.add("--changes", fix_changes)
    fix_args.add("--label", _label(ctx))
    fix_args.add("--eligible", eligible)
    fix_args.add_all(codes, before_each = "--code")
    ctx.actions.run(
        executable = ctx.executable._fix_tool,
        arguments = [fix_analyzer.startup, fix_args],
        inputs = depset(direct = staged.inputs + [eligible], transitive = [sdk_inputs]),
        tools = fix_analyzer.tools,
        outputs = [fix_changes, scratch],
        mnemonic = "DartFix",
        exec_group = PORTABLE,
        resource_set = resource_set,
        progress_message = "Computing Dart fixes for %{label}",
        env = SDK_ENV,
        execution_requirements = fix_analyzer.execution_requirements,
    )

    groups["dart_fix_changes"] = depset([fix_changes])
    if hasattr(ctx.attr, "fix_codes"):
        # `dart_write_back`: groups no other aspect makes, by which its tool
        # tells its changes from those `dart_analyze` makes in the same build.
        groups = {
            "dart_write_back_" + group: files
            for group, files in groups.items()
            if group.endswith("_changes")
        }
    return [OutputGroupInfo(**groups)]

_ANALYZE_ATTRS = SUMMARY_ANALYSIS_ATTRS | {
    "_analysis_host": attr.label(
        default = "//dart/private/tools:analysis_host.dart",
        allow_single_file = True,
    ),
    "_analysis_worker": attr.label(
        default = "//dart:analysis_worker",
    ),
    "_analyze_tool": attr.label(
        default = "//dart/private/tools:analyze_runner",
        executable = True,
        cfg = config.exec(PORTABLE),
    ),
    "_analysis_check_tool": attr.label(
        default = "//dart/private/tools:analysis_check",
        executable = True,
        cfg = config.exec(PORTABLE),
    ),
    "_fix_tool": attr.label(
        default = "//dart/private/tools:fix_runner",
        executable = True,
        cfg = config.exec(PORTABLE),
    ),
    "_format_tool": attr.label(
        default = "//dart/private/tools:format_runner",
        executable = True,
        cfg = config.exec(PORTABLE),
    ),
    "_format_check_tool": attr.label(
        default = "//dart/private/tools:format_check",
        executable = True,
        cfg = config.exec(PORTABLE),
    ),
}

dart_analyze = aspect(
    implementation = _dart_analyze_aspect_impl,
    attrs = _ANALYZE_ATTRS,
    toolchains = COPY_TO_DIRECTORY_TOOLCHAINS,
    exec_groups = PORTABLE_EXEC_GROUPS,
    doc = "Runs `dart analyze` and `dart format` on a Dart target's own files, and computes their fixes; see `@rules_dart//dart:analyze.bzl`.",
)

# What `@rules_dart//dart/format` and `@rules_dart//dart/fix` build:
# `dart_analyze`'s changes, its fixes limited to the diagnostic codes
# `--aspects_parameters=fix_codes=` names. A parameter and not a build setting,
# which would put every target in a new configuration for each set of codes. An
# aspect of its own because Bazel gives a rule no aspect with a free-form
# parameter, and rules apply `dart_analyze`; and because it refuses an aspect
# named twice, as `dart_analyze` would be where a `.bazelrc` names it for every
# build.
dart_write_back = aspect(
    implementation = _dart_analyze_aspect_impl,
    attrs = _ANALYZE_ATTRS | {
        "fix_codes": attr.string(
            doc = "The codes to fix, comma-separated; empty for every fix the options enable.",
        ),
    },
    toolchains = COPY_TO_DIRECTORY_TOOLCHAINS,
    exec_groups = PORTABLE_EXEC_GROUPS,
    doc = "`dart_analyze`'s changes for `@rules_dart//dart/format` and `@rules_dart//dart/fix`, which apply it on their command lines.",
)
