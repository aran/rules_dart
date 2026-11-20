"""Checking a pub extension's cycle declarations, before any package is fetched.

For a module extension that fetches pub packages as rules_dart's `pub` does:
it reads every module's `cycle` tags with `module_cycles()` and checks them,
with rules_dart's curated cycles added, with `plan_cycles()`. Each library
repository then plans its package's cycle against the result
(`dependency_cycle()`, `pub_graph.bzl`).

Only an extension loads this file. A repository rule loads `pub_graph.bzl`,
which does not load the curated registry, so editing the registry changes no
repository rule's definition and no fetched repository is stored anew.
"""

load("//dart/ext:registry.bzl", "curated_cycles")
load("//dart/pub:pub_graph.bzl", "cycle_declaration", "cycle_declarations_error")

def module_cycles(module):
    """One module's `cycle` declarations, for `plan_cycles()`.

    Args:
      module: A module of the extension's `module_ctx.modules`, whose
        extension has a `cycle` tag with a `packages` list.

    Returns:
      `struct(where, is_root, groups)`: who declared them, for messages,
      whether it is the root module, and each declaration's sorted packages.
    """
    return struct(
        where = "the root module" if module.is_root else "module `%s`" % module.name,
        is_root = module.is_root,
        groups = [sorted(tag.packages) for tag in module.tags.cycle],
    )

def plan_cycles(modules, built, not_built = {}, declare = "pub.cycle", from_lock = "pub.from_lock"):
    """The cycle declarations every library repository plans against, or what is wrong.

    Like versions, cycles are build-wide, and the root module decides: each of
    its declarations must be exactly a cycle at the versions the build
    fetches, which `dependency_cycle()` checks, and name only packages the
    build builds, which this does. Another module's declarations, and
    rules_dart's curated ones (`curated_cycles()`), apply where they are
    exactly a cycle and are inert where they are not.

    Args:
      modules: Every module's declarations, as `module_cycles()` gives them.
      built: The packages the build builds, each with a library repository:
        only these can be in a cycle it builds.
      not_built: Packages the build knows of but does not build, each with
        why, phrased to follow "which", for the message of a root
        declaration naming one (`plan_pub_locks`'s `not_built`).
      declare: The tag that declares a cycle, as `<extension>.<tag>`.
      from_lock: The tag that fetches a lock, as `<extension>.<tag>`, for
        the message naming a package no lock lists.

    Returns:
      `struct(declared, advisory, error)`: the root module's declarations,
      and every other one whose packages are all built, each a sorted list
      stated once; `error` is the message when a module's declarations are
      malformed or the root's name a package the build does not build, else
      None.
    """
    declared = []
    advisory = {}
    for module in modules:
        error = cycle_declarations_error(module.groups, module.where, declare)
        if error:
            return struct(declared = [], advisory = [], error = error)
        if not module.is_root:
            for group in module.groups:
                advisory[" ".join(group)] = group
            continue
        for group in module.groups:
            problems = []
            for name in group:
                if name in built:
                    continue
                why = not_built.get(name, "no `%s()` lock lists, so the build does not build it" % from_lock)
                problems.append("  - `%s`, which %s" % (name, why))
            if problems:
                return struct(declared = [], advisory = [], error = (
                    "%s, in the root module, names packages this build does not build, so " +
                    "they are in no cycle it builds:\n%s\nRemove each from the declaration, " +
                    "or remove the declaration."
                ) % (cycle_declaration(group, declare), "\n".join(problems)))
            declared.append(group)
    for group in curated_cycles():
        advisory[" ".join(group)] = group
    return struct(
        declared = declared,
        advisory = [
            advisory[key]
            for key in sorted(advisory)
            if all([name in built for name in advisory[key]])
        ],
        error = None,
    )
