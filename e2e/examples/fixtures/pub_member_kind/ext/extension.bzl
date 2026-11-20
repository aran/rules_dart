"""A downstream pub extension, built on rules_dart's pub API as another rule set's would be.

`fancy.from_lock()` reads a `pubspec.lock` and plans it with rules_dart's
`plan_pub_locks`, supplying the lock's `sdk` packages itself (the "fancy SDK",
as rules_flutter supplies the Flutter SDK's), and checks `fancy.cycle()`
declarations with `plan_cycles`. Each `path` package it builds from its
pubspec is a source repository (`fancy_src__<name>`), holding its member and
the names its pubspec depends on, and a library repository (`fancy__<name>`),
which reads those names for every package it reaches and builds the package's
dependency cycle as one `fancy_library` in the cycle owner's repository; the
other packages of the cycle alias it. Both BUILD files are rules_dart's
generators with this rule set's rules. The hub (`from_lock`'s `name`) aliases
every package the lock lists that something serves.
"""

load("@rules_dart//dart/pub:pub_cycle_plan.bzl", "module_cycles", "plan_cycles")
load("@rules_dart//dart/pub:pub_graph.bzl", "dependency_cycle", "dependency_graph", "read_pubspec_dependencies", "write_pubspec_dependencies")
load(
    "@rules_dart//dart/pub:pub_lock_package.bzl",
    "link_pub_path",
    "make_pub_library_build_content",
    "make_pub_member_build_content",
    "plan_pub_locks",
    "pub_lock_path_directory",
    "pub_lock_path_source",
)
load("@rules_dart//dart/pub:pubspec.bzl", "read_pubspec")
load("@rules_dart//dart/pub:yaml_parser.bzl", "parse_pubspec_lock")

_PREFIX = "fancy"

def _source(name):
    return _PREFIX + "_src__" + name

def _library(name):
    return _PREFIX + "__" + name

_RULES = str(Label("//fixtures/pub_member_kind/ext:rules.bzl"))

# What the fancy SDK supplies: every `sdk` package of a lock, as a target.
_SDK_TARGETS = {"engine": str(Label("//fixtures/pub_member_kind/engine"))}

def _fancy_sdk(name, info):
    return "the fancy SDK" if info["source"] == "sdk" and name in _SDK_TARGETS else None

def _fancy_source_impl(ctx):
    name = ctx.attr.package_name
    problem = link_pub_path(ctx, pub_lock_path_directory(ctx, ctx.attr.lock, ctx.attr.path), ["pubspec.yaml", "lib"])
    if problem:
        fail(problem)
    result = read_pubspec(ctx, name, ctx.attr.version)
    if result.error:
        fail(result.error)
    write_pubspec_dependencies(ctx, result.pubspec.dependencies)
    member = dict(
        name = name,
        language_version = result.pubspec.language_version,
        version = ctx.attr.version,
        source = pub_lock_path_source(ctx, ctx.attr.lock, ctx.attr.path),
    )
    if ctx.attr.greeting:
        # This rule set's member kind, carrying data rules_dart knows nothing of.
        member.update(
            rule = (_RULES, "fancy_member"),
            attrs = '    greeting = "%s",\n' % ctx.attr.greeting,
        )
    ctx.file("BUILD.bazel", make_pub_member_build_content(**member))

_fancy_source = repository_rule(
    implementation = _fancy_source_impl,
    attrs = {
        "package_name": attr.string(mandatory = True),
        "version": attr.string(mandatory = True),
        "lock": attr.label(mandatory = True, allow_single_file = True),
        "path": attr.string(mandatory = True, doc = "The lock entry's `description.path`."),
        "greeting": attr.string(doc = "Makes the package a `fancy_member`; without one it is rules_dart's `pub_package_member`."),
    },
    local = True,
)

def _labels(names, suffix = ""):
    return ["@{}//:{}{}".format(_library(n), n, suffix) for n in names]

