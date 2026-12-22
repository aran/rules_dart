"""The shared source-assembly helper.

The Dart toolchain resolves a `part` directive by filesystem adjacency to its
library, and a package's `package:` imports against a single `rootUri`. So a
package whose files are split between the source tree and `bazel-out` (because a
`dart_codegen` writes generated members) must be reassembled into one real
directory before `dart compile`/`dart` will resolve it.

`assemble_source_dir` does that with bazel-lib's `copy_to_directory` (portable on
Windows, no bash, no symlink privilege). It copies and never hardlinks: a
hardlink to a generated symlink is a hardlink to the source it names. A
consumer that needs one directory per package assembles each package's complete
file set at build time via `colocate_packages` — the consumer is the only place
that sees a package's files across all of its `dart_library` fragments.
`dart_source_set` exposes the same assembly as a standalone, package-agnostic
primitive (consumed via `dart_library`'s `srcs_dir`).
"""

load("@bazel_lib//lib:copy_to_directory.bzl", "copy_to_directory_bin_action")
load("//dart/private:dart_info.bzl", "derived_package_info")

visibility("//dart/...")

# A `Label`, so a rule in another module that declares these toolchains finds
# rules_dart's `bazel_lib` whether or not it depends on `bazel_lib` itself.
COPY_TO_DIRECTORY_TOOLCHAINS = [Label("@bazel_lib//lib:copy_to_directory_toolchain_type")]

def needs_source_assembly(srcs):
    """Whether `srcs` must be assembled into one directory before compilation.

    A pure source-tree package already lives in one directory; the moment any
    member is generated (in `bazel-out`), the package's files straddle two real
    directories and must be co-located.

    Args:
      srcs: A list of File objects (a rule's own `ctx.files.srcs`).

    Returns:
      True iff at least one File is not a source-tree file.
    """
    for f in srcs:
        if not f.is_source:
            return True
    return False

def assemble_source_dir(ctx, name, srcs, root_paths = ["."], replace_prefixes = {}, include_external_repositories = [], exclude_srcs_patterns = []):
    """Assembles `srcs` into one tree-artifact directory and returns it.

    Source and generated files are copied into a single declared directory at
    their package-relative paths (default `root_paths = ["."]` strips the owning
    Bazel package prefix, yielding the `lib/...` layout the Dart `rootUri`
    expects).

    Args:
      ctx: The rule context (must carry `COPY_TO_DIRECTORY_TOOLCHAINS`).
      name: Basename for the declared directory (unique within the package).
      srcs: List of File objects (source and/or generated) to assemble.
      root_paths: `copy_to_directory` root paths; `"."` is the current package.
      replace_prefixes: `copy_to_directory` prefix rewrites for cross-package layout.
      include_external_repositories: `copy_to_directory` external repo name
        patterns; external files are excluded unless their repo matches, and
        matching files are staged at their repo-relative paths.
      exclude_srcs_patterns: `copy_to_directory` patterns of the paths left
        out, matched before `replace_prefixes`.

    Returns:
      The assembled directory File (a tree artifact).
    """
    dst = ctx.actions.declare_directory(name)
    copy_to_directory_bin_action(
        ctx,
        name = name,
        dst = dst,
        copy_to_directory_bin = ctx.toolchains["@bazel_lib//lib:copy_to_directory_toolchain_type"].copy_to_directory_info.bin,
        files = srcs,
        root_paths = root_paths,
        replace_prefixes = replace_prefixes,
        include_external_repositories = include_external_repositories,
        exclude_srcs_patterns = exclude_srcs_patterns,
        # Always copy. `copy_to_directory`'s default hardlinks every file that
        # is not a source file, and a generated symlink to a source file is one:
        # hardlinking it links the user's file, which Bazel then makes
        # read-only (and executable) along with the output tree.
        hardlink = "off",
    )
    return dst

def package_source_roots(package_root):
    """The `copy_to_directory` roots that strip a package's directory.

    An external package's `package_root` is in `short_path` form
    (`../repo/pkg`), but `copy_to_directory` drops external files unless their
    repository is listed and matches `root_paths` against the repo-relative
    path (`pkg`).

    Args:
      package_root: The package's `package_root`.

    Returns:
      `struct(root_paths, external_repositories)`, both lists.
    """
    if package_root.startswith("../"):
        repo, _, rest = package_root[len("../"):].partition("/")
        return struct(root_paths = [rest] if rest else [], external_repositories = [repo])
    return struct(root_paths = [package_root] if package_root else ["."], external_repositories = [])

def package_for(short_path, packages):
    """Returns the package_name owning `short_path` (see `package_record_for`).

    Callers matching many files against one package list build the index once
    (`package_record_index`) and call `package_record_for_index`: this wrapper
    rebuilds it on every call.

    Args:
      short_path: A File's `short_path`.
      packages: List of `DartPackageInfo` (read for `package_name` and `package_root`).

    Returns:
      The matching `package_name`, or `None` if no package owns the path.
    """
    record = package_record_for(short_path, packages)
    return record.package_name if record != None else None

