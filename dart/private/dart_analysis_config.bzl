"""`dart_analysis_config`: a repository's analysis options, and the analyzer plugins they enable."""

load("//dart/private:analysis_plugins.bzl", "analysis_plugin_analyzer", "analysis_plugin_registry")
load("//dart/private:dart_analyze_aspect.bzl", "dart_analysis_config_rule")
load("//dart/private:dart_binary.bzl", "dart_binary")

visibility("//dart/...")

# The plugin analyzer's sources: the summary analyzer's, and those running
# plugins.
_PLUGIN_ANALYZER_SRCS = [
    Label("//dart/private/tools:summary_analyzer/" + f)
    for f in [
        "analyze.dart",
        "args.dart",
        "commands.dart",
        "context.dart",
        "doc_imports.dart",
        "guards.dart",
        "library_plugins.dart",
        "plugin_rules.dart",
        "plugins.dart",
        "relative_imports.dart",
        "report.dart",
        "sarif.dart",
        "summarize.dart",
    ]
] + [Label("//dart/analysis:lib/summary_context.dart")]

def dart_analysis_config(name, options = [], plugins = [], **kwargs):
    """Lists a repository's analysis options, and the analyzer plugins they enable, for the `dart_analyze` aspect.

    Point `@rules_dart//dart:analysis_config` at it under `common` in
    `.bazelrc`. The aspect, the formatting and the fixes it computes read
    every options file it lists.

    With `plugins`, it also declares the plugin analyzer
    (`analysis_plugins.bzl`), `<name>.plugin_analyzer` and the targets it is
    built from, all `manual`: analysis runs it in place of the summary
    analyzer, and beside the analysis server when analysis is not against
    summaries. Without, nothing more is built.

    Args:
      name: The target's name.
      options: Every `dart_analysis_options` in this repository. Each file
        must be named `analysis_options.yaml`; it governs the files below its
        directory up to the next listed one, as in the IDE.
      plugins: The library of each analyzer plugin a listed options file
        enables in its top-level `plugins:` section: of the plugin's package,
        with `lib/main.dart` exposing its top-level `plugin`, as the Dart SDK
        requires. A pub package (`@<hub>//:<plugin>`, from `pub.from_lock()`
        or `pub.package()`) or a library of this repository built on
        `@rules_dart//dart:analysis_server_plugin`. The options' own source
        for a plugin (a version, `path:` or `git:`) is not read: the build
        decides which plugin it is. Every plugin the listed options enable
        must be here, and each here must be enabled by one.
      **kwargs: Common attributes of the config (`visibility`, `tags`,
        `testonly`).
    """
    plugin_analyzer = None
    if plugins:
        testonly = kwargs.get("testonly")
        analysis_plugin_registry(
            name = name + ".plugins",
            plugins = plugins,
            tags = ["manual"],
            testonly = testonly,
            visibility = ["//visibility:private"],
        )
        dart_binary(
            name = name + ".plugin_analyzer_binary",
            srcs = _PLUGIN_ANALYZER_SRCS,
            compile_mode = "exe",
            main = Label("//dart/private/tools:plugin_analyzer.dart"),
            tags = ["manual"],
            testonly = testonly,
            visibility = ["//visibility:private"],
            deps = [
                ":" + name + ".plugins",
                Label("//dart:analysis_server_plugin"),
                Label("//dart:analyzer"),
                Label("//dart/analysis:linter"),
                Label("@ext_pub_deps//:bazel_worker"),
                Label("@ext_pub_deps//:path"),
                Label("@ext_pub_deps//:yaml"),
            ],
        )
        plugin_analyzer = ":" + name + ".plugin_analyzer"

        # Runnable as the config is visible:
        # `bazel run <config>.plugin_analyzer -- <command> ...`.
        analysis_plugin_analyzer(
            name = name + ".plugin_analyzer",
            binary = ":" + name + ".plugin_analyzer_binary",
            plugins = plugins,
            tags = ["manual"],
            testonly = testonly,
            visibility = kwargs.get("visibility"),
        )
    dart_analysis_config_rule(
        name = name,
        options = options,
        plugin_analyzer = plugin_analyzer,
        **kwargs
    )
