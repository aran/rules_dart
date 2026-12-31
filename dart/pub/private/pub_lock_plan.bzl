"""Deciding, for a pub extension's locks and declarations, what serves each package.

A build holds one copy of each package, however many locks list it and in
whichever modules, so a pub extension decides each package once, over every
lock: which entry is built, or which target serves it, or why nothing can.
`plan_pub_locks` makes that decision for rules_dart's `pub` and for any other
extension that reads `pubspec.lock` files (rules_flutter's `flutter_pub`), so
the two refuse and choose alike. It is pure, apart from `ctx` finding where a
`path` package's directory is, and returns its messages instead of failing,
so that a unit test reads them and the extension reports every refusal of a
phase in one failure.

What it decides, in order:

1. The root module's lock is the build's for a package it names a copy of
   with no version order (a git commit, a path directory, or an entry the
   caller supplies), as a root `git_override` is over a `bazel_dep`: another
   module's entry for that package, and how that module's tag maps it, do
   not count, unless the root declares the package itself. An entry that
   names no copy (`sdk`, unless the caller supplies it) decides nothing.
2. A package any counting tag maps with `resolve` is that target for the
   whole build; pub.dev's packages rules_dart publishes are its targets
   (`published_here_targets`); and a package the caller supplies itself
   (`supplied`) is the caller's. None of those entries is compared or
   fetched.
3. A `path` package is built from its directory (`build_from_pubspec`) or
   ignored, the same way in every lock, and not also mapped or supplied.
4. The other locks' entries for a package must agree on its source, a git
   package on its commit and a path package on its directory
   (`pub_lock_disagreement_errors`), and a hosted package's version is the
   highest request (`select_pub_version`).
"""

load("//dart/pub:pub_versions.bzl", "pub_version_request", "select_pub_version")
load("//dart/pub/private:pub_archive.bzl", "pub_archive_sha256_error")
load(
    "//dart/pub/private:pub_lock_checks.bzl",
    "PUB_RUNNER",
    "path_packages",
    "pub_lock_disagreement_errors",
    "pub_lock_entry",
    "pub_lock_mapping_error",
    "published_declaration_errors",
    "published_here_targets",
    "resolved_packages",
    "resolved_pubspecs",
    "unbuildable_and_fetched_errors",
)
load("//dart/pub/private:pub_lock_own.bzl", "with_own_packages")

visibility("//dart/...")

def _where_lock(lock):
    label = lock.tag.lock
    where = "the lock `//%s:%s`" % (label.package, label.name)
    if not lock.module.is_root:
        where += " in module `%s`" % lock.module.name
    return where

def _where_module(module):
    return "the root module" if module.is_root else "module `%s`" % module.name

def _where_declaration(module, extension):
    return "`%s.package()` in %s" % (extension, _where_module(module))

def _root_decided(locks, supplied):
    """The packages the root's locks name a copy of with no version order: git, path or supplied.

    An `sdk` entry pub fetches nothing for names no copy, so it decides nothing
    unless the caller supplies it.
    """
    found = {}
    for lock in locks:
        if lock.module.is_root:
            for name, info in lock.packages.items():
                source = info.get("source")
                if source in ("git", "path") or (source != "hosted" and supplied != None and supplied(name, info) != None):
                    found[name] = True
    return found

def _counting(lock, dropped):
    """`lock` without the packages in `dropped`: its entries and its tag's mapping of them."""
    if not dropped:
        return lock
    tag = lock.tag
    return struct(
        module = lock.module,
        tag = struct(
            name = tag.name,
            lock = tag.lock,
            resolve = {n: t for n, t in tag.resolve.items() if n not in dropped},
            build_from_pubspec = [n for n in tag.build_from_pubspec if n not in dropped],
            ignored = {n: r for n, r in tag.ignored.items() if n not in dropped},
        ),
        packages = {n: info for n, info in lock.packages.items() if n not in dropped},
    )

def _plan(errors, warnings = [], **fields):
    result = dict(
        hosted = {},
        git = {},
        built = {},
        ignored = {},
        resolved = {},
        supplied = {},
        served = {},
        unsupplied = {},
        fetched = {},
        declared = [],
        hubs = {},
        not_built = {},
    )
    result.update(fields)
    return struct(errors = errors, warnings = warnings, **result)

