"""Module extension for declaring pub.dev package dependencies."""

load("//dart/ext:registry.bzl", "curated_code_assets")
load("//dart/pub:pub_cycle_plan.bzl", "module_cycles", "plan_cycles")
load("//dart/pub:pub_lock_package.bzl", "plan_pub_locks", "pub_archive_files", "pub_files_label", "pub_git_files", "pub_lock_package", "pub_lock_path_package", "pub_lock_resolved_pubspec", "root_only_settings")
load("//dart/pub:pub_versions.bzl", "CHECK_LEVELS")
load("//dart/pub:yaml_parser.bzl", "parse_pubspec_lock")
load("//dart/pub/private:pub_lock_hub.bzl", "pub_lock_hub")
load("//dart/pub/private:pub_lock_library.bzl", "files_repo", "index_label", "index_repo", "library_repo", "pub_lock_ignored", "pub_lock_index", "pub_lock_library", "pub_lock_resolved", "source_label", "source_repo")

_SPOKE_PREFIX = "dart_pub"

_package = tag_class(
    attrs = {
        "name": attr.string(
            doc = "The pub.dev package name (also used as the repository name). A package " +
                  "rules_dart publishes (`runfiles`) cannot be declared: depend on its target " +
                  "(`@rules_dart//dart/runfiles`), which is what a build holds.",
            mandatory = True,
        ),
        "version": attr.string(
            doc = "The least version this module accepts. Every `pub.package()` and every " +
                  "lock entry of the package in the build is a request, and the highest " +
                  "is built (see `pub.settings`).",
            mandatory = True,
        ),
        "sha256": attr.string(
            doc = "SHA256 hash of the package archive.",
            mandatory = True,
        ),
        "ignore_hook": attr.bool(
            doc = "The package's `hook/build.dart` is knowingly irrelevant to this build " +
                  "(its native code is never reached): suppresses the unreplaced-hook error " +
                  "for it, as `pub.from_lock(ignore_hooks = [...])` does for a lock's " +
                  "packages. A declaration you make deliberately; never a default. Only the " +
                  "root module may set it: whether a hook matters depends on the programs " +
                  "the build makes, which are the root's.",
            default = False,
        ),
    },
    doc = "A pub.dev package, built with the dependencies its pubspec states: each " +
          "must be supplied by another `pub.package()` or a lock, or the fetch fails.",
)

_cycle = tag_class(
    attrs = {
        "packages": attr.string_list(
            doc = "Every package of the cycle. Each must be one this extension fetches " +
                  "(from a lock or a `pub.package()`), and none may be in another " +
                  "`pub.cycle()` of the module.",
            mandatory = True,
        ),
    },
    doc = "Pub packages that depend on each other in a cycle, built as one library. " +
          "Pub allows a cycle and Bazel does not, so a cycle builds only where it is " +
          "declared; an undeclared one fails when it is planned, giving the declaration " +
          "to write. Like versions, cycles are build-wide, and the root module decides: " +
          "its declarations must each be exactly a cycle at the versions the build " +
          "fetches, or the build fails (so a declaration cannot outlive its cycle). " +
          "Another module's declarations, and rules_dart's curated ones " +
          "(`curated_cycles()` in `@rules_dart//dart/ext:registry.bzl`), apply where " +
          "they are exactly a cycle and are inert where they are not. Declarations that " +
          "name the same packages agree; ones that share only some of them cannot both " +
          "be exactly a cycle, and the root's is checked, so at most one applies.",
)

