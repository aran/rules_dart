"""What builds rules_dart's tools on a Dart SDK's own source.

`fetch_dart_kernel_source` and `fetch_dart_analyzer_source` write, over a source
tree laid out as a checkout, the packages a tool is built on and the tool. They
hold links and generated BUILD files, so what they load does not matter to
Bazel's repository contents cache: the bytes of a release's source are in the
repository `dart_source_packages` makes (`sdk_fetch.bzl`), which loads only the
digest check.
"""

load("//dart/private:toolchain_selection.bzl", "edge_commit")
load("//dart/private:toolchains_repo.bzl", "ANALYZER_LIBRARY_UNAVAILABLE", "SDK_ERROR_LOAD", "sdk_error_target", "sdk_tool_error_target")
load("//dart/pub:pub_graph.bzl", "dependency_graph", "read_pubspec_dependencies")
load("//dart/pub:pubspec.bzl", "read_pubspec")

visibility("//dart/...")

def dart_source_archive_url(version):
    """The GitHub source archive of a Dart SDK release's tag, or a main-channel build's commit.

    Args:
        version: The release.

    Returns:
        The URL.
    """
    commit = edge_commit(version)
    if commit:
        return "https://github.com/dart-lang/sdk/archive/%s.tar.gz" % commit
    return "https://github.com/dart-lang/sdk/archive/refs/tags/%s.tar.gz" % version

def dart_source_archive_prefix(version):
    """The directory `dart_source_archive_url`'s archive holds the source in.

    Args:
        version: The release.

    Returns:
        The directory's name.
    """
    return "sdk-" + (edge_commit(version) or version)

# Each tool built on an SDK's own source: the SDK packages it is built on, with
# the one they share, and the SDK packages its source serves beside it. Those
# packages' other dependencies come from `@ext_pub_deps`, rules_dart's own pub
# packages.
_TOOLS = {
    "kernel": struct(
        packages = ["kernel", "_fe_analyzer_shared"],
        libraries = [],
        target = "outline_tool",
        what = "the outline stripper",
        flag = "--@rules_dart//dart:outline_kernel=false",
    ),
    "analyzer": struct(
        packages = ["analyzer", "linter", "_fe_analyzer_shared"],
        # The analyzer plugin API, for `@rules_dart//dart:analysis_server_plugin`
        # and `:analyzer_plugin`. A problem with one fails only what uses it.
        # Each after those it depends on.
        libraries = ["analyzer_plugin", "analysis_server_plugin"],
        target = "summary_analyzer",
        what = "the summary analyzer",
        flag = "--@rules_dart//dart:analysis_summaries=false",
    ),
}

# Where a tool's source repository builds a pub package that reaches one of
# its packages (`analyzer_plugin`'s `dart_style`, on `analyzer`): on this SDK's
# copy, not on the one rules_dart's own pub packages have. A program has one
# package per name.
_REBOUND = "pub"

# The target of a tool's package holding every library its source serves
# (`dart_sdk_analyzer_packages`), which a `dart_analyzer_library_toolchain`
# names.
_PACKAGES_TARGET = "packages"

# The version of each package `@ext_pub_deps` has.
_PUB_VERSIONS = Label("@ext_pub_deps//:versions.json")

# A file of the source repository of each of those fetched.
_PUB_SOURCES = Label("@ext_pub_deps//:sources.json")

def source_tool_packages(tool):
    """The packages under an SDK source's `pkg/` that one tool is built on, and those it serves.

    Args:
        tool: `kernel`, for the outline stripper, or `analyzer`, for the summary
            analyzer and the SDK's analyzer packages.

    Returns:
        The packages' names.
    """
    return _TOOLS[tool].packages + _TOOLS[tool].libraries

def write_source_tool_unavailable(rctx, tool, problem, prefix = ""):
    """Writes the targets of one tool's source repository as targets failing with `problem`.

    The tool fails the build running it; the libraries a tool's source serves
    (the analyzer's, `dart_sdk_analyzer_packages`) fail the build analyzing
    them.

    Args:
        rctx: The repository context.
        tool: `kernel` or `analyzer`.
        problem: What is wrong, and the fix.
        prefix: The directory below the repository root to write into.
    """
    tool = _TOOLS[tool]
    content = SDK_ERROR_LOAD + sdk_tool_error_target(tool.target, problem)
    if tool.libraries:
        content += sdk_error_target(_PACKAGES_TARGET, ANALYZER_LIBRARY_UNAVAILABLE % problem)
    rctx.file(_join(prefix, "BUILD.bazel"), content)