def _hub_name_errors(locks, by_name, prefix, extension):
    """Why a `from_lock` tag's hub name would name a repository the extension makes otherwise.

    Bazel would only say a repository is declared twice, naming neither tag.
    """
    errors = []
    seen = {}
    for lock in locks:
        hub = lock.tag.name
        if hub in seen:
            continue
        seen[hub] = True
        call = '`%s.from_lock(name = "%s")` (in %s)' % (extension, hub, _where_module(lock.module))
        if hub == prefix or hub.startswith(prefix + "_") or hub.startswith(prefix + "-"):
            errors.append(
                ("%s names its hub as the extension names the repositories every hub " +
                 "shares (`%s`, `%s_...` and `%s-...`). Give the hub another name.") % (call, prefix, prefix, prefix),
            )
        elif hub in by_name:
            errors.append(
                ("%s names its hub as `%s.package(name = \"%s\")` (in %s) names the package's " +
                 "repository. Give the hub another name; the package is `@%s//:%s` in it too, " +
                 "if its lock lists it.") % (
                    call,
                    extension,
                    hub,
                    ", ".join([_where_module(d.module) for d in by_name[hub]]),
                    hub,
                    hub,
                ),
            )
    return errors

def plan_pub_locks(locks, prefix, declarations = [], supplied = None, check = "warning", extension = "pub", runner = PUB_RUNNER, ctx = None):
    """Decides what serves each package of an extension's locks and declarations.

    Args:
        locks: Every `from_lock` tag of every module, in module order, each a
            `struct(module, tag, packages)`: the module (`is_root`, `name`),
            the tag (`name`, `lock`, `resolve`, `build_from_pubspec`,
            `ignored`, as `from_lock` tags have them), and the lock's packages
            as `parse_pubspec_lock` returns them.
        prefix: How the names of the repositories the extension makes for
            every hub's packages start (`dart_pub`, `flutter_pub`): a hub
            named `<prefix>`, `<prefix>_...` or `<prefix>-...` is refused (an
            extension may name repositories either way, as rules_flutter
            names another SDK's packages `flutter_pub-<sdk>`), as is one
            named like a declaration's repository.
        declarations: Every `package` tag of every module, in module order,
            each a `struct(module, tag)` with the tag's `name`, `version` and
            `sha256`. Empty for an extension without one.
        supplied: For an extension that supplies some packages itself (the
            Flutter SDK's, say): a function of a package's name and lock entry
            to what supplies it, as a noun phrase ("the Flutter SDK"), or None
            for an entry this planning decides. A supplied package is the
            caller's for the whole build, as a `resolve` target is: its other
            entries are not compared or fetched. None supplies nothing.
        check: The root's `check_direct_dependencies`.
        extension: The extension's name as a user writes it (`pub`,
            `flutter_pub`): messages name its tags as `<extension>.from_lock`,
            `<extension>.package` and `<extension>.settings`.
        runner: The target whose `bazel run` runs pub, for the commands the
            messages give.
        ctx: The `module_ctx`, which finds a `path` package's directory.

    Returns:
        A struct; when `errors` is not empty the rest may be partial, and the
        extension fails with them.
        - `errors`, `warnings`: the messages, warnings to print.
        - `hosted`: name -> `struct(version, sha256, url, declared, locks)`,
          the winning request, `declared` when a `<extension>.package()`
          states it, and the labels of the locks at that version.
        - `git`: name -> `struct(entry, locks)`, the `pub_lock_entry` built
          and the labels of the locks listing it.
        - `built`: name -> `struct(entry, locks)`, likewise, for a `path`
          package built from its pubspec.
        - `ignored`: name -> `struct(reason, lock_label)`.
        - `resolved`: name -> `struct(target, lock_label, published)`, a
          package a target serves; `published` when rules_dart publishes it.
        - `supplied`: name -> `struct(by, source, version, lock_label)`, a
          package the caller supplies, as the first counting lock lists it.
        - `served`: the `resolve`d `path` packages whose pubspec planning
          reads (`resolved_pubspecs`).
        - `unsupplied`: name -> `struct(source, lock_label, locks, why)`, a
          package a lock lists that nothing serves: its source and lock as
          the first lock lists it, the labels of every lock listing it so,
          and a phrase saying so for messages.
        - `fetched`: name -> version, for every package with a source
          repository: hosted, git and built.
        - `declared`: the names `<extension>.package()` declares, each of
          which has a repository of its name.
        - `hubs`: hub name -> the sorted names of the packages its locks list
          that something serves.
        - `not_built`: name -> why a package of the locks is not built, for
          `plan_cycles`.
    """
    from_lock = extension + ".from_lock"
    errors = []
    warnings = []

    # The root's lock is the build's for a package it names a copy of with no
    # version order, over another module's declaration of it.
    root_decided = _root_decided(locks, supplied)
    by_name = {}
    for d in declarations:
        by_name.setdefault(d.tag.name, []).append(d)
    declared = {
        name: decls
        for name, decls in by_name.items()
        if name not in root_decided or [d for d in decls if d.module.is_root]
    }

    # A declaration's digest needs nothing else read. A refused one requests
    # nothing.
    pinned = {}
    for name in sorted(declared):
        for d in declared[name]:
            error = pub_archive_sha256_error(d.tag.name, d.tag.version, d.tag.sha256, "%s.package()" % extension)
            if error:
                errors.append(error)
            else:
                pinned.setdefault(name, []).append(d)
    errors.extend(published_declaration_errors(
        {name: [_where_module(d.module) for d in decls] for name, decls in by_name.items()},
        extension = extension,
    ))
    errors.extend(_hub_name_errors(locks, by_name, prefix, extension))

    # A lock does not list the packages it belongs to, and one of its packages
    # can depend on them: those the tag names are planned as its `path` packages.
    if ctx != None:
        own = [with_own_packages(ctx, lock.tag.lock, lock.packages, lock.tag.resolve.keys() + lock.tag.build_from_pubspec) for lock in locks]
        own_errors = [error for o in own for error in o.errors]
        if own_errors:
            return _plan(errors + own_errors, warnings)
        locks = [struct(module = lock.module, tag = lock.tag, packages = o.packages) for lock, o in zip(locks, own)]

    # Until each lock's own mapping is right, what serves its packages is
    # unknown.
    mapping_errors = []
    for lock in locks:
        tag = lock.tag
        error = pub_lock_mapping_error(
            '%s(name = "%s", lock = "%s")' % (from_lock, tag.name, tag.lock),
            tag.lock,
            lock.packages,
            resolve = tag.resolve,
            build_from_pubspec = tag.build_from_pubspec,
            ignored = tag.ignored,
        )
        if error:
            mapping_errors.append(error)
    if mapping_errors:
        return _plan(errors + mapping_errors, warnings)

    # What counts of each lock.
    views = [
        _counting(lock, {
            name: True
            for name in lock.packages
            if not lock.module.is_root and name in root_decided and name not in declared
        })
        for lock in locks
    ]

    mapped = resolved_packages(views, declared, extension = extension)
    errors.extend(mapped.errors)
    resolved = {
        name: struct(target = t.target, lock_label = t.lock_label, published = name not in mapped.targets)
        for name, t in published_here_targets(views, mapped.targets).items()
    }

    by_caller = {}
    if supplied != None:
        for view in views:
            for name, info in view.packages.items():
                if name in resolved or name in by_caller:
                    continue
                by = supplied(name, info)
                if by != None:
                    by_caller[name] = struct(
                        by = by,
                        source = info.get("source", ""),
                        version = info.get("version", ""),
                        lock_label = str(view.tag.lock),
                    )
    for name in sorted(by_caller):
        if name in declared:
            errors.append(
                ("Package \"%s\" is declared with `%s.package()`, and %s supplies it (as %s lists " +
                 "it). Each package is one repository or one target; remove the declaration.") % (
                    name,
                    extension,
                    by_caller[name].by,
                    by_caller[name].lock_label,
                ),
            )

    paths = path_packages(ctx, views, declared, resolved, extension = extension, supplied = by_caller)
    errors.extend(paths.errors)
    served = resolved_pubspecs(views, resolved)

    # Every hosted lock entry of a package is a version request, and every
    # counting entry of it is compared with the others.
    registry = {}
    gits = {}
    lock_entries = {name: list(entries) for name, entries in paths.entries.items()}
    non_hosted = {}
    for view in views:
        # Reported once per lock: a Flutter lock lists many.
        skipped_sdk = []
        for name, info in view.packages.items():
            if name in resolved or name in paths.ignored or name in by_caller:
                continue

            # One built from its pubspec is that directory, so a lock fetching
            # it from elsewhere, or listing it from a source nothing builds,
            # disagrees, and is read only to say so.
            source = info["source"]
            built = name in paths.built
            if built and source == "path":
                continue

            # A declaration supplies a package a lock lists from a source with
            # no version to compare; a hosted entry is one more request.
            if name in declared and source != "hosted":
                continue
            if source not in ("git", "hosted"):
                if source == "sdk":
                    skipped_sdk.append(name)
                non_hosted.setdefault(name, struct(source = source, lock_label = str(view.tag.lock), locks = {})).locks[str(view.tag.lock)] = True
                continue
            read = pub_lock_entry(name, info, view.tag.lock, runner = runner)
            errors.extend(read.errors)
            entry = read.entry
            if not entry:
                continue
            lock_entries.setdefault(name, []).append(entry)
            if built:
                continue
            if source == "git":
                gits.setdefault(name, []).append(entry)
                continue
            registry.setdefault(name, []).append(struct(
                entry = entry,
                request = pub_version_request(
                    version = entry.version,
                    sha256 = entry.sha256,
                    url = entry.url,
                    is_root = view.module.is_root,
                    where = _where_lock(view),
                    upgrade = entry.upgrade,
                    refresh = entry.refresh,
                ),
            ))
        if skipped_sdk:
            warnings.append(
                ("%s(%s): %s lists packages from the Dart/Flutter SDK, which pub " +
                 "does not fetch; no repository is created for them, so `package:` imports " +
                 "of these packages will fail to resolve unless they are provided another " +
                 "way (`resolve`):\n  %s") % (
                    from_lock,
                    view.tag.name,
                    view.tag.lock,
                    ", ".join(sorted(skipped_sdk)),
                ),
            )

    for name in sorted(lock_entries):
        errors.extend(pub_lock_disagreement_errors(name, lock_entries[name]))
    errors.extend(unbuildable_and_fetched_errors(views, non_hosted, lock_entries))

    # One version per hosted package: the highest request, a declaration in
    # any module or a lock entry, wins.
    hosted = {}
    for name in sorted({n: True for n in declared.keys() + registry.keys()}.keys()):
        entries = registry.get(name, [])
        if name in resolved or name in by_caller or (not entries and name not in pinned):
            continue
        decls = pinned.get(name, [])
        requests = [
            pub_version_request(
                version = d.tag.version,
                sha256 = d.tag.sha256,
                url = "https://pub.dev",
                is_root = d.module.is_root,
                where = _where_declaration(d.module, extension),
            )
            for d in decls
        ] + [e.request for e in entries]
        selection = select_pub_version(name, requests, check, settings = extension + ".settings")
        if selection.error:
            errors.append(selection.error)
            continue
        if selection.warning:
            warnings.append(selection.warning)
        winner = selection.request
        hosted[name] = struct(
            version = winner.version,
            sha256 = winner.sha256,
            url = winner.url,
            declared = bool([d for d in decls if d.tag.version == winner.version]),
            locks = sorted({e.entry.lock_label: True for e in entries if e.entry.version == winner.version}.keys()),
        )

    git = {
        name: struct(entry = entries[0], locks = sorted({e.lock_label: True for e in entries}.keys()))
        for name, entries in gits.items()
    }
    built = {
        name: struct(entry = entry, locks = sorted({e.lock_label: True for e in paths.entries[name]}.keys()))
        for name, entry in paths.built.items()
    }
    fetched = {name: pkg.version for name, pkg in hosted.items()}
    fetched.update({name: pkg.entry.version for name, pkg in git.items()})
    fetched.update({name: pkg.entry.version for name, pkg in built.items()})

    def is_served(name):
        return name in fetched or name in resolved or name in paths.ignored or name in by_caller

    unsupplied = {
        name: struct(
            source = e.source,
            lock_label = e.lock_label,
            locks = sorted(e.locks.keys()),
            why = "a `%s` package in %s" % (e.source, e.lock_label),
        )
        for name, e in non_hosted.items()
        if not is_served(name)
    }

    hubs = {}
    for lock in locks:
        hub = hubs.setdefault(lock.tag.name, {})
        for name in lock.packages:
            if is_served(name):
                hub[name] = True

    not_built = {}
    for name, r in resolved.items():
        if r.published:
            not_built[name] = "rules_dart publishes, so %s builds it" % r.target
        else:
            not_built[name] = "`resolve` maps to %s, so a target of yours builds it" % r.target
    for name in paths.ignored:
        not_built[name] = "a lock names in `ignored`"
    for name, s in by_caller.items():
        not_built[name] = "%s supplies" % s.by
    for name, u in unsupplied.items():
        not_built[name] = "nothing supplies: it is %s" % u.why

    return _plan(
        errors,
        warnings,
        hosted = hosted,
        git = git,
        built = built,
        ignored = paths.ignored,
        resolved = resolved,
        supplied = by_caller,
        served = served,
        unsupplied = unsupplied,
        fetched = fetched,
        declared = sorted(by_name.keys()),
        hubs = {name: sorted(packages.keys()) for name, packages in hubs.items()},
        not_built = not_built,
    )
