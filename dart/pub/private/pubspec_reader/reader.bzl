"""The pubspec reader: Dart's own `package:yaml`, compiled once per host.

pub reads a pubspec with `package:yaml`. So does rules_dart: a small Dart
program (`pubspec_reader.dart`) loads the file, applies pub's checks to the
fields rules_dart reads, and prints the result as JSON, which a repository rule
decodes. Its packages are pinned here by version and sha256, outside pub
resolution, and joined by a hand-written package config; `pub get` never runs.

`pubspec_reader-<platform>` compiles the program on a host of that platform
only, and on any other holds a target saying so. Which of the two it is depends
on the machine fetching it, and Bazel knows a repository by its rule and
attributes alone. So the rule is `configure`: `bazel vendor` leaves it out, and
each machine makes its own from the vendored SDK and packages. And only the
binary is marked reproducible: its platform is in its name, so the repository
contents cache can share it between machines of that platform, and can never
hand another machine the target standing in for it. Pubspecs are read while
repositories are fetched, before any build has chosen an SDK, so the compiler is
the one the project builds with by default, the SDK `dart.use_sdk` names, when
that SDK is usable here; otherwise the `dart` release, saying why first. Which
SDK a flag chooses for one build cannot matter: fetching does not know it, and
any SDK's reader reads a pubspec alike. A repository rule reaches the host's through
`run_pubspec_reader`, which also
watches the program's source: the tool's output is not part of a repository's
cache key, so without the watch a reader change would leave every package read
by the old one.
"""

load("//dart/private:platforms.bzl", "PLATFORMS", "host_platform", "unsupported_host_message")
load("//dart/pub/private:pub_archive.bzl", "fetch_pub_archive")

visibility("//dart/...")

# `yaml` and its dependencies, pinned outside pub resolution:
# name -> (version, archive sha256, languageVersion from its `environment.sdk`).
READER_PACKAGES = {
    "collection": ("1.19.1", "2f5709ae4d3d59dd8f7cd309b4e023046b57d8a6c82130785d2b0e5868084e76", "3.4"),
    "path": ("1.9.1", "75cca69d1490965be98c73ceaea117e8a04dd21217b37b292c9ddbec0d955bc5", "3.4"),
    "pub_semver": ("2.2.1", "261236774e8b1d69cfc6b9eabbc96c40f25e7a2d6b171f3385d4f65d5734fb24", "3.4"),
    "source_span": ("1.10.2", "56a02f1f4cd1a2d96303c0144c93bd6d909eea6bee6bf5a0e0b685edbd4c47ab", "3.1"),
    "string_scanner": ("1.4.1", "921cd31725b72fe181906c6a94d987c78e3b98c2e205b397ea399d4054872b43", "3.1"),
    "term_glyph": ("1.2.2", "7f554798625ea768a7518313e58f83891c7f5024f88e46e7182a4558850a4b8e", "3.1"),
    "yaml": ("3.1.4", "f67cdd8e07d3c6329146aaef1ba043542b3134c12489f553ca9a7435d1068aea", "3.4"),
}

_SOURCE = Label("//dart/pub/private/pubspec_reader:pubspec_reader.dart")

def _executable(platform):
    return "pubspec_reader.exe" if platform.startswith("windows") else "pubspec_reader"

def reader_package_repo(name):
    return "pubspec_reader_pkg_" + name

def reader_tool_repo(platform):
    """The name of the reader's repository for a host.

    An SDK's repositories are named `<sdk>_<platform>`, and an SDK's name has no
    `-`, so no SDK, whatever it is called, can be given this name.

    Args:
        platform: A `PLATFORMS` key.

    Returns:
        The name.
    """
    return "pubspec_reader-" + platform

# The host's reader, by platform. Labels are resolved here, in rules_dart, so a
# repository rule of any module reaches them.
_TOOLS = {
    platform: Label("@{repo}//:{exe}".format(repo = reader_tool_repo(platform), exe = _executable(platform)))
    for platform in PLATFORMS
}

# The ASCII characters a URI path cannot hold as they are, and their escapes.
# Other bytes (a non-ASCII path's UTF-8) pass through: the URI reader encodes them.
_URI_ESCAPES = {
    " ": "%20",
    "!": "%21",
    "\"": "%22",
    "#": "%23",
    "$": "%24",
    "%": "%25",
    "&": "%26",
    "'": "%27",
    "(": "%28",
    ")": "%29",
    "*": "%2A",
    "+": "%2B",
    ",": "%2C",
    ";": "%3B",
    "<": "%3C",
    "=": "%3D",
    ">": "%3E",
    "?": "%3F",
    "@": "%40",
    "[": "%5B",
    "\\": "%5C",
    "]": "%5D",
    "^": "%5E",
    "`": "%60",
    "{": "%7B",
    "|": "%7C",
    "}": "%7D",
}

