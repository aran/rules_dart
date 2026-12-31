"""Repository rule for a pub package's library, from `pub.from_lock()` or `pub.package()`.

A package's files are in its source repository (`pub_lock_package`);
this one decides what it is built with. It reads the pubspec dependencies of
every package the package reaches, as their source repositories record them,
which fetches only what building the package fetches anyway, and finds its
dependency cycle (`pub_graph.bzl`):
pub allows packages to depend on each other (`dio` and `dio_web_adapter`), and
Bazel does not. A declared cycle (`pub.cycle()`, or rules_dart's curated
ones) is one `pub_library` in the library repository of its first package by
name, and every other package of it aliases that; an undeclared one fails the
build using the package, naming the declaration to write. So does a dependency
nothing supplies, and a package refused when its source repository was made
(`pub_refusal.bzl`): the repository still fetches, as `bazel fetch --all` and
`bazel vendor` need of every repository, whether or not a build uses it.

The source repositories read nothing of each other, so planning a cycle never
asks a repository to wait on itself.
"""

load("//dart/pub:pub_graph.bzl", "cycle_error", "dependency_cycle", "dependency_graph", "read_pubspec_dependencies")
load("//dart/pub/private:build_content.bzl", "make_pub_library_build_content", "pub_library_target", "sdk_binding_alias")
load("//dart/pub/private:pub_refusal.bzl", "failing_target", "read_pubspec_refusal")

visibility("//dart/...")

def source_repo(prefix, package):
    return "{}__{}".format(prefix, package)

def files_repo(prefix, package):
    return "{}_files__{}".format(prefix, package)

def library_repo(prefix, package):
    return "{}_lib__{}".format(prefix, package)

def index_repo(prefix):
    return "{}_index".format(prefix)

_INDEX = "index.json"

def index_label(prefix):
    """The index file, as an attribute of a repository the same extension makes names it."""
    return "@{}//:{}".format(index_repo(prefix), _INDEX)

def source_label(prefix, package):
    """A file of a package's source repository, as its index names the repository."""
    return "@{}//:BUILD.bazel".format(source_repo(prefix, package))

def unsupplied_dependency_error(package, version, dep, why):
    """The error for a fetched package depending on a locked package nothing fetches.

    Args:
      package: The package with the dependency.
      version: Its version.
      dep: The package it depends on.
      why: How the build knows `dep`, e.g. "a `sdk` package in @//:pubspec.lock",
        or that it does not.

    Returns:
      The message.
    """
    return (
        "Pub package `{package}` {version} depends on `{dep}`, which is {why}, " +
        "so nothing supplies `{dep}` and `{package}` would be built without it. " +
        "`pub.from_lock()` fetches only hosted and git packages. Map it to a target that builds it, " +
        "with `resolve = {{\"{dep}\": ...}}` on the `pub.from_lock()` whose lock lists it or is its own, or " +
        "declare it with `pub.package(name = \"{dep}\", version = ..., sha256 = ...)`. " +
        "Flutter SDK packages come from rules_flutter's pub extension."
    ).format(package = package, version = version, dep = dep, why = why)

def read_index(ctx):
    """The index every library repository, and every `pub.package()`, plans against.

    Args:
      ctx: The `repository_ctx` of a repository the extension made.

    Returns:
      The index, as `pub_lock_index` wrote it.
    """
    return json.decode(ctx.read(ctx.attr.index))

def dependency_label(prefix, dep, explicit):
    """The label of `dep`'s library.

    Args:
      prefix: The prefix of the extension's library repositories' names.
      dep: The package.
      explicit: The packages declared with `pub.package()`, whose library
        repositories are named for them.

    Returns:
      The label, as a string.
    """
    if dep in explicit:
        return "@{dep}//:{dep}".format(dep = dep)
    return "@{repo}//:{dep}".format(repo = library_repo(prefix, dep), dep = dep)

def _unbuildable(ctx, message):
    """Makes the package's target fail the build using it with `message`."""
    ctx.file("BUILD.bazel", failing_target(ctx.attr.package_name, message))
    return ctx.repo_metadata(reproducible = True)

def _pub_lock_library_impl(ctx):
    prefix = ctx.attr.spoke_prefix
    index = read_index(ctx)
    fetched = index["versions"]
    explicit = {p: True for p in index["explicit"]}
    resolved = {p: True for p in index["resolved"]}
    unsupplied = index["unsupplied"]

    # Every package this one reaches through fetched packages, and through
    # the packages `resolve` maps whose pubspec says what they depend on: a
    # cycle through one of those is refused, naming the fix. Any other mapped
    # package is a leaf.
    served = index["served"]
    sources = {package: Label(source) for package, source in index["sources"].items()}
    graph = dependency_graph(
        ctx.attr.package_name,
        lambda p: read_pubspec_dependencies(ctx, sources[p]),
        follow = fetched | served,
    )

    # A refused package stops every build reaching it, and no other.
    for member in graph:
        refusal = read_pubspec_refusal(ctx, sources[member])
        if refusal:
            return _unbuildable(ctx, refusal)

    declarations = dict(
        declared = index["cycles"],
        advisory = index["advisory_cycles"],
        declare = "pub.cycle",
        served = served,
    )
    error = cycle_error(graph, ctx.attr.package_name, **declarations)
    if error:
        return _unbuildable(ctx, error)
    cycle = dependency_cycle(graph, ctx.attr.package_name, **declarations)
    if cycle.owner != ctx.attr.package_name:
        ctx.file("BUILD.bazel", make_pub_library_build_content(
            name = ctx.attr.package_name,
            owner = dependency_label(prefix, cycle.owner, explicit),
        ))
        return ctx.repo_metadata(reproducible = True)

    for member in cycle.packages:
        for dep in graph[member]:
            if dep not in fetched and dep not in resolved:
                return _unbuildable(ctx, unsupplied_dependency_error(
                    member,
                    fetched[member],
                    dep,
                    unsupplied.get(dep, "named by no lock and declared by no `pub.package()`"),
                ))
    deps = [dependency_label(prefix, dep, explicit) for dep in cycle.deps]

    ctx.file("BUILD.bazel", make_pub_library_build_content(
        name = ctx.attr.package_name,
        members = ["@{repo}//:{name}".format(repo = source_repo(prefix, m), name = m) for m in cycle.packages],
        deps = sorted(deps),
    ))
    return ctx.repo_metadata(reproducible = True)

