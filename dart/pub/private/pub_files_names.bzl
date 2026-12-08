"""The names by which a source repository finds and loads its files repository.

No loads: a files repository's rule loads this, and each `.bzl` it loads is
part of the cache key of every package's files.
"""

visibility(["//dart/pub/..."])

# The file every files repository has, by which a source repository finds it.
FILES_MARKER = "BUILD.bazel"

# The file a source repository's BUILD file loads from its files repository,
# so that Bazel makes the files repository before reading through the links.
# Fetching the source repository does that too, but a vendored one is never
# fetched, and its links would then dangle while its globs run.
FILES_LOAD = "pub_files.bzl"

# The targets a files root's BUILD file declares: the package's Dart sources
# and the rest of its `lib/`, which a source repository names by label where
# it would glob files of its own. Every other file is exported by its path.
LIB_SRCS = "lib_srcs"
LIB_RESOURCES = "lib_resources"

FILES_BUILD = """\
filegroup(
    name = "{srcs}",
    srcs = glob(["lib/**/*.dart"], allow_empty = True),
    visibility = ["//visibility:public"],
)

filegroup(
    name = "{resources}",
    srcs = glob(
        ["lib/**"],
        exclude = ["lib/**/*.dart"],
        allow_empty = True,
    ),
    visibility = ["//visibility:public"],
)

# Every file, for a source repository to name by label what no filegroup
# here covers (a plugin's platform sources, the assets a pubspec lists): a glob
# cannot reach across repositories.
exports_files(
    ["{marker}"] + glob(
        ["**"],
        exclude = ["{marker}", "{srcs}", "{resources}"],
        allow_empty = True,
    ),
    visibility = ["//visibility:public"],
)
""".format(srcs = LIB_SRCS, resources = LIB_RESOURCES, marker = FILES_MARKER)

def files_root_prefix(directory):
    """The path a files root's names are under, from its repository's root.

    Args:
        directory: The root's directory relative to its repository's root, or
            "" for that root.

    Returns:
        "" or the directory with a trailing slash.
    """
    if directory == "":
        return ""
    parts = directory.split("/")
    if directory.startswith("/") or "" in parts or "." in parts or ".." in parts or "\\" in directory:
        fail("A pub files root's directory is a relative path written plainly, from its repository's root: {}".format(json.encode(directory)))
    return directory + "/"

def files_load_content(fetched):
    """The content of `FILES_LOAD`: `FILES`, what the files repository fetched.

    Args:
        fetched: A dict of strings, or None for files that state nothing.

    Returns:
        The file's content: Starlark, since the source repository's BUILD file
        loads it, that `read_files_load` reads back.
    """
    return "FILES = {}\n".format(json.encode(fetched) if fetched != None else "None")

def read_files_load(content):
    """What a files repository fetched, from the content of its `FILES_LOAD`.

    Args:
        content: What `files_load_content` wrote.

    Returns:
        The dict it was given, or None.
    """
    value = content.removeprefix("FILES = ").strip()
    return None if value == "None" else json.decode(value)

# The names that make a directory a Bazel package of its own.
_BUILD_FILE_NAMES = ["BUILD", "BUILD.bazel"]

def drop_unbuildable_entries(rctx, root, build_files = False):
    """Deletes what a package's files may hold that Bazel cannot build through.

    A symlink that leaves `root` or dangles goes, as pub's own extraction skips
    a link whose target leaves the package; it is judged by where it finally
    resolves, so a chain through an in-package link is caught too. So does a
    symlink to a directory enclosing it (`loop -> ..`), which makes every glob
    over it fail as an infinite expansion. With `build_files`, so does each
    BUILD file below `root`, which would cut the root's package at its
    directory. A symlink is never walked into and only ever deleted itself,
    never what it names, so nothing outside `root` is touched. A directory that
    is another files root (it holds `FILES_LOAD`) is left alone, with all
    under it.

    Reads only the tree on disk, so it does not depend on what fetched it.

    Args:
        rctx: The `repository_ctx` whose files to check.
        root: The package's directory.
        build_files: Whether to delete BUILD files below `root`.
    """
    real_root = str(root.realpath)

    # Directories to visit, relative to the root. Starlark has no recursion or
    # `while`, so the walk is a stack drained by the longest loop Starlark
    # allows: one turn per directory.
    pending = [""]
    for _ in range(2147483647):
        if not pending:
            return
        rel = pending.pop()
        directory = root.get_child(rel) if rel else root
        for child in directory.readdir():
            child_rel = rel + "/" + child.basename if rel else child.basename
            here = real_root + "/" + child_rel
            build_file = build_files and rel and child.basename in _BUILD_FILE_NAMES
            if not child.exists:
                rctx.delete(child)
                continue
            real = str(child.realpath)
            if real != here:
                # A symlink: kept only when it resolves inside the root and not
                # to a directory enclosing it.
                inside = real.startswith(real_root + "/")
                if build_file or not inside or (here + "/").startswith(real + "/"):
                    rctx.delete(child)
            elif child.is_dir:
                if not child.get_child(FILES_LOAD).exists:
                    pending.append(child_rel)
            elif build_file:
                rctx.delete(child)