def file_uri(path):
    """The `file:` URI of an absolute path, on any host.

    `C:\\a b\\c` is `file:///C:/a%20b/c` and `/a/b` is `file:///a/b`: the
    authority is always empty, and every ASCII character a URI path cannot
    hold is percent-encoded.

    Args:
        path: An absolute path, as `str(repository_ctx.path(...))` gives it.

    Returns:
        The URI, as a string.
    """
    path = path.replace("\\", "/")
    if not path.startswith("/"):
        path = "/" + path
    return "file://" + "".join([_URI_ESCAPES.get(ch, ch) for ch in path.elems()])

def _reader_package_impl(rctx):
    extracted = fetch_pub_archive(rctx, rctx.attr.package_name, rctx.attr.version, rctx.attr.sha256)
    rctx.file("BUILD.bazel", "")
    return rctx.repo_metadata(reproducible = extracted)

pubspec_reader_package = repository_rule(
    implementation = _reader_package_impl,
    attrs = {
        "package_name": attr.string(mandatory = True),
        "version": attr.string(mandatory = True),
        "sha256": attr.string(mandatory = True),
    },
    doc = "One of the pubspec reader's pinned packages.",
)

def compile_reader(rctx, exe, notify):
    """Compiles the reader, with the project's SDK if it can.

    An SDK this host cannot use fails only the builds using it, so it does not
    stop a pubspec being read for a build using another. The `dart` release
    stands in, and `notify` says why before anything asks for it: a label names
    a repository without fetching it, so the release is downloaded only here,
    and if that fails, as it does offline, the failure names the release alone.

    Args:
        rctx: The context, whose `pubspec_reader.dart` and
            `package_config.json` are written.
        exe: The file to write.
        notify: Called with the reason the release is used, if it is in place
            of an SDK `dart.use_sdk` names.

    Returns:
        `struct(error, with_project_sdk)`: `error` is None or what went wrong.
    """
    attr = rctx.attr
    environment = {"DASH__SUPPRESS_ANALYTICS": "true"}
    if not rctx.os.name.lower().startswith("windows"):
        # `dart compile exe` runs `chmod` from PATH, which the PATH Bazel was
        # started with may not have.
        environment["PATH"] = ":".join([p for p in [rctx.os.environ.get("PATH"), "/usr/bin:/bin"] if p])

    def compile_with(dart):
        return rctx.execute(
            [dart, "compile", "exe", "--packages=package_config.json", "-o", exe, "pubspec_reader.dart"],
            environment = environment,
            timeout = 600,
        )

    problem = None
    if attr.project_dart:
        project = rctx.path(attr.project_dart)
        if project.exists:
            result = compile_with(project)
            if result.return_code == 0:
                return struct(error = None, with_project_sdk = True)
            problem = "compiling with it failed:\n" + result.stdout + result.stderr
        else:
            problem = "it has no `dart` here; a build using it says why."
    elif attr.project_sdk:
        problem = "it has no build for this machine."
    if problem:
        notify(
            'rules_dart compiles its pubspec reader with Dart SDK "{sdk}", which dart.use_sdk names, but {problem}\n'.format(
                sdk = attr.project_sdk,
                problem = problem,
            ) + "It uses the `dart` release instead, downloading it if it is not here yet.",
        )
    result = compile_with(rctx.path(attr.dart))
    if result.return_code == 0:
        return struct(error = None, with_project_sdk = False)
    error = "Compiling rules_dart's pubspec reader failed:\n" + result.stdout + result.stderr
    if problem:
        error += '\nDart SDK "{}" was tried first: {}'.format(attr.project_sdk, problem)
    return struct(error = error, with_project_sdk = False)

def pubspec_reader_tool_impl(rctx):
    """Implementation of `pubspec_reader_tool`, exposed so a test can run it.

    Args:
        rctx: The `repository_ctx`.

    Returns:
        Metadata saying whether the repository may be shared between machines.
    """
    platform = rctx.attr.platform
    host = host_platform(rctx.os)
    if host != platform:
        # Another host's, or this host has none: nothing here runs it, and
        # `bazel fetch --all` and `bazel vendor` must still be able to fetch it.
        message = unsupported_host_message(rctx.os) if not host else (
            "@{repo} is the pubspec reader for {platform} hosts, and this host is {host}. " +
            "rules_dart reads pubspecs with @{host_repo}."
        ).format(
            repo = rctx.original_name,
            platform = platform,
            host = host,
            host_repo = reader_tool_repo(host),
        )
        rctx.file("BUILD.bazel", """\
load("@rules_dart//dart/private:sdk_error.bzl", "dart_sdk_error")

dart_sdk_error(
    name = "{exe}",
    message = {message},
    visibility = ["//visibility:public"],
)
""".format(exe = _executable(platform), message = json.encode(message)))

        # True of this machine only: the real reader has this rule and these
        # attributes too.
        return rctx.repo_metadata(reproducible = False)
    packages = []
    for label, name in rctx.attr.packages.items():
        packages.append({
            "name": name,
            "rootUri": file_uri(str(rctx.path(label).dirname.realpath)),
            "packageUri": "lib/",
            "languageVersion": READER_PACKAGES[name][2],
        })
    rctx.file("package_config.json", json.encode_indent({
        "configVersion": 2,
        "packages": sorted(packages, key = lambda p: p["name"]),
    }) + "\n")
    rctx.file("pubspec_reader.dart", rctx.read(rctx.attr.src))
    exe = _executable(platform)

    compiled = compile_reader(rctx, exe, print)
    if compiled.error:
        fail(compiled.error)
    rctx.file("BUILD.bazel", 'exports_files(["{}"])\n'.format(exe))

    # It names this output base, and the binary no longer needs it.
    rctx.delete("package_config.json")

    # The project's SDK may be this machine's own build.
    return rctx.repo_metadata(reproducible = not rctx.attr.project_sdk)