def _join(prefix, *parts):
    return "/".join(([prefix] if prefix else []) + list(parts))

def _check_prefix(caller, prefix):
    if prefix and (prefix.startswith("/") or "\\" in prefix or [p for p in prefix.split("/") if p in ("", ".", "..")]):
        fail(("%s: prefix `%s` is not a relative path inside the repository: " +
              "name a directory by its path below the repository root, with `/` between its parts.") % (caller, prefix))

def _link_checkout(rctx, caller, path, prefix, packages):
    """Links `packages`' pubspecs and sources from the checkout at `path` under `prefix`."""
    root = rctx.path(path)
    for package in packages:
        source = root.get_child("pkg", package)
        pubspec = source.get_child("pubspec.yaml")

        # Watched before it is checked, so creating the file refetches.
        rctx.watch(pubspec)
        if not pubspec.exists:
            fail(("%s: %s does not exist. `path` (\"%s\") is the root of a Dart " +
                  "SDK source checkout, the directory holding `pkg/%s`; for a Flutter engine " +
                  "checkout that is `third_party/dart`.") % (caller, pubspec, path, packages[0]))
        sources = source.get_child("lib")
        rctx.watch_tree(sources)
        rctx.symlink(pubspec, _join(prefix, package, "pubspec.yaml"))
        rctx.symlink(sources, _join(prefix, package, "lib"))

def _rebound_packages(rctx, tool, deps, sources):
    """Of rules_dart's pub packages `deps` reach, those reaching one of `tool`'s, each with what it depends on.

    The source repository builds each of these itself (`_write_rebound`), on
    its own copy of the tool's packages.
    """
    own = {p: True for p in tool.packages + tool.libraries}
    follow = {name: True for name in sources if name not in own}
    graph = {}
    for dep in deps:
        if dep in follow:
            graph.update(dependency_graph(
                dep,
                lambda package: read_pubspec_dependencies(rctx, Label(sources[package])),
                follow = follow,
            ))
    reaching = {}

    # A package reaches the tool's when one it depends on does: settled once
    # no pass adds any.
    for _ in range(len(graph) + 1):
        added = [
            package
            for package, its in graph.items()
            if package not in reaching and [d for d in its if d in own or d in reaching]
        ]
        if not added:
            break
        for package in added:
            reaching[package] = graph[package]
    return reaching

def _package_problem(rctx, tool, package, prefix, available):
    """Reads one of a tool's packages' pubspec.

    Returns:
        Its pubspec and None, or None and what stops it being built.
    """
    read = read_pubspec(
        rctx,
        package,
        pubspec = _join(prefix, package, "pubspec.yaml"),
        locked_versions = {name: version for name, version in available.items() if version},
    )
    if read.error:
        return None, read.error
    for dep in read.pubspec.dependencies:
        if dep in tool.packages or dep in tool.libraries:
            continue
        if dep not in available:
            return None, "its pkg/%s depends on `%s`, which rules_dart's own pub packages do not include." % (package, dep)
        if dep in read.pubspec.unsatisfied:
            return None, "its pkg/%s needs `%s` %s, and rules_dart's own pub packages have %s." % (
                package,
                dep,
                read.pubspec.unsatisfied[dep],
                available[dep],
            )
    return read.pubspec, None

