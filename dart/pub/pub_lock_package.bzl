"""Repository rules that fetch a single pub package, and the helpers another pub extension builds with.

Each hosted, git or built-from-pubspec path package gets its own source
repository (spoke), holding its files and the facts it states about itself as
a `pub_package_member`: `pub_lock_package` for a hosted or git package,
`pub_lock_path_package` for a path one, wherever its directory is. A hosted
or git package's files are fetched into a repository of their own
(`pub_archive_files`, `pub_git_files`), which the source repository names by
label and links none of, so Bazel's repository cache keeps one copy of each
package version however often the generated build changes, and takes the
source repository from the cache too. The files repository records what it fetched,
from which the source repository states the package's name, version and source
(`pub_files_fetched`).
Which packages it is built with — its dependency cycle, if pub resolved one —
is decided by its library repository (`pub_lock_library`), which the hub's
`@hub//:pkg` aliases point at. A `path` package `resolve` maps to a target of
the user's gets `pub_lock_resolved_pubspec` instead, which holds only the
dependencies its pubspec states, so that planning finds a cycle through it.
The two rules serving a `path` package read this machine's files, so both are
`local`, as `local_repository` is: `bazel vendor` leaves them out.

What follows is for another pub extension (rules_flutter's `flutter_pub`), so
that it decides, fetches and states each package as `pub` does.

Deciding. `plan_pub_locks`, given every module's parsed locks, says which entry
of each package is built, which packages a target serves, which are built from
their pubspec or ignored, the version of each hosted package, and every
refusal, all as values. A package the extension supplies itself (the Flutter
SDK's) is named by the function it passes. Its pieces stay exported for the
extension's other needs: `pub_lock_mapping_error` checks how a tag maps one
lock's packages, `pub_lock_entry` reads a package of a lock,
`pub_lock_disagreement_errors` compares the entries a package has across
locks, and `published_by_rules_dart` names the packages rules_dart publishes.
`root_only_settings` reads the root-only statements of an extension's
`settings` tag and ignored hooks, and `pub_cycle_plan.bzl`'s `plan_cycles` its
`cycle` declarations.

Fetching. `pub_archive_files` and `pub_git_files` fetch a hosted or git
package into a repository of its own, which a repository that builds it
(named by `pub_files_label`) refers to by label, or links in with
`link_pub_files`, and `pub_files_fetched` reads what it fetched.
`link_pub_path` serves a path package's directory, `pub_lock_path_directory` finds it from the lock and the
entry's `path`, wherever it is, and `pub_lock_path_source` gives its source.
A lock may name a directory outside its repository, by an absolute path or
one leaving it; a repository serving a `path` package, wherever it is, is
`local = True`. `pub_lock_resolved_pubspec` records the dependencies of a
`path` package `resolve` maps, which `read_pubspec_dependencies`
(`pub_graph.bzl`) reads, and why its pubspec cannot be planned with, if it
cannot, which `read_pubspec_refusal` reads: a library repository reaching the
package fails its build with that message instead of planning it as having no
dependencies.

Stating. A package's source repository's BUILD file is
`make_pub_member_build_content` and its library repository's
`make_pub_library_build_content`, each with the rule of the extension's
choosing; `classify_pub_hooks` says what its hooks mean for it, and
`find_pub_license_file` finds its license file as `flutter build` does. `pub_hosted_purl` and `pub_git_purl` give a fetched
package's purl, which an SBOM lists. `pub_hosted_source`, `pub_git_source` and
`pub_path_source` give a package's source: what it was fetched as, its
fetched identity, and its purl if it has one, which
`make_package_metadata_content` takes whole. `pub_package_identity` gives the
loads a source's declaration needs (`fetched_package_metadata.bzl`) and, for a
purl, the `package_metadata` target and `REPO.bazel` that state it for the
whole repository, as Bazel's supply-chain metadata expects of a repository
fetched from a registry.
"""