_from_lock = tag_class(
    attrs = {
        "name": attr.string(
            doc = "Repository name for the resolved packages. The name is global to the " +
                  "extension, not scoped to the declaring module: every `from_lock` that " +
                  "states it — in any module in the build — contributes to one hub holding " +
                  "the union of those locks, and each package is aliased once. That is what " +
                  "makes two modules that both call their hub the obvious thing work when a " +
                  "third depends on both. It also means a module can reach a package only " +
                  "another module's lock names, which resolves today and breaks the day that " +
                  "module leaves the build, so state in your own lock everything you import. " +
                  "Versions are chosen build-wide, the highest request winning — see " +
                  "`pub.settings`. `dart_pub` and names starting `dart_pub_` or `dart_pub-` are the " +
                  "extension's own repositories, and a `pub.package()`'s repository has " +
                  "the package's name, so a hub of any of those names is refused.",
            mandatory = True,
        ),
        "lock": attr.label(
            doc = "The pubspec.lock file to parse.",
            mandatory = True,
            allow_single_file = True,
        ),
        "ignore_hooks": attr.string_list(
            doc = "Pub package names whose `hook/build.dart` is knowingly irrelevant to this " +
                  "build (its native code is never reached). Suppresses the unreplaced-hook " +
                  "error for them. This is a declaration you make deliberately; it is never a " +
                  "default. Only the root module may set it: whether a hook matters depends on " +
                  "the programs the build makes, which are the root's.",
            default = [],
        ),
        "resolve": attr.string_keyed_label_dict(
            doc = "Locked packages served by a target of yours instead of what the lock " +
                  "describes, each package name with the target that builds that package " +
                  "(its `DartPackageInfo` must carry that name, which is checked when the " +
                  "target is analyzed). Every `path` package in the lock must be named in " +
                  "exactly one of `resolve`, `build_from_pubspec` or `ignored`; a " +
                  "`hosted`, `git` or `sdk` package may be listed here. A listed package is that target " +
                  "for the whole build: its hub label aliases it, and every locked package " +
                  "that depends on it depends on the target. The lock's version of it is not " +
                  "checked. The lock's own package, or a member of its workspace, may be listed too, when a " +
                  "locked package depends on it. Any other name the lock does not list is an error, as is a package two " +
                  "`from_lock` calls map to different targets.",
            default = {},
        ),
        "build_from_pubspec": attr.string_list(
            doc = "`path` packages of the lock to build from their directory, as a hosted " +
                  "package is built from its archive: the lock's path, resolved against the " +
                  "lock's directory, holds the package, and its `pubspec.yaml`, `lib/`, " +
                  "`hook/` and license file are served from there. For a package with no " +
                  "Bazel build of its own; one with a `BUILD` file is mapped with `resolve`. " +
                  "The package is never vendored: its files are the checkout's or this " +
                  "machine's. The directory may be outside the repository, by an absolute " +
                  "path or one leaving it, and the build then depends on this machine. Two " +
                  "locks building one package must name the same directory.",
            default = [],
        ),
        "ignored": attr.string_dict(
            doc = "`path` packages of the lock that nothing in the build may use, each with " +
                  "the reason, such as a package only an editor or a pub-side tool reads. " +
                  "Its hub label exists, and anything that depends on it fails at analysis " +
                  "with that reason.",
            default = {},
        ),
    },
    doc = "The packages a `pubspec.lock` names, each built as a library with the " +
          "dependencies its pubspec states and aliased in the hub `name`. `hosted` and " +
          "`git` packages are fetched; every `path` package is named in `resolve`, " +
          "`build_from_pubspec` or `ignored`; an `sdk` package is skipped unless `resolve` " +
          "maps it. pub.dev's `runfiles` is published from `@rules_dart//dart/runfiles`, " +
          "so it is that target, whichever version the lock names, unless `resolve` maps " +
          "it elsewhere.",
)

_settings = tag_class(
    attrs = {
        "check_direct_dependencies": attr.string(
            doc = "What to do when one of the root module's own requests (a " +
                  "`pub.package()` or a hosted lock entry) is raised by a higher request " +
                  "elsewhere in the build: `warning` (the default) prints the package, both " +
                  "versions, who raised it and how to raise the root's, `error` fails the " +
                  "build with that message, and `off` says nothing. Raising another module's " +
                  "request is what a minimum means and is never reported. Bazel's " +
                  "`--check_direct_dependencies` does the same for `bazel_dep`.",
            default = "warning",
            values = CHECK_LEVELS,
        ),
    },
    doc = "How the extension reports the build's version choices. Every statement of a " +
          "hosted package's version, each module's `pub.package()` and each lock entry " +
          "alike, is a request, and the highest is built, as Bazel's minimal version " +
          "selection does for modules. Two requests of one version must pin one digest. " +
          "The requests are this extension's: rules_flutter's `flutter_pub` chooses among " +
          "its own, so a package both fetch at different versions is two copies, and a " +
          "program reaching both fails, naming them. " +
          "Only the root module may use this tag, at most once.",
)