pub_lock_library = repository_rule(
    implementation = _pub_lock_library_impl,
    attrs = {
        "package_name": attr.string(mandatory = True, doc = "The package."),
        "index": attr.label(mandatory = True, allow_single_file = True, doc = "What `pub_lock_index` wrote."),
        "spoke_prefix": attr.string(mandatory = True, doc = "Prefix of the source and library repositories' names."),
    },
    doc = "Plans a pub package's library: its dependency cycle, built as one target where it is declared.",
)

def _pub_lock_index_impl(ctx):
    ctx.file("BUILD.bazel", "")
    ctx.file(_INDEX, json.encode({
        "versions": ctx.attr.versions,
        # Canonical labels: naming a repository does not fetch it, so a library
        # repository reads only the source repositories it reaches.
        "sources": {package: str(label) for package, label in ctx.attr.sources.items()},
        "explicit": ctx.attr.explicit_packages,
        "resolved": ctx.attr.resolved_packages,
        "unsupplied": ctx.attr.unsupplied,
        "cycles": [c.split(" ") for c in ctx.attr.cycles],
        "advisory_cycles": [c.split(" ") for c in ctx.attr.advisory_cycles],
        "served": ctx.attr.served,
    }))
    return ctx.repo_metadata(reproducible = True)

# What every library repository plans against, stated once rather than on
# each of them: the lock records each repository's attributes, so a list of
# every package on every library repository would grow it by the square of
# the package count.
pub_lock_index = repository_rule(
    implementation = _pub_lock_index_impl,
    attrs = {
        "versions": attr.string_dict(doc = "Every fetched package, with its version."),
        "sources": attr.string_keyed_label_dict(doc = "Every package with a source repository, with a file in it."),
        "explicit_packages": attr.string_list(doc = "Packages declared with `pub.package()`: a dependency on one is on its own repository."),
        "resolved_packages": attr.string_list(doc = "Packages `resolve` maps to a workspace target: a dependency on one is on its library repository, which passes the target on."),
        "unsupplied": attr.string_dict(doc = "Packages a lock lists that nothing fetches, each with how the lock lists it. Depending on one is an error."),
        "cycles": attr.string_list(doc = "The root module's `pub.cycle()` declarations, each its packages joined by spaces: each must be exactly a cycle."),
        "advisory_cycles": attr.string_list(doc = "Other modules' and the curated cycle declarations whose packages are all fetched, each its packages joined by spaces: each applies where it is exactly a cycle."),
        "served": attr.string_dict(doc = "Packages `resolve` maps whose source repository records their pubspec's dependencies, each with the target that builds it: a cycle through one is refused."),
    },
    doc = "The packages every `pub_lock_library` of one extension plans against.",
)

def _pub_lock_resolved_impl(ctx):
    ctx.file("BUILD.bazel", """\
load("@rules_dart//dart/pub/private:pub_resolved_package.bzl", "pub_resolved_package")

pub_resolved_package(
    name = "{target}",
    package_name = "{name}",
    deps = "{actual}",
    visibility = ["//visibility:public"],
)
""".format(name = ctx.attr.package_name, target = pub_library_target(ctx.attr.package_name), actual = ctx.attr.actual) + sdk_binding_alias(ctx.attr.package_name))
    return ctx.repo_metadata(reproducible = True)

# The library repository of a package `resolve` maps, where every library
# repository depending on the package already looks for it.
pub_lock_resolved = repository_rule(
    implementation = _pub_lock_resolved_impl,
    attrs = {
        "package_name": attr.string(mandatory = True, doc = "The package."),
        "actual": attr.string(mandatory = True, doc = "The canonical label of the workspace target serving it."),
    },
    doc = "A `pub.from_lock()` package's library, served by the workspace target `resolve` maps it to.",
)

def _pub_lock_ignored_impl(ctx):
    ctx.file("BUILD.bazel", """\
load("@rules_dart//dart/pub/private:pub_ignored_package.bzl", "pub_ignored_package")

pub_ignored_package(
    name = {name},
    package_name = {name},
    lock = {lock},
    reason = {reason},
    visibility = ["//visibility:public"],
)
""".format(
        name = json.encode(ctx.attr.package_name),
        lock = json.encode(ctx.attr.lock),
        reason = json.encode(ctx.attr.reason),
    ))
    return ctx.repo_metadata(reproducible = True)

# The library repository of a `path` package `ignored` names, where every
# library repository depending on the package already looks for it.
pub_lock_ignored = repository_rule(
    implementation = _pub_lock_ignored_impl,
    attrs = {
        "package_name": attr.string(mandatory = True, doc = "The package."),
        "lock": attr.string(mandatory = True, doc = "The lock that names it ignored."),
        "reason": attr.string(mandatory = True, doc = "Why, as the user wrote it."),
    },
    doc = "A `pub.from_lock()` package's library that fails analysis, giving why it is ignored.",
)