load("//dart/pub:pub_graph.bzl", "write_pubspec_dependencies")
load("//dart/pub:pubspec.bzl", "read_pubspec")
load("//dart/pub/private:build_content.bzl", _classify_pub_hooks = "classify_pub_hooks", _find_pub_license_file = "find_pub_license_file", _make_package_metadata_content = "make_package_metadata_content", _make_pub_library_build_content = "make_pub_library_build_content", _make_pub_member_build_content = "make_pub_member_build_content", _pub_git_purl = "pub_git_purl", _pub_git_source = "pub_git_source", _pub_hosted_purl = "pub_hosted_purl", _pub_hosted_source = "pub_hosted_source", _pub_package_identity = "pub_package_identity", _pub_path_is_outside = "pub_path_is_outside", _pub_path_source = "pub_path_source")
load("//dart/pub/private:pub_files.bzl", "FILES_LOAD", "FILES_MARKER", _pub_archive_files = "pub_archive_files", _pub_files_label = "pub_files_label", _pub_git_files = "pub_git_files")
load("//dart/pub/private:pub_files_names.bzl", "read_files_load")
load("//dart/pub/private:pub_lock_checks.bzl", _pub_lock_disagreement_errors = "pub_lock_disagreement_errors", _pub_lock_entry = "pub_lock_entry", _pub_lock_mapping_error = "pub_lock_mapping_error", _published_by_rules_dart = "published_by_rules_dart")
load("//dart/pub/private:pub_lock_plan.bzl", _plan_pub_locks = "plan_pub_locks")
load("//dart/pub/private:pub_path.bzl", _link_pub_path = "link_pub_path", _pub_lock_path_directory = "pub_lock_path_directory", _pub_lock_path_source = "pub_lock_path_source")
load("//dart/pub/private:pub_refusal.bzl", "failing_target", "write_pubspec_refusal", _read_pubspec_refusal = "read_pubspec_refusal")
load("//dart/pub/private:pub_settings.bzl", _root_only_settings = "root_only_settings")

# Re-exported for other pub extensions (rules_flutter's): loading the private
# files directly would trip buildifier's bzl-visibility check.
plan_pub_locks = _plan_pub_locks
root_only_settings = _root_only_settings
published_by_rules_dart = _published_by_rules_dart
pub_lock_mapping_error = _pub_lock_mapping_error
pub_lock_entry = _pub_lock_entry
pub_lock_disagreement_errors = _pub_lock_disagreement_errors
make_package_metadata_content = _make_package_metadata_content
make_pub_member_build_content = _make_pub_member_build_content
make_pub_library_build_content = _make_pub_library_build_content
classify_pub_hooks = _classify_pub_hooks
find_pub_license_file = _find_pub_license_file
pub_hosted_purl = _pub_hosted_purl
pub_git_purl = _pub_git_purl
pub_hosted_source = _pub_hosted_source
pub_git_source = _pub_git_source
pub_path_source = _pub_path_source
pub_lock_path_directory = _pub_lock_path_directory
pub_lock_path_source = _pub_lock_path_source
pub_package_identity = _pub_package_identity
link_pub_path = _link_pub_path
pub_archive_files = _pub_archive_files
pub_git_files = _pub_git_files
pub_files_label = _pub_files_label
read_pubspec_refusal = _read_pubspec_refusal

# Names a source repository owns at its root: Bazel's own files, which
# would make the root another package or repository, and what the source
# repository writes, which must never write through a link into the files.
_NEVER_LINKED = ["BUILD", "BUILD.bazel", "MODULE.bazel", "REPO.bazel", "WORKSPACE", "WORKSPACE.bazel", "WORKSPACE.bzlmod", FILES_LOAD]

