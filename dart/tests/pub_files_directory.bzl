"""One repository holding several packages' files, each a files root of its own.

`pub_files_directories` marks `packages/a` and `packages/b` with
`write_pub_files_root(directory = ...)`, as a rule set extracting a monorepo
once does, and `pub_files_linked` links `packages/a` in with `link_pub_files`,
as a source repository does, so a test can check what the link holds.

`pub_files_fetched_fixture` is a hosted package's files repository, which
`pub_lock_package` builds a member over, and `pub_member_links` lists the
entries of that member that are links, which there must be none of.
"""

load("//dart/pub:pub_files_root.bzl", "write_pub_files_root")
load("//dart/pub:pub_lock_package.bzl", "link_pub_files")
load(":recorded_values.bzl", "recorded_values_build_content")

def _pub_files_directories_impl(rctx):
    for name in ["a", "b"]:
        rctx.file("packages/{}/pubspec.yaml".format(name), "name: {}\n".format(name))
        rctx.file("packages/{}/lib/{}.dart".format(name, name), "const name = '{}';\n".format(name))

        # A package may ship one; the root's marker writes over it.
        rctx.file("packages/{}/BUILD.bazel".format(name), "fail('shipped')\n")

    # One shipped below the root is deleted, so its directory stays in the
    # root's package, and a file outside `lib/` is exported.
    rctx.file("packages/b/lib/src/BUILD", "fail('shipped')\n")
    rctx.file("packages/b/lib/src/c.dart", "const c = 'c';\n")
    rctx.file("packages/b/android/build.gradle", "\n")

    # Links that go, never followed: out of the root, to a BUILD file that
    # must stay, and back to an ancestor, which every glob over it fails on.
    rctx.file("outside/lib/BUILD.bazel", "")
    rctx.symlink("outside", "packages/b/escape")
    rctx.symlink("packages/b", "packages/b/loop")

    for name in ["a", "b"]:
        write_pub_files_root(rctx, {
            "source": "hosted",
            "package_name": name,
            "version": "1.0.0",
            "sha256": "0" * 64,
            "base_url": "https://pub.dev",
        }, directory = "packages/" + name)
    rctx.file("BUILD.bazel", recorded_values_build_content(
        links_kept = [n for n in ["escape", "loop"] if n in [c.basename for c in rctx.path("packages/b").readdir()]],
        outside_lib = [c.basename for c in rctx.path("outside/lib").readdir()],
    ))

pub_files_directories = repository_rule(
    implementation = _pub_files_directories_impl,
    doc = "Two packages' files, each in a directory marked as a files root.",
)

def _pub_files_linked_impl(rctx):
    prelude = link_pub_files(rctx, rctx.attr.files)
    rctx.file("BUILD.bazel", prelude + """
filegroup(
    name = "files",
    srcs = glob(["**"], exclude = ["BUILD.bazel", "REPO.bazel"]),
    visibility = ["//visibility:public"],
)
""")

pub_files_linked = repository_rule(
    implementation = _pub_files_linked_impl,
    attrs = {"files": attr.label()},
    doc = "A source repository linking in one files root of `pub_files_directories`.",
)

def _pub_files_fetched_fixture_impl(rctx):
    rctx.file("pubspec.yaml", "name: fixture\nversion: 1.0.0\nenvironment:\n  sdk: ^3.4.0\n")
    rctx.file("lib/fixture.dart", "const name = 'fixture';\n")
    rctx.file("lib/src/data.txt", "data\n")
    rctx.file("LICENSE", "license\n")
    rctx.file("hook/link.dart", "void main() {}\n")
    write_pub_files_root(rctx, {
        "source": "hosted",
        "package_name": "fixture",
        "version": "1.0.0",
        "sha256": "0" * 64,
        "base_url": "https://pub.dev",
    })
    return rctx.repo_metadata(reproducible = True)

pub_files_fetched_fixture = repository_rule(
    implementation = _pub_files_fetched_fixture_impl,
    doc = "The files of a hosted package, as `pub_archive_files` would leave them.",
)

def _pub_member_links_impl(rctx):
    root = rctx.path(rctx.attr.member).dirname
    real = root.realpath

    # The repository's own directory may be a link into the contents cache, so
    # an entry is a link when it does not resolve to a name under that.
    links = [child.basename for child in root.readdir() if str(child.realpath) != str(real.get_child(child.basename))]
    rctx.file("BUILD.bazel", recorded_values_build_content(links = links))

pub_member_links = repository_rule(
    implementation = _pub_member_links_impl,
    attrs = {"member": attr.label(doc = "A file at the root of the source repository.")},
    doc = "Names the entries at a source repository's root that are links.",
)