def _pub_impl(ctx):
    # The root's settings, and the packages whose hooks it declared
    # irrelevant: a package is one repository however many tags name it, so
    # the flag is per package, never per tag.
    settings = root_only_settings(ctx.modules)
    if settings.error:
        fail(settings.error)
    ignore_hooks = settings.ignore_hooks

    # Repos the root module names, mapped to whether every naming is a
    # `dev_dependency = True` usage: Bazel checks the root's `use_repo` calls
    # against that split, and fails a dev-only root that reports non-dev repos.
    root_repos = {}

    # Every lock, parsed once, and every declaration, in module order.
    locks = []
    declarations = []
    for mod in ctx.modules:
        for lock_tag in mod.tags.from_lock:
            lock = parse_pubspec_lock(ctx.read(lock_tag.lock), lock_tag.lock)
            locks.append(struct(module = mod, tag = lock_tag, packages = lock.packages))
            if mod.is_root:
                root_repos[lock_tag.name] = root_repos.get(lock_tag.name, True) and ctx.is_dev_dependency(lock_tag)
        for pkg in mod.tags.package:
            declarations.append(struct(module = mod, tag = pkg))
            if mod.is_root:
                root_repos[pkg.name] = root_repos.get(pkg.name, True) and ctx.is_dev_dependency(pkg)

    plan = plan_pub_locks(locks, _SPOKE_PREFIX, declarations, check = settings.check, ctx = ctx)
    for warning in plan.warnings:
        # buildifier: disable=print
        print(warning)
    if plan.errors:
        fail("\n\n".join(plan.errors))

    cycles = plan_cycles([module_cycles(mod) for mod in ctx.modules], plan.fetched, plan.not_built)
    if cycles.error:
        fail(cycles.error)

    # A package whose winning request is a `pub.package()` is a source and a
    # library repository, as a locked one is, so it is planned with the others
    # and can be in a cycle with them. Its library repository is named for it.
    explicit = {name: pkg for name, pkg in plan.hosted.items() if pkg.declared}
    pub_lock_index(
        name = index_repo(_SPOKE_PREFIX),
        versions = plan.fetched,
        sources = {name: source_label(_SPOKE_PREFIX, name) for name in plan.fetched.keys() + plan.served.keys()},
        explicit_packages = sorted(explicit.keys()),
        # An ignored package's library repository is where its dependents
        # look, as for a mapped one.
        resolved_packages = sorted(plan.resolved.keys() + plan.ignored.keys()),
        unsupplied = {name: u.why for name, u in plan.unsupplied.items()},
        cycles = [" ".join(c) for c in cycles.declared],
        advisory_cycles = [" ".join(c) for c in cycles.advisory],
        served = {name: str(pkg.target) for name, pkg in plan.served.items()},
    )

    def library(name):
        if name in explicit:
            return name
        return library_repo(_SPOKE_PREFIX, name)

    def member(name, version):
        return dict(
            name = source_repo(_SPOKE_PREFIX, name),
            code_assets = curated_code_assets(name, version),
            ignore_hook = name in ignore_hooks,
        )

    for name, pkg in plan.hosted.items():
        pub_archive_files(
            name = files_repo(_SPOKE_PREFIX, name),
            package_name = name,
            version = pkg.version,
            sha256 = pkg.sha256,
            base_url = pkg.url,
        )
        pub_lock_package(files = pub_files_label(files_repo(_SPOKE_PREFIX, name)), **member(name, pkg.version))
    for name, pkg in plan.git.items():
        entry = pkg.entry
        pub_git_files(
            name = files_repo(_SPOKE_PREFIX, name),
            package_name = name,
            version = entry.version,
            url = entry.url,
            resolved_ref = entry.resolved_ref,
            path = entry.path,
            lock = entry.lock,
        )
        pub_lock_package(files = pub_files_label(files_repo(_SPOKE_PREFIX, name)), **member(name, entry.version))
    for name, pkg in plan.built.items():
        entry = pkg.entry
        pub_lock_path_package(
            package_name = name,
            version = entry.version,
            lock = entry.lock_file,
            path = entry.path,
            **member(name, entry.version)
        )
    for name in plan.fetched:
        pub_lock_library(
            name = library(name),
            package_name = name,
            index = index_label(_SPOKE_PREFIX),
            spoke_prefix = _SPOKE_PREFIX,
        )

    for name, pkg in plan.ignored.items():
        pub_lock_ignored(
            name = library_repo(_SPOKE_PREFIX, name),
            package_name = name,
            lock = pkg.lock_label,
            reason = pkg.reason,
        )
    for name, pkg in plan.served.items():
        pub_lock_resolved_pubspec(
            name = source_repo(_SPOKE_PREFIX, name),
            package_name = name,
            version = pkg.version,
            lock = pkg.lock,
            path = pkg.path,
        )
    for name, resolved in plan.resolved.items():
        pub_lock_resolved(
            name = library_repo(_SPOKE_PREFIX, name),
            package_name = name,
            actual = str(resolved.target),
        )

    def library_label(name):
        return "@{repo}//:{name}".format(repo = library(name), name = name)

    # A declared package whose library repository is not named for it, because
    # a lock entry wins its version or the root's lock supplies it, keeps a
    # repository of its name for its module's `use_repo`.
    for name in plan.declared:
        if name not in explicit:
            pub_lock_hub(
                name = name,
                packages = {name: library_label(name)},
            )

    for hub_name, packages in plan.hubs.items():
        pub_lock_hub(
            name = hub_name,
            packages = {name: library_label(name) for name in packages},
            versions = {name: plan.fetched[name] for name in packages if name in plan.fetched},
            sources = {name: source_label(_SPOKE_PREFIX, name) for name in packages if name in plan.fetched},
        )

    # The repositories are fixed by the tags and the locks read above: a
    # hosted package without a sha256 or a git package without a commit id
    # fails, so nothing depends on what a server holds on the day. What a
    # directory outside the repository holds is its repository's to watch.
    return ctx.extension_metadata(
        root_module_direct_deps = [name for name, dev in root_repos.items() if not dev],
        root_module_direct_dev_deps = [name for name, dev in root_repos.items() if dev],
        reproducible = True,
    )

pub = module_extension(
    implementation = _pub_impl,
    tag_classes = {
        "package": _package,
        "from_lock": _from_lock,
        "cycle": _cycle,
        "settings": _settings,
    },
    doc = "Declares pub package dependencies (hosted, git and path) for download and use as dart_library targets.",
)