def link_pub_files(rctx, files, written = []):
    """Links a files repository's package into a source repository's root.

    Each entry at the package's root is linked at its own name, except Bazel's
    files and the names in `written`, so the source repository can write its
    own at its root. Write only at the root, and only names in `written`:
    writing below it would write through a link into the files, which other
    repositories share.

    The links name a path in this output base, so a repository calling this
    must not mark itself reproducible: a cached copy would link into another.
    `bazel vendor` rewrites them to name whichever output base builds, and
    the source repository's BUILD file must begin with the load this returns,
    so that Bazel makes the files repository there before reading through
    the links: a vendored source repository is never fetched again.

    Args:
        rctx: The source repository's `repository_ctx`.
        files: The files root's label, as `pub_files_label` gives it: a
            repository's root, or a directory of it that
            `write_pub_files_root` marked.
        written: Root names the caller writes, which are not linked.

    Returns:
        The load statement the source repository's BUILD file begins with.
    """
    root = rctx.path(files).dirname
    skip = _NEVER_LINKED + written

    # What the source repository writes describes these files, so it is made
    # again whenever they change: a lock that moves the package's version
    # fetches its files again, and naming the files repository records nothing
    # of their content. The tree's digest covers the names read here.
    rctx.watch_tree(root)
    for child in root.readdir(watch = "no"):
        if child.basename not in skip:
            rctx.symlink(child, child.basename)
    return 'load("{}", "FILES")\n'.format(files.same_package_label(FILES_LOAD))

def pub_files_fetched(rctx, files):
    """What a files repository fetched, and so what the package it holds is.

    `pub_archive_files` and `pub_git_files` record what they fetched. A source
    repository states the package's name, version and source from
    that record, never from attributes of its own, which could describe bytes
    its files repository never fetched.

    Args:
        rctx: The source repository's `repository_ctx`.
        files: The files repository's label, as `pub_files_label` gives it.

    Returns:
        `struct(package_name, version, source)`: the package's source
        (`pub_hosted_source`, `pub_git_source`). None for files whose
        repository records nothing (`write_pub_files_root` without `fetched`).
    """

    record = read_files_load(rctx.read(rctx.path(files).dirname.get_child(FILES_LOAD), watch = "yes"))
    if record == None:
        return None
    name = record["package_name"]
    version = record["version"]
    if record["source"] == "hosted":
        return struct(
            package_name = name,
            version = version,
            source = _pub_hosted_source(name, version, record["sha256"], record["base_url"]),
        )
    return struct(
        package_name = name,
        version = version,
        source = _pub_git_source(
            name,
            version,
            record["url"],
            record["resolved_ref"],
            record["path"],
            Label(record["lock"]) if record["lock"] else None,
        ),
    )

# What a Dart package's build reads from its directory.
_PATH_PACKAGE_ENTRIES = ["pubspec.yaml", "lib", "hook", "LICENSE", "NOTICES"]

