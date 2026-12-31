"""The packages a lock belongs to, which it never lists.

`pubspec.lock` lists what pub resolved for a package, or for a workspace: not
the package itself, nor the workspace's root and members. A locked package can
still depend on one (`test_core` depends on `args`, whose own tests use
`test_core`), and pub gives it the local copy. `resolve` or
`build_from_pubspec` says what builds that copy, so they may name these besides
the lock's `path` packages.
"""

load("//dart/pub/private:build_content.bzl", "lock_path_in_repo", "normalize_pub_path")
load("//dart/pub/private:pub_path.bzl", "pub_lock_path_directory")
load("//dart/pub/private/pubspec_reader:reader.bzl", "run_pubspec_reader")

visibility("//dart/...")

def _read_pubspec(ctx, directory):
    """The pubspec in `directory`, as `run_pubspec_reader` returns it, or None without one."""
    file = directory.get_child("pubspec.yaml")
    ctx.watch(file)
    if not file.exists or file.is_dir:
        return None
    return run_pubspec_reader(
        # A `module_ctx` has no repository to name in messages.
        struct(os = ctx.os, path = ctx.path, watch = ctx.watch, execute = ctx.execute, original_name = "the pub extension"),
        "pubspec.yaml",
        directory = directory,
    )

def _subdirectories(directory):
    return sorted([c.basename for c in directory.readdir() if c.is_dir]) if directory.is_dir else []

def _matches(name, pattern):
    """Whether `name` matches `pattern`, whose only special character is `*`."""
    first, star, rest = pattern.partition("*")
    if not star:
        return name == pattern
    if not name.startswith(first) or name.startswith("."):
        return False
    name = name[len(first):]
    parts = rest.split("*")
    for part in parts[:-1]:
        at = name.find(part)
        if at < 0:
            return False
        name = name[at + len(part):]
    return name.endswith(parts[-1])

def _join(directory, name):
    return name if directory == "." else directory + "/" + name

def _member_directories(entry, base, subdirectories):
    """The directories an entry of the `workspace:` list in `base` names, or None for a glob not read here."""
    directories = [base]
    for segment in normalize_pub_path(entry).split("/"):
        if not segment:
            continue
        if "**" in segment or [c for c in "?[{\\".elems() if c in segment]:
            return None
        if "*" in segment:
            directories = [_join(d, name) for d in directories for name in subdirectories(d) if _matches(name, segment)]
        else:
            directories = [_join(d, segment) for d in directories]
    return directories

def with_own_packages(ctx, lock, packages, names, read = _read_pubspec, directory_of = pub_lock_path_directory, subdirectories_of = _subdirectories):
    """`packages` with those of `names` that the lock belongs to.

    Each is given the entry a `path` package of its directory has, as it is
    one in all but the lock. They are the package whose `pubspec.yaml` is
    beside the lock and the members of its workspace, which its pubspec's
    `workspace` lists, and a member's own. A name that is neither is left out,
    for `pub_lock_mapping_error` to refuse.

    No pubspec is read unless the lock leaves out one of `names`.

    Args:
        ctx: The `module_ctx`.
        lock: The lock's `Label`.
        packages: The lock's packages, as `parse_pubspec_lock` gives them.
        names: The packages the tag says how to build.
        read: Reads the pubspec in a directory, given `ctx` and its `path`.
        directory_of: Finds a directory by its path from the lock's, as
            `pub_lock_path_directory` does.
        subdirectories_of: The names of the directories in a `path`.

    Returns:
        `struct(packages, errors)`: the packages, and the messages for what
        kept a name from being looked for: a pubspec pub would refuse or this
        host cannot read, or a glob of members that is not read here.
    """
    missing = {name: True for name in names if name not in packages}
    own = {}
    errors = []
    pending = ["."] if missing else []
    seen = {}

    # Starlark has no `while`; a workspace has fewer members than this.
    for _ in range(100000):
        if not pending or not missing:
            break
        path = pending.pop(0)
        if path in seen:
            continue
        seen[path] = True
        result = read(ctx, directory_of(ctx, lock, path))
        if not result:
            continue
        where = lock_path_in_repo(lock, _join(path, "pubspec.yaml"))
        if result.error:
            errors.append("Reading `%s`, to find %s among the packages %s belongs to:\n%s" % (
                where,
                ", ".join(["`%s`" % n for n in missing]),
                lock,
                result.error,
            ))
            continue
        pubspec = result.pubspec
        if missing.pop(pubspec.name, None):
            own[pubspec.name] = {
                "source": "path",
                # What pub gives a package stating none.
                "version": str(pubspec.fields.get("version") or "0.0.0"),
                "description": {"path": path, "relative": "True"},
            }
        for entry in pubspec.fields.get("workspace") or []:
            members = _member_directories(entry, path, lambda d: subdirectories_of(directory_of(ctx, lock, d)))
            if members == None:
                errors.append("`%s` lists its workspace's members with the glob `%s`; to find %s there, rules_dart reads only `*` within a directory's name. List the member by its path too." % (
                    where,
                    entry,
                    ", ".join(["`%s`" % n for n in missing]),
                ))
                continue
            pending.extend(members)

    # What could not be read matters only to a name not found elsewhere.
    return struct(packages = packages | own, errors = errors if missing else [])