def _read_packages(rctx, tool, prefix, sdk):
    """Reads the pubspecs of a tool's packages and of the libraries its source serves.

    Returns:
        A struct: `pubspecs`, each buildable package's pubspec; `unavailable`,
        each library that cannot be built, with why; `rebound`, each pub
        package to build here (`_rebound_packages`); and `problem`, why the
        tool cannot be built, or None.
    """

    def problem(what, detail):
        return """\
Dart SDK "{sdk}" cannot build {what}: {detail}
Use a rules_dart whose own pub packages suit this SDK, or build without it: {flag}.""".format(
            sdk = sdk,
            what = what,
            detail = detail,
            flag = tool.flag,
        )

    # A package rules_dart's lock maps elsewhere has no version here.
    available = json.decode(rctx.read(_PUB_VERSIONS))
    sources = json.decode(rctx.read(_PUB_SOURCES))
    pubspecs = {}
    for package in tool.packages:
        pubspec, detail = _package_problem(rctx, tool, package, prefix, available)
        if detail:
            return struct(pubspecs = None, unavailable = None, rebound = None, problem = problem(tool.what, detail))
        pubspecs[package] = pubspec

    # A library depending on one that cannot be built cannot be either, so
    # each is read after those it depends on.
    unavailable = {}
    for package in tool.libraries:
        pubspec, detail = _package_problem(rctx, tool, package, prefix, available)
        if not detail:
            missing = [dep for dep in pubspec.dependencies if dep in unavailable or (dep in tool.libraries and dep not in pubspecs)]
            if missing:
                detail = "its pkg/%s depends on `%s`, which cannot be built either." % (package, missing[0])
        if detail:
            unavailable[package] = problem("`package:%s`" % package, detail)
        else:
            pubspecs[package] = pubspec
    rebound = _rebound_packages(rctx, tool, [d for p in pubspecs.values() for d in p.dependencies], sources)
    return struct(pubspecs = pubspecs, unavailable = unavailable, rebound = rebound, problem = None)

def _dep_label(tool, prefix, rebound, dep):
    if dep in tool.packages or dep in tool.libraries:
        return "//" + _join(prefix, dep)
    if dep in rebound:
        return "//" + _join(prefix, _REBOUND, dep)
    return str(Label("@ext_pub_deps//:" + dep))

def _write_rebound(rctx, tool, prefix, rebound, build_prelude):
    """Writes the library of each of `rebound`, rules_dart's pub package, on this source's packages."""
    sources = json.decode(rctx.read(_PUB_SOURCES))
    for package, deps in rebound.items():
        rctx.file(_join(prefix, _REBOUND, package, "BUILD.bazel"), """# Generated by dart/private/sdk_source_repo.bzl
{build_prelude}load("{bzl}", "pub_library")

# rules_dart's pub package `{package}`, built on this SDK's own packages.
pub_library(
    name = "{package}",
    members = ["{member}"],
    visibility = ["//visibility:public"],
    deps = {deps},
)
""".format(
            build_prelude = build_prelude,
            bzl = str(Label("//dart/pub:pub_library.bzl")),
            package = package,
            member = str(Label(sources[package]).same_package_label(package)),
            deps = json.encode([_dep_label(tool, prefix, rebound, d) for d in deps]),
        ))

def _write_packages(rctx, tool, prefix, pubspecs, rebound, build_prelude):
    """Writes a `dart_library` for each of a tool's packages under `prefix`."""
    _write_rebound(rctx, tool, prefix, rebound, build_prelude)
    for package, pubspec in pubspecs.items():
        deps = [_dep_label(tool, prefix, rebound, dep) for dep in pubspec.dependencies]
        rctx.file(_join(prefix, package, "BUILD.bazel"), """# Generated by dart/private/sdk_source_repo.bzl
{build_prelude}load("{defs}", "dart_library", "dart_package_metadata")

dart_package_metadata(
    name = "pubspec-metadata",
    package_name = "{package}",
    language_version = "{language_version}",
    version = "{version}",
    dependency_constraints = {constraints},
)

dart_library(
    name = "{package}",
    srcs = glob(["lib/**/*.dart"]),
    package = ":pubspec-metadata",
    visibility = ["//visibility:public"],
    deps = {deps},
)
""".format(
            build_prelude = build_prelude,
            defs = str(Label("//dart:defs.bzl")),
            package = package,
            language_version = pubspec.language_version,
            version = pubspec.fields.get("version") or "",
            constraints = json.encode(pubspec.constraints),
            deps = json.encode(deps),
        ))

def _write_tool(rctx, name, prefix, sdk, build_prelude, build_file):
    """Writes a tool and its packages under `prefix`, or a target failing when the tool is built.

    A repository fetched for `bazel fetch --all` or `bazel vendor` fails only
    the builds running its tool. `build_file` makes the tool's BUILD file.

    Returns:
        The label of the tool, relative to the repository.
    """
    tool = _TOOLS[name]
    read = _read_packages(rctx, tool, prefix, sdk)
    if read.problem:
        write_source_tool_unavailable(rctx, name, read.problem, prefix)
    else:
        _write_packages(rctx, tool, prefix, read.pubspecs, read.rebound, build_prelude)
        content = build_file()
        if tool.libraries:
            content += _packages_build(prefix, tool, read.unavailable)
        rctx.file(_join(prefix, "BUILD.bazel"), content)
    return "//%s:%s" % (prefix, tool.target)