def _fancy_library_repo_impl(ctx):
    name = ctx.attr.package_name
    sources = ctx.attr.sources
    known = {p: True for p in sources}
    graph = dependency_graph(
        name,
        lambda p: [d for d in read_pubspec_dependencies(ctx, sources[p]) if d in known],
        follow = known,
    )
    cycle = dependency_cycle(
        graph,
        name,
        declared = [c.split(" ") for c in ctx.attr.cycles],
        advisory = [c.split(" ") for c in ctx.attr.advisory_cycles],
        declare = "fancy.cycle",
        from_lock = "fancy.from_lock",
    )
    if cycle.owner != name:
        content = make_pub_library_build_content(
            name,
            owner = "@{}//:{}".format(_library(cycle.owner), cycle.owner),
            targets = '\nalias(name = "{name}_native", actual = "@{repo}//:{owner}_native", visibility = ["//visibility:public"])\n'.format(
                name = name,
                repo = _library(cycle.owner),
                owner = cycle.owner,
            ),
        )
    else:
        # The per-platform library depends on those of what the cycle depends
        # on: `cycle.deps`, the union of its members' dependencies outside it.
        content = make_pub_library_build_content(
            name,
            members = ["@{}//:{}".format(_source(m), m) for m in cycle.packages],
            deps = _labels(cycle.deps),
            rule = (_RULES, "fancy_library"),
            loads = 'load("{}", "fancy_native")\n'.format(_RULES),
            targets = """
fancy_native(
    name = "{name}_native",
    deps = {native_deps},
    visibility = ["//visibility:public"],
)
""".format(name = name, native_deps = repr(_labels(cycle.deps, "_native"))),
        )
    ctx.file("BUILD.bazel", content)

_fancy_library_repo = repository_rule(
    implementation = _fancy_library_repo_impl,
    attrs = {
        "package_name": attr.string(mandatory = True),
        "sources": attr.string_keyed_label_dict(doc = "Every package the extension builds, with a file of its source repository. Naming one does not fetch it."),
        "cycles": attr.string_list(doc = "The root module's cycles, each its packages joined by spaces."),
        "advisory_cycles": attr.string_list(doc = "Other modules' and the curated cycles, each its packages joined by spaces."),
    },
)

def _fancy_hub_impl(ctx):
    ctx.file("BUILD.bazel", "".join([
        'alias(name = "{}", actual = "{}", visibility = ["//visibility:public"])\n'.format(name, actual)
        for name, actual in sorted(ctx.attr.packages.items())
    ]))

_fancy_hub = repository_rule(
    implementation = _fancy_hub_impl,
    attrs = {"packages": attr.string_dict(doc = "Each package, with the target serving it.")},
)

_from_lock = tag_class(attrs = {
    "name": attr.string(mandatory = True, doc = "The hub, which aliases every package of the lock that something serves."),
    "lock": attr.label(mandatory = True, allow_single_file = True),
    "resolve": attr.string_keyed_label_dict(),
    "build_from_pubspec": attr.string_list(),
    "ignored": attr.string_dict(),
    "greetings": attr.string_dict(doc = "Packages to build as a `fancy_member`, each with its greeting; the others are rules_dart's `pub_package_member`."),
})

_cycle = tag_class(attrs = {
    "packages": attr.string_list(mandatory = True),
})

def _fancy_impl(mctx):
    locks = []
    greetings = {}
    for mod in mctx.modules:
        for tag in mod.tags.from_lock:
            parsed = parse_pubspec_lock(mctx.read(tag.lock), tag.lock)
            locks.append(struct(module = mod, tag = tag, packages = parsed.packages))
            greetings.update(tag.greetings)

    plan = plan_pub_locks(locks, _PREFIX, supplied = _fancy_sdk, extension = "fancy", ctx = mctx)
    for warning in plan.warnings:
        # buildifier: disable=print
        print(warning)
    if plan.errors:
        fail("\n\n".join(plan.errors))
    if plan.hosted or plan.git or plan.resolved or plan.ignored:
        fail("fancy builds only `path` packages from their pubspec and the fancy SDK's packages.")

    cycles = plan_cycles(
        [module_cycles(mod) for mod in mctx.modules],
        plan.fetched,
        plan.not_built,
        declare = "fancy.cycle",
        from_lock = "fancy.from_lock",
    )
    if cycles.error:
        fail(cycles.error)

    for name, pkg in plan.built.items():
        entry = pkg.entry
        _fancy_source(
            name = _source(name),
            package_name = name,
            version = entry.version,
            lock = entry.lock_file,
            path = entry.path,
            greeting = greetings.get(name, ""),
        )
        _fancy_library_repo(
            name = _library(name),
            package_name = name,
            sources = {n: "@%s//:BUILD.bazel" % _source(n) for n in plan.built},
            cycles = [" ".join(c) for c in cycles.declared],
            advisory_cycles = [" ".join(c) for c in cycles.advisory],
        )

    def served_by(name):
        if name in plan.supplied:
            return _SDK_TARGETS[name]
        return "@{}//:{}".format(_library(name), name)

    for hub, names in plan.hubs.items():
        _fancy_hub(name = hub, packages = {name: served_by(name) for name in names})
    return mctx.extension_metadata(reproducible = True)

fancy = module_extension(
    implementation = _fancy_impl,
    tag_classes = {"cycle": _cycle, "from_lock": _from_lock},
)