pubspec_reader_tool = repository_rule(
    implementation = pubspec_reader_tool_impl,
    configure = True,
    attrs = {
        "platform": attr.string(
            doc = "The host platform this reader is built for and on.",
            mandatory = True,
            values = PLATFORMS.keys(),
        ),
        "dart": attr.label(
            doc = "The `dart` of that platform's `dart` release.",
            mandatory = True,
            allow_single_file = True,
        ),
        "project_dart": attr.label(
            doc = "The `dart` of the SDK `dart.use_sdk` names, on that platform, if it names one with a repository there. Preferred, so that a project need not fetch the `dart` release.",
            allow_single_file = True,
        ),
        "project_sdk": attr.string(doc = "The name of the SDK `dart.use_sdk` names, if it is not `dart`."),
        "packages": attr.label_keyed_string_dict(
            doc = "Each pinned package's pubspec.yaml, keyed to the package name.",
            allow_files = True,
        ),
        "src": attr.label(mandatory = True, allow_single_file = True),
    },
    doc = "Compiles the pubspec reader for one host platform.",
)

def pubspec_reader_repositories(release_dart, project_dart, project_sdk):
    """Declares the reader's pinned packages and a reader per host platform.

    The `dart` extension calls this, as only it knows the SDKs. Only the host's
    reader, the SDK compiling it and the packages are ever fetched.

    Args:
        release_dart: The label of the `dart` release's `dart`, by platform.
        project_dart: The label of the `dart` of the SDK `dart.use_sdk` names,
            by platform, for those it has one on.
        project_sdk: That SDK's name, or "" when it is the `dart` release.
    """
    for name, (version, sha256, _) in READER_PACKAGES.items():
        pubspec_reader_package(
            name = reader_package_repo(name),
            package_name = name,
            version = version,
            sha256 = sha256,
        )
    for platform in PLATFORMS:
        pubspec_reader_tool(
            name = reader_tool_repo(platform),
            platform = platform,
            dart = release_dart[platform],
            project_dart = project_dart.get(platform),
            project_sdk = project_sdk,
            packages = {
                "@{}//:pubspec.yaml".format(reader_package_repo(name)): name
                for name in READER_PACKAGES
            },
            src = str(_SOURCE),
        )

def run_pubspec_reader(rctx, pubspec, expected_name = None, locked_versions = None, directory = None):
    """Reads a pubspec with the host's reader, without failing on what it refuses.

    Args:
        rctx: The `repository_ctx`.
        pubspec: The pubspec's path, relative to the repository, as messages
            name it.
        expected_name: The name the package was fetched as, which its `name`
            field must match; None not to check.
        locked_versions: The version to compare each dependency's constraint
            with, by package; None or a package left out to compare none.
        directory: The `path` `pubspec` is relative to, when it is in another
            repository; None for the repository's own root.

    Returns:
        `struct(error, refused, pubspec)`. `error` is what stops the pubspec
        being read, or None and `pubspec` is `struct(name, dependencies,
        sdk_constraint, language_version, flutter_constraint, flutter_minimum,
        constraints, unsatisfied, fields)`. `refused` says
        whether `error` is pub's message for the pubspec, not that this host has
        no Dart SDK to read it with, which fails no fetch either.
    """
    rctx.watch(_SOURCE)
    host = host_platform(rctx.os)
    if not host:
        return struct(error = unsupported_host_message(rctx.os), refused = False, pubspec = None)
    tool = rctx.path(_TOOLS[host])
    args = [tool, pubspec]
    if expected_name != None:
        args.append(expected_name)
    if locked_versions:
        args.append("--locked=" + json.encode(locked_versions))
    if directory:
        result = rctx.execute(args, working_directory = str(directory))
    else:
        result = rctx.execute(args)
    out = result.stdout.strip()
    if result.return_code != 0 or not out.startswith("{"):
        fail("rules_dart's pubspec reader crashed on {} in @{}:\n{}{}".format(pubspec, rctx.original_name, result.stdout, result.stderr))
    decoded = json.decode(out)
    if "error" in decoded:
        return struct(error = decoded["error"], refused = True, pubspec = None)
    ok = decoded["ok"]
    return struct(error = None, refused = False, pubspec = struct(
        name = ok["name"],
        dependencies = ok["dependencies"],
        sdk_constraint = ok["sdk"] or "",
        language_version = ok["language_version"],
        flutter_constraint = ok["flutter"] or "",
        flutter_minimum = ok["flutter_minimum"] or "",
        constraints = ok["constraints"],
        unsatisfied = ok["unsatisfied"],
        fields = ok["fields"],
    ))