def _packages_build(prefix, tool, unavailable):
    return """
load("{bzl}", "dart_sdk_analyzer_packages")

# Every package this SDK's source serves: the `packages` of its
# `dart_analyzer_library_toolchain`.
dart_sdk_analyzer_packages(
    name = "{name}",
    packages = {packages},
    unavailable = {unavailable},
    visibility = ["//visibility:public"],
)
""".format(
        bzl = str(Label("//dart/private:analyzer_library.bzl")),
        name = _PACKAGES_TARGET,
        packages = json.encode(["//" + _join(prefix, p) for p in tool.packages + tool.libraries if p not in unavailable]),
        unavailable = json.encode(unavailable),
    )

def _outline_tool_build(prefix):
    return """# Generated by dart/private/sdk_source_repo.bzl
load("{defs}", "dart_binary")

# The outline stripper on this SDK's own `pkg/kernel`: for the outlines of the
# kernels this SDK's compilers write, and of no other SDK's.
dart_binary(
    name = "outline_tool",
    compile_mode = "exe",
    main = "{main}",
    visibility = ["//visibility:public"],
    deps = ["{kernel}"],
)
""".format(
        defs = str(Label("//dart:defs.bzl")),
        main = str(Label("//dart/private/tools:kernel_outline.dart")),
        kernel = "//" + _join(prefix, "kernel"),
    )

def fetch_dart_kernel_source(rctx, path, prefix = "", sdk = "", build_prelude = ""):
    """Serves a Dart SDK checkout's `pkg/kernel` and builds the outline stripper on it.

    The body of `dart_kernel_source(path = ...)`, for a repository rule that
    already reads the checkout, such as rules_flutter's `flutter_engine_out_dirs`.
    It links the checkout's `pkg/kernel` and `pkg/_fe_analyzer_shared`
    (pubspec and `lib/`) unmodified, watches them, reads their pubspecs with
    `read_pubspec`, and writes a `dart_library` for each and the stripper,
    `:outline_tool`, built on them. If it cannot be built on them, because pub
    refuses a pubspec or rules_dart's own pub packages do not suit them, building
    `:outline_tool` fails, saying so, and the caller's fetch succeeds. Everything
    is written below `prefix`, which is empty or a directory of the calling
    repository:

    - `<prefix>/kernel` and `<prefix>/_fe_analyzer_shared`: the two packages.
    - `<prefix>/BUILD.bazel`: the package holding `:outline_tool`.

    With a `prefix`, no other path is written, the root `BUILD.bazel` among
    them. With none, the repository root holds the stripper's package and the
    other two are its subdirectories, which is the whole of `dart_kernel_source`.

    The repository depends on a directory outside Bazel's control, so the caller
    must not mark itself reproducible: return `rctx.repo_metadata(reproducible = False)`.
    The checkout must be the source of the compiler whose kernels the stripper
    reads, because `pkg/kernel` reads only the kernel format of the SDK it ships
    in; that is the caller's to keep.

    Args:
      rctx: The repository context.
      path: The absolute path of the checkout's root, the directory holding
        `pkg/kernel`; for a Flutter engine checkout, `third_party/dart`.
      prefix: The directory below the repository root to write into, such as
        `kernel_source`; empty for the root.
      sdk: What to call the SDK in messages; empty for `path`.
      build_prelude: Text to start each package's BUILD file with: a `load`
        from the repository holding `path`, if that is a repository, so that
        Bazel makes it before reading through the links.

    Returns:
      `struct` with `outline_tool`, the stripper's label relative to the calling
      repository: `//kernel_source:outline_tool` for that prefix, or
      `//:outline_tool` for none. A `dart_outline_toolchain`'s `tool` names it
      as `@<repository name>` followed by this.
    """
    _check_prefix("fetch_dart_kernel_source", prefix)
    tool = _TOOLS["kernel"]
    _link_checkout(rctx, "fetch_dart_kernel_source", path, prefix, tool.packages)
    return struct(outline_tool = _write_tool(rctx, "kernel", prefix, sdk or path, build_prelude, lambda: _outline_tool_build(prefix)))

