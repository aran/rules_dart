"""Which SDKs the root module declares besides `dart.toolchain`'s, and which the build uses."""

load("//dart:custom_sdks.bzl", _custom_sdks = "custom_sdks")
load("//dart:digest.bzl", "digest_problem")
load(":toolchain_selection.bzl", "is_published_version")
load(":toolchains_repo.bzl", "PLATFORMS", "cross_tool_basenames")

visibility("//dart/...")

def _unknown_keys(keys, known):
    return sorted([k for k in keys if k not in known])

def _check_platforms(declared, attribute, keys):
    unknown = _unknown_keys(keys, PLATFORMS)
    if unknown:
        return "{} gives `{}` for {}, which are no Dart SDK hosts. The hosts are: {}.".format(
            declared,
            attribute,
            ", ".join(unknown),
            ", ".join(sorted(PLATFORMS.keys())),
        )
    return None

def _check_file(declared, attribute, label, basename, what):
    if label.name.rpartition("/")[2] != basename:
        return "{} gives `{}` as {}, but it must name the `{}` file at the root of {}.".format(
            declared,
            attribute,
            label,
            basename,
            what,
        )
    return None

def _check_cross_tools(declared, attribute, keys):
    unknown = _unknown_keys(keys, cross_tool_basenames())
    if unknown:
        return "{} gives `{}` for {}, which no cross-compilation uses. The files are named as in the Dart archive, such as `gen_snapshot_macos_arm64_linux_x64` and `dartaotruntime_linux_x64`.".format(
            declared,
            attribute,
            ", ".join(unknown),
        )
    return None

def _check_digests(declared, attribute, digests, leave_out):
    for key in sorted(digests.keys()):
        problem = digest_problem(digests[key])
        if problem:
            return ("{} gives `{}[\"{}\"] = {}`, which is no SHA-256: it {}. Give the 64 " +
                    "lowercase hex digits the Dart archive publishes beside the file, as " +
                    "`<file>.sha256sum`, or leave {} out.").format(
                declared,
                attribute,
                key,
                repr(digests[key]),
                problem,
                leave_out.format(key),
            )
    return None

def _check_release(tag, declared):
    if not is_published_version(tag.dart_version):
        return ("{} gives `dart_version` {}, which no published Dart SDK has. Name it in full: " +
                "3.14.1, 3.15.0-1.2.beta, 3.15.0-148.0.dev or 3.15.0-edge.<commit>.").format(
            declared,
            tag.dart_version,
        )
    error = _check_platforms(declared, "sdk_sha256", tag.sdk_sha256.keys())
    if error:
        return error
    error = _check_digests(declared, "sdk_sha256", tag.sdk_sha256, "the host {}")
    if error:
        return error
    error = _check_cross_tools(declared, "cross_tools_sha256", tag.cross_tools_sha256.keys())
    if error:
        return error
    error = _check_digests(declared, "cross_tools_sha256", tag.cross_tools_sha256, "`{}`")
    if error:
        return error

    # Left empty, `source_sha256` is not given: what is built from the source
    # then fails, saying what to add.
    problem = digest_problem(tag.source_sha256) if tag.source_sha256 else None
    if problem:
        return ("{} gives `source_sha256 = {}`, which is no SHA-256: it {}. Give the 64 " +
                "lowercase hex digits of the SHA-256 of the release tag's source archive on GitHub.").format(
            declared,
            repr(tag.source_sha256),
            problem,
        )
    return None

def _check_custom_sdk(tag, declared):
    error = _check_platforms(declared, "sdk", tag.sdk.keys())
    if error:
        return error
    for platform in sorted(tag.sdk.keys()):
        error = _check_file(declared, "sdk", tag.sdk[platform], "version", "a Dart SDK")
        if error:
            return error
    if tag.source:
        error = _check_file(declared, "source", tag.source, "DEPS", "the SDK's source")
        if error:
            return error
    return _check_cross_tools(declared, "cross_tools", tag.cross_tools.keys())

def _check_checkout(tag, declared):
    if tag.checkout:
        error = _check_file(declared, "checkout", tag.checkout, "DEPS", "a dart-lang/sdk checkout")
        if error:
            return error
    return _check_cross_tools(declared, "cross_tools", tag.cross_tools.keys())

_CHECKS = {
    "release": _check_release,
    "custom_sdk": _check_custom_sdk,
    "checkout": _check_checkout,
}

def custom_sdks(modules, release_names, default_name):
    """The SDKs the root module declares and chooses, or why the tags cannot stand.

    Args:
        modules: The modules, as `module_ctx.modules` gives them.
        release_names: The names a `dart.toolchain` declares, in any module.
        default_name: The name of the release every module may request.

    Returns:
        What `@rules_dart//dart:custom_sdks.bzl`'s `custom_sdks` returns, each
        SDK's `kind` being `release`, `custom_sdk` or `checkout`.
    """
    return _custom_sdks(modules, "dart", "Dart SDK", _CHECKS, "toolchain", release_names, default_name)