# A path package's files are the user's, outside Bazel's control, and a refused
# pubspec may be this host's refusal (no Dart SDK): neither is reproducible. A
# hosted or git package's member (`files` set) reads only its files repository,
# which is pinned, and its attributes, so it is.
def _write_member(ctx, package_name, version, source, refusal = None, files = None):
    # The package's files are this repository's own, or another repository's,
    # which a member of one names by label and never links in.
    root = ctx.path(files).dirname if files else ctx.path(".")
    prefix = str(files.same_package_label(FILES_MARKER)).removesuffix(FILES_MARKER) if files else ""

    def child(name):
        path = root.get_child(name)
        if files:
            ctx.watch(path)
        return path

    # Read the package's SDK constraint, to mirror pub's per-package
    # languageVersion behaviour, and its dependencies, which it records for
    # its library repository and the library repositories of packages that
    # reach it: parsed once here, not by each.
    language_version = ""
    pubspec_deps = []
    constraints = {}
    if not refusal and child("pubspec.yaml").exists:
        read = read_pubspec(ctx, package_name, version, directory = root if files else None)
        refusal = read.error
        if not refusal:
            language_version = read.pubspec.language_version
            pubspec_deps = read.pubspec.dependencies
            constraints = read.pubspec.constraints
    write_pubspec_dependencies(ctx, pubspec_deps)
    write_pubspec_refusal(ctx, refusal)
    if refusal:
        # The whole lock is materialised, packages no build uses included.
        ctx.file("BUILD.bazel", failing_target(package_name, refusal))
        return ctx.repo_metadata(reproducible = False)

    # A package that builds native code declares a build hook. rules_dart
    # cannot run it, so unless a curated `dart_code_asset` replaces it — or the
    # user has declared it irrelevant — record it for the consuming binary to
    # complain about. Recording rather than failing here is deliberate: the
    # whole lock is materialised, including packages nothing depends on. A link
    # hook is recorded too, for a linked program to run.
    hooks = _classify_pub_hooks(
        has_build_hook = child("hook/build.dart").exists,
        has_link_hook = child("hook/link.dart").exists,
        build_hook_handled = bool(ctx.attr.code_assets) or ctx.attr.ignore_hook,
    )

    ctx.file("BUILD.bazel", _make_pub_member_build_content(
        name = package_name,
        language_version = language_version,
        code_assets = ctx.attr.code_assets,
        unreplaced_hook = hooks.unreplaced_hook,
        version = version,
        link_hook = hooks.link_hook,
        license_file = _find_pub_license_file(ctx, root),
        source = source,
        files = prefix,
        dependency_constraints = constraints,
    ))

    # What the package is and where it came from, for every target in the
    # repository. A path package's files are its repository's own, which
    # states their origin.
    repo_file = _pub_package_identity(source).repo_file
    if repo_file:
        ctx.file("REPO.bazel", repo_file)
    return ctx.repo_metadata(reproducible = bool(files))

def _pub_lock_package_impl(ctx):
    fetched = pub_files_fetched(ctx, ctx.attr.files)
    if fetched == None:
        fail("@{}: its files repository {} records nothing it fetched: name one `pub_archive_files` or `pub_git_files` makes.".format(ctx.original_name, ctx.attr.files))
    return _write_member(
        ctx,
        fetched.package_name,
        fetched.version,
        fetched.source,
        files = ctx.attr.files,
    )

def _pub_lock_path_package_impl(ctx):
    directory = pub_lock_path_directory(ctx, ctx.attr.lock, ctx.attr.path)
    problem = link_pub_path(ctx, directory, _PATH_PACKAGE_ENTRIES)
    if not problem and not ctx.path("pubspec.yaml").exists:
        # A directory an uninitialized submodule left, say: nothing to build from.
        problem = ("%s has no pubspec.yaml. The lock lists the package by path; check it " +
                   "out there, or name it in `resolve` or `ignored` instead.") % directory
    refusal = None
    if problem:
        refusal = "Pub package \"%s\" %s cannot be built: %s" % (ctx.attr.package_name, ctx.attr.version, problem)
    source = pub_lock_path_source(ctx, ctx.attr.lock, ctx.attr.path)
    return _write_member(ctx, ctx.attr.package_name, ctx.attr.version, source, refusal = refusal)

_MEMBER_ATTRS = {
    "ignore_hook": attr.bool(
        doc = "Suppress the unreplaced-hook diagnostic for this package. Set by " +
              "`pub.from_lock(ignore_hooks = [...])` or " +
              "`pub.package(ignore_hook = True)`; never a default.",
        default = False,
    ),
    "code_assets": attr.string_list(
        doc = "Labels of `dart_code_asset` targets replacing this package's " +
              "`hook/build.dart` output. Resolved by the `pub` extension from " +
              "rules_dart's curated registry; stated on the generated " +
              "`dart_package_metadata` so they propagate to every consumer.",
        default = [],
    ),
}

def pub_lock_package_impl(ctx):
    """Implementation of `pub_lock_package`, exposed so a test can run it.

    Args:
        ctx: The repository context.

    Returns:
        The repository's `repo_metadata`.
    """
    return _pub_lock_package_impl(ctx)