# The files of the summary analyzer besides its `main`.
_SUMMARY_ANALYZER_SRCS = [
    "analyze.dart",
    "args.dart",
    "commands.dart",
    "context.dart",
    "doc_imports.dart",
    "guards.dart",
    "library_plugins.dart",
    "plugins.dart",
    "relative_imports.dart",
    "report.dart",
    "sarif.dart",
    "summarize.dart",
]

# The analysis context it shares with `@rules_dart//dart/analysis`.
_SHARED_CONTEXT = Label("//dart/analysis:lib/summary_context.dart")

def _summary_analyzer_build(prefix):
    return """# Generated by dart/private/sdk_source_repo.bzl
load("{defs}", "dart_binary")

# The analyzer `--@rules_dart//dart:analysis_summaries` runs: this SDK's own
# `pkg/analyzer` and `pkg/linter`, unmodified, so that it reports what this
# SDK's `dart analyze` does.
dart_binary(
    name = "summary_analyzer",
    srcs = {srcs},
    compile_mode = "exe",
    main = "{main}",
    visibility = ["//visibility:public"],
    deps = {deps},
)
""".format(
        defs = str(Label("//dart:defs.bzl")),
        main = str(Label("//dart/private/tools:summary_analyzer.dart")),
        srcs = json.encode([str(Label("//dart/private/tools:summary_analyzer/" + f)) for f in _SUMMARY_ANALYZER_SRCS] + [str(_SHARED_CONTEXT)]),
        deps = json.encode(["//" + _join(prefix, "analyzer"), "//" + _join(prefix, "linter")] + [
            str(Label("@ext_pub_deps//:" + d))
            for d in ["bazel_worker", "path", "yaml"]
        ]),
    )

def fetch_dart_analyzer_source(rctx, path, prefix = "", sdk = "", build_prelude = ""):
    """Serves a Dart SDK checkout's analyzer packages and builds the summary analyzer on them.

    The body of `dart_analyzer_source(path = ...)`, for a repository rule that
    already reads the checkout, as `fetch_dart_kernel_source` is. It links the
    checkout's `pkg/analyzer`, `pkg/linter`, `pkg/_fe_analyzer_shared`,
    `pkg/analysis_server_plugin` and `pkg/analyzer_plugin` (pubspec and `lib/`)
    unmodified, watches them, and writes a `dart_library` for each, and
    `:summary_analyzer`, built on the first three, below `prefix`. What stops
    the analyzer being built fails building it, as for
    `fetch_dart_kernel_source`, and fails analyzing `:packages`; what stops one
    of the last two being built fails only what uses that package:

    - `<prefix>/<package>` for each package.
    - `<prefix>/BUILD.bazel`: the package holding `:summary_analyzer` and
      `:packages`, every package of the SDK's analyzer, which is the
      `packages` of the SDK's `dart_analyzer_library_toolchain`. That passes
      them on as `@rules_dart//dart:analyzer`, `:analysis_server_plugin` and
      `:analyzer_plugin`, to programs that read the summaries the analyzer
      writes and to analyzer plugins.

    The caller must not mark itself reproducible. The checkout must be the
    source of the SDK whose analysis the analyzer stands in for: that is the
    caller's to keep.

    Args:
      rctx: The repository context.
      path: The absolute path of the checkout's root, the directory holding
        `pkg/analyzer`; for a Flutter engine checkout, `third_party/dart`.
      prefix: The directory below the repository root to write into, such as
        `analyzer_source`; empty for the root.
      sdk: What to call the SDK in messages; empty for `path`.
      build_prelude: As for `fetch_dart_kernel_source`.

    Returns:
      `struct` with `summary_analyzer`, the analyzer's label relative to the
      calling repository: `//analyzer_source:summary_analyzer` for that
      prefix, or `//:summary_analyzer` for none. A `dart_analyzer_toolchain`'s
      `tool` names it as `@<repository name>` followed by this. And
      `packages`, the label of the packages the same way
      (`//analyzer_source:packages`), which a
      `dart_analyzer_library_toolchain`'s `packages` names.
    """
    _check_prefix("fetch_dart_analyzer_source", prefix)
    tool = _TOOLS["analyzer"]
    _link_checkout(rctx, "fetch_dart_analyzer_source", path, prefix, tool.packages + tool.libraries)
    return struct(
        summary_analyzer = _write_tool(rctx, "analyzer", prefix, sdk or path, build_prelude, lambda: _summary_analyzer_build(prefix)),
        packages = "//%s:%s" % (prefix, _PACKAGES_TARGET),
    )
