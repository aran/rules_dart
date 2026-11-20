"""The rules every toolchain extension's SDK tags follow, for rules_dart's `dart` and any other.

An extension that offers releases by version (`dart.toolchain`) can offer other
SDKs too, each declared by a tag of the root module: a release it does not pin,
a fork's build, a local checkout. `use_sdk` chooses which one the build uses.
`custom_sdks` applies the rules those tags follow, the same in every extension:

- Only the root module declares or chooses an SDK: a library must not decide
  the SDK of the programs that use it.
- An SDK's name is a letter followed by letters, digits and underscores
  (`sdk_name_error`), since it becomes part of repository and target names. It
  is not the default release's, and no two SDKs share one.
- The root module chooses at most one SDK, and one that is declared.

What each tag's attributes must be is the extension's own, passed as `checks`.
"""

_NAME_CHARACTERS = "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789_"

def sdk_name_error(name, declared):
    """Why `name` cannot name an SDK, if it cannot.

    The name becomes part of the names of repositories and of targets, which
    an SDK name of other characters could make collide or fail to parse.

    Args:
        name: The name.
        declared: The tag declaring it, for the message.

    Returns:
        A message for the user, or None.
    """
    if not name or name[0].isdigit() or name[0] == "_" or [c for c in name.elems() if c not in _NAME_CHARACTERS]:
        return "{}: an SDK's name is a letter followed by letters, digits and underscores.".format(declared)
    return None

def _error(message):
    return struct(sdks = {}, use = None, error = message)

def custom_sdks(modules, extension, sdk, checks, release_tag, release_names, default_name):
    """The SDKs the root module declares and chooses, or why the tags cannot stand.

    Args:
        modules: The modules, as `module_ctx.modules` gives them: each with
            `name`, `is_root` and a `tags` list for `use_sdk` and for each key
            of `checks`.
        extension: The extension's name, as `MODULE.bazel` calls it
            (`dart`), for the messages.
        sdk: What an SDK is called in the messages (`Dart SDK`).
        checks: Each tag declaring an SDK, by its name, with the function
            checking its attributes: given the tag and how it was declared
            (`dart.release(name = "x")`), it returns why the tag cannot stand,
            or None. The tags are read in this order.
        release_tag: The tag requesting a release by version (`toolchain`),
            for the messages.
        release_names: The names the extension's version requests
            (`release_tag`) declare, in any module.
        default_name: The name of the release every module may request.

    Returns:
        A struct: `sdks`, each name's `struct(kind, tag)`, `kind` being the
        tag's name in `checks`; `use`, the name `use_sdk` gives, or None; and
        `error`, None or why the tags cannot stand.
    """
    sdks = {}
    for mod in modules:
        for kind, check in checks.items():
            for tag in getattr(mod.tags, kind):
                declared = '{}.{}(name = "{}")'.format(extension, kind, tag.name)
                if not mod.is_root:
                    return _error((
                        "{} in module {} declares a {}. Only the root module may: " +
                        "a library must not decide the SDK of the programs that use it."
                    ).format(declared, mod.name, sdk))
                if tag.name == default_name:
                    return _error((
                        "{} takes the name of the release every module may request a version of. " +
                        "Give it another name; to build with it, add {}.use_sdk(name = ...)."
                    ).format(declared, extension))
                error = sdk_name_error(tag.name, declared)
                if error:
                    return _error(error)
                if tag.name in sdks:
                    return _error('"{}" is declared twice: by {}.{}() and by {}.{}().'.format(
                        tag.name,
                        extension,
                        sdks[tag.name].kind,
                        extension,
                        kind,
                    ))
                if tag.name in release_names:
                    return _error((
                        '"{0}" is declared by both {1} and {2}.{3}(name = "{0}"). ' +
                        "An SDK is one or the other: give one of them another name."
                    ).format(tag.name, declared, extension, release_tag))
                error = check(tag, declared)
                if error:
                    return _error(error)
                sdks[tag.name] = struct(kind = kind, tag = tag)

    use = None
    for mod in modules:
        for tag in mod.tags.use_sdk:
            chosen = '{}.use_sdk(name = "{}")'.format(extension, tag.name)
            if not mod.is_root:
                return _error((
                    "{} in module {} chooses the {}. Only the root module may: " +
                    "a library must not decide the SDK of the programs that use it."
                ).format(chosen, mod.name, sdk))
            if use != None:
                return _error('The root module chooses two {}s: {}.use_sdk(name = "{}") and {}. Keep one.'.format(
                    sdk,
                    extension,
                    use,
                    chosen,
                ))
            use = tag.name
    declared_names = sorted(list(release_names) + sdks.keys())
    if use != None and use not in declared_names:
        return _error("{} names no declared {}. The declared SDKs are: {}.".format(
            '{}.use_sdk(name = "{}")'.format(extension, use),
            sdk,
            ", ".join(declared_names),
        ))
    return struct(sdks = sdks, use = use, error = None)