pub_lock_package = repository_rule(
    implementation = _pub_lock_package_impl,
    attrs = _MEMBER_ATTRS | {
        "files": attr.label(
            doc = "The package's files repository, as `pub_files_label` names it: " +
                  "`pub_archive_files` or `pub_git_files`, whose record of what it " +
                  "fetched gives the package's name, version and source.",
            mandatory = True,
        ),
    },
    doc = "Generates the build of a single hosted or git package, from a pubspec.lock or a " +
          "`pub.package()`, over the files `pub_archive_files` or `pub_git_files` fetched.",
)

pub_lock_path_package = repository_rule(
    implementation = _pub_lock_path_package_impl,
    attrs = _MEMBER_ATTRS | {
        "package_name": attr.string(
            doc = "The pub package name.",
            mandatory = True,
        ),
        "version": attr.string(
            doc = "The package version, as pubspec.lock records it.",
            mandatory = True,
        ),
        "lock": attr.label(
            doc = "The lock, against whose directory a relative `path` is resolved.",
            allow_single_file = True,
            mandatory = True,
        ),
        "path": attr.string(
            doc = "The package's directory: the lock's `description.path`, normalized.",
            mandatory = True,
        ),
    },
    # Its files are this machine's, inside the lock's repository or outside it:
    # like `local_repository`, so `bazel vendor` leaves it out. Its inputs are
    # watched, so editing them refetches it.
    local = True,
    doc = "Serves a `source: path` package from its directory, built from its pubspec, and " +
          "generates a BUILD file. The directory may be outside the lock's repository, by an " +
          "absolute path or one leaving it.",
)

def _pub_lock_resolved_pubspec_impl(ctx):
    pubspec = pub_lock_path_directory(ctx, ctx.attr.lock, ctx.attr.path).get_child("pubspec.yaml")
    ctx.watch(pubspec)
    dependencies = []
    refusal = None
    if pubspec.exists and not pubspec.is_dir:
        ctx.symlink(pubspec, "pubspec.yaml")
        read = read_pubspec(ctx, ctx.attr.package_name, ctx.attr.version)
        dependencies = read.pubspec.dependencies if read.pubspec else []
        refusal = read.error
    elif not _pub_path_is_outside(ctx.attr.lock, ctx.attr.path):
        # Only a pub package reaching this one needs its pubspec, to plan with.
        # One outside the repository may be missing where another machine
        # wrote the lock; a target builds the package, so that stops nothing.
        refusal = ("%s(): %s lists package `%s` at `%s`, and %s does not exist. " +
                   "Check out the package there, or run `dart pub get` so the lock says where " +
                   "it is.") % (ctx.attr.from_lock, ctx.attr.lock, ctx.attr.package_name, ctx.attr.path, pubspec)
    write_pubspec_dependencies(ctx, dependencies)
    write_pubspec_refusal(ctx, refusal)
    ctx.file("BUILD.bazel", "")

    # Its pubspec is the user's, outside Bazel's control.
    return ctx.repo_metadata(reproducible = False)

pub_lock_resolved_pubspec = repository_rule(
    implementation = _pub_lock_resolved_pubspec_impl,
    attrs = {
        "package_name": attr.string(mandatory = True, doc = "The pub package name."),
        "version": attr.string(doc = "The package version, as pubspec.lock records it, for messages."),
        "lock": attr.label(
            doc = "The lock, against whose directory a relative `path` is resolved.",
            allow_single_file = True,
            mandatory = True,
        ),
        "path": attr.string(
            doc = "The package's directory: the lock's `description.path`, normalized.",
            mandatory = True,
        ),
        "from_lock": attr.string(
            doc = "The tag that fetches the lock, as `<extension>.<tag>`, for messages.",
            default = "pub.from_lock",
        ),
    },
    # Its pubspec is this machine's, as `pub_lock_path_package`'s files are.
    local = True,
    doc = "Records the pubspec dependencies of a `path` package `resolve` maps to a target of " +
          "the user's, so the library repositories of pub packages can find a cycle through it. " +
          "A pubspec outside the lock's repository that is not there records no dependencies.",
)
