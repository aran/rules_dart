"""One repository holding several packages' files, each a files root of its own.

`pub_files_directories` marks `packages/a` and `packages/b` with
`write_pub_files_root(directory = ...)`, as a rule set extracting a monorepo
once does, and `pub_files_linked` links `packages/a` in with `link_pub_files`,
as a source repository does, so a test can check what the link holds.
"""

load("//dart/pub:pub_files_root.bzl", "write_pub_files_root")
load("//dart/pub:pub_lock_package.bzl", "link_pub_files")

def _pub_files_directories_impl(rctx):
    for name in ["a", "b"]:
        rctx.file("packages/{}/pubspec.yaml".format(name), "name: {}\n".format(name))
        rctx.file("packages/{}/lib/{}.dart".format(name, name), "const name = '{}';\n".format(name))

        # A package may ship one; the root's marker writes over it.
        rctx.file("packages/{}/BUILD.bazel".format(name), "fail('shipped')\n")
        write_pub_files_root(rctx, directory = "packages/" + name)
    rctx.file("BUILD.bazel", "")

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