def package_record_for(short_path, packages):
    """Returns the package record owning `short_path`, by longest matching `package_root`.

    A package owns its `<package_root>/lib/` subtree and nothing else in the
    directory: `lib/` is what a `package:` URI can reach, and staging strips
    `package_root`, so a `test/` or `tool/` file co-located into the package would
    land somewhere no import resolves — and a generated entrypoint would lose
    the relative imports that resolved from its real location. The rule is the
    same wherever the package sits. Among several matches the longest `package_root`
    wins; the root package's is empty, so it is taken only when nothing else
    matched at all.

    The one path that is not under `lib/` is `package_root` itself, which matches
    exactly. That is a package whose files arrive as one opaque directory — a
    `dart_library(srcs_dir = ...)`, or a record `colocate_packages` already
    rewrote to its `.pkgsrcs` directory — where the directory *is* the package
    root and `lib/` sits inside it.

    Args:
      short_path: A File's `short_path`.
      packages: List of `DartPackageInfo` (read for `package_name` and `package_root`).

    Returns:
      The matching record, or `None` if no package owns the path. A package
      split across several `package_root`s has a record per root, and the one
      whose root holds the file is returned.
    """
    return package_record_for_index(short_path, package_record_index(packages))

def package_record_index(packages):
    """Indexes package records by `package_root`, for `package_record_for_index`.

    Where several records share a `package_root`, the first keeps it, as the scan
    in list order always decided.

    Args:
      packages: List of `DartPackageInfo` (read for `package_root`).

    Returns:
      Dict of `package_root` to the first record with it.
    """
    index = {}
    for p in packages:
        if p.package_root not in index:
            index[p.package_root] = p
    return index

def package_index(packages):
    """Indexes packages by `package_root`, for `package_for_index`.

    Args:
      packages: List of `DartPackageInfo` (read for `package_name` and `package_root`).

    Returns:
      Dict of `package_root` to the first record with it.
    """
    return package_record_index(packages)

def package_for_index(short_path, index):
    """`package_for` against an index from `package_index`.

    Args:
      short_path: A File's `short_path`.
      index: Dict from `package_index`.

    Returns:
      The matching `package_name`, or `None` if no package owns the path.
    """
    record = package_record_for_index(short_path, index)
    return record.package_name if record != None else None

def package_record_for_index(short_path, index):
    """`package_record_for` against an index from `package_record_index`.

    The only `package_root`s that can own a path are the path itself (an opaque
    package directory) and each prefix that ends just before a `lib` component
    of it. Trying those longest first and taking the first that names a record
    is the longest-match rule in time proportional to the path's depth, not to
    the number of packages: a target matches every file of its closure, so the
    scan cost files x packages.

    Args:
      short_path: A File's `short_path`.
      index: Dict of `package_root` to record, from `package_record_index`.

    Returns:
      The matching record, or `None` if no package owns the path.
    """

    # The path itself is longer than any prefix of it. The root package's
    # empty `package_root` owns only its `lib/`, never a path by equality.
    if short_path:
        record = index.get(short_path)
        if record != None:
            return record
    parts = short_path.split("/")
    for i in range(len(parts) - 1, -1, -1):
        if parts[i] == "lib":
            record = index.get("/".join(parts[:i]))
            if record != None:
                return record
    return None

def colocate_packages(ctx, packages, all_srcs, members = {}):
    """Co-locates each package's split source/generated files into one directory.

    Groups `all_srcs` by the package whose `lib/` they belong to (longest
    `package_root` match — see `package_for`).
    Any package with at least one generated file (and not already a single
    pre-assembled directory) is assembled into one tree-artifact directory, so it
    has a single real `rootUri` at compile time. This is what makes a package
    whose files are split across the source tree and `bazel-out` (codegen) and/or
    across several `dart_library` targets resolve — the consumer is the only place
    that sees the package's complete file set.

    Args:
      ctx: The rule context (must carry `COPY_TO_DIRECTORY_TOOLCHAINS`).
      packages: List of `DartPackageInfo` (from `collect_packages`).
      all_srcs: Flat list of transitive source Files.
      members: Dict of package name to Files that belong to that package
        outside its `lib/` — an executable's own sources, when it states the
        package. They are assembled with the package's `lib/` so they sit
        inside its root, where its `languageVersion` applies.

    Returns:
      `(packages2, srcs2)` — packages with each assembled package's `package_root`
      rewritten to its assembled directory, and the matching File list (assembled
      directories plus untouched files) to feed the compile action.
    """
    by_pkg = {}
    loose = []
    index = package_index(packages)
    for f in all_srcs:
        name = package_for_index(f.short_path, index)
        if name == None:
            loose.append(f)
        elif name in by_pkg:
            by_pkg[name].append(f)
        else:
            by_pkg[name] = [f]
    for name, files in members.items():
        by_pkg[name] = by_pkg.get(name, []) + files

    # Files matching no package (pub/transitive sources that only ride along in
    # transitive_srcs) are already co-located in their own source location; pass
    # them through unchanged as compile inputs.
    packages2 = []
    srcs2 = list(loose)
    for p in packages:
        files = by_pkg.get(p.package_name, [])
        already_dir = len(files) == 1 and files[0].is_directory
        if needs_source_assembly(files) and not already_dir:
            mangled = p.package_name
            for ch in ["/", ":", ".", "+"]:
                mangled = mangled.replace(ch, "_")
            roots = package_source_roots(p.package_root)
            assembled = assemble_source_dir(
                ctx,
                ctx.label.name + "." + mangled + ".pkgsrcs",
                files,
                root_paths = roots.root_paths,
                include_external_repositories = roots.external_repositories,
            )

            # Only `package_root` changes. Everything else the record carries —
            # its language version, the code assets the package owns — is as
            # true of the assembled copy as of the original, and is carried
            # through rather than re-listed here.
            packages2.append(derived_package_info(p, package_root = assembled.short_path))
            srcs2.append(assembled)
        else:
            packages2.append(p)
            for f in files:
                srcs2.append(f)
    return packages2, srcs2
