"""A pub extension's root-only statements: its `settings` tag and ignored hooks."""

visibility("//dart/...")

def root_only_settings(modules, extension = "pub"):
    """The root's `settings` and ignored hooks, refusing either from any other module.

    How the build's version choices are reported is the root's to decide, as
    is whether a hook matters: that depends on the programs the build makes,
    which are the root's. Pure, so a unit test reads the error.

    Hooks are ignored by a `from_lock` tag's `ignore_hooks` and, where the
    extension has a `package` tag, its `ignore_hook`.

    Args:
      modules: The extension's modules (`module_ctx.modules`).
      extension: The extension's name as a user writes it (`pub`,
        `flutter_pub`), for messages.

    Returns:
      `struct(check, ignore_hooks, error)`: the root's level for its raised
      requests, the packages whose hooks the root declared irrelevant, and the
      message refusing the statements, None when there is none.
    """
    check = "warning"
    ignore_hooks = {}
    for mod in modules:
        packages = getattr(mod.tags, "package", [])
        if not mod.is_root:
            if mod.tags.settings:
                return struct(check = check, ignore_hooks = {}, error = (
                    "Module `%s` uses `%s.settings`, which only the root module may use: " +
                    "how the build's version choices are reported is the root's to decide. " +
                    "Remove it from that module."
                ) % (mod.name, extension))
            hooks = [t.name for t in packages if t.ignore_hook]
            where = ["`ignore_hook` from its `%s.package`" % extension] if hooks else []
            locked = [name for lock_tag in mod.tags.from_lock for name in lock_tag.ignore_hooks]
            if locked:
                where.append("`ignore_hooks` from its `%s.from_lock`" % extension)
            if hooks or locked:
                return struct(check = check, ignore_hooks = {}, error = (
                    "Module `%s` ignores the build hooks of %s, which only the root module " +
                    "may do: whether a hook matters depends on the programs the build makes, " +
                    "which are the root's. Remove %s; the root declares the hooks its " +
                    "programs never reach."
                ) % (
                    mod.name,
                    ", ".join(["`%s`" % h for h in sorted(hooks + locked)]),
                    " and ".join(where),
                ))
            continue
        if len(mod.tags.settings) > 1:
            return struct(check = check, ignore_hooks = {}, error = (
                "The root module uses `%s.settings` %d times; state it once."
            ) % (extension, len(mod.tags.settings)))
        for settings in mod.tags.settings:
            check = settings.check_direct_dependencies
        for pkg in packages:
            if pkg.ignore_hook:
                ignore_hooks[pkg.name] = True
        for lock_tag in mod.tags.from_lock:
            for name in lock_tag.ignore_hooks:
                ignore_hooks[name] = True
    return struct(check = check, ignore_hooks = ignore_hooks, error = None)
