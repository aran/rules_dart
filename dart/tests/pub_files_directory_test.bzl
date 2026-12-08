"""A files root in a directory links in its own package's files, and only those.

A hosted package's source repository names its files by label in the files
repository and links none of them, so a cache can hand it to another output base.
"""

load("@bazel_skylib//lib:unittest.bzl", "analysistest", "asserts", "unittest")
load("@pub_files_directories//:survivors.bzl", "LINKS_KEPT", "OUTSIDE_BUILD_FILE")
load("@pub_fixture_member_links//:links.bzl", "LINKS")
load("//dart/pub:pub_library.bzl", "DartPackageMemberInfo")

_FILES = Label("@pub_fixture_files//:BUILD.bazel")
_DIRECTORIES = Label("@pub_files_directories//:BUILD.bazel")

def _linked_files_test_impl(ctx):
    env = analysistest.begin(ctx)
    files = analysistest.target_under_test(env)[DefaultInfo].files.to_list()
    asserts.equals(
        env,
        ["lib/a.dart", "pubspec.yaml"],
        sorted([f.short_path.split("/", 2)[2] for f in files]),
    )
    return analysistest.end(env)

_linked_files_test = analysistest.make(_linked_files_test_impl)

def _member_by_label_test_impl(ctx):
    env = analysistest.begin(ctx)
    member = analysistest.target_under_test(env)[DartPackageMemberInfo]

    # Rooted in the files repository, not in the member's own.
    root = member.package.package_root
    asserts.equals(env, "../" + _FILES.repo_name, root)
    asserts.equals(env, [root + "/lib/fixture.dart"], [f.short_path for f in member.srcs])
    asserts.equals(env, [root + "/lib/src/data.txt"], [f.short_path for f in member.resources])
    asserts.equals(env, root + "/LICENSE", member.package.license_file.short_path)
    asserts.equals(env, root + "/hook/link.dart", member.package.link_hook.short_path)
    return analysistest.end(env)

_member_by_label_test = analysistest.make(_member_by_label_test_impl)

def _member_in_directory_test_impl(ctx):
    env = analysistest.begin(ctx)
    member = analysistest.target_under_test(env)[DartPackageMemberInfo]

    # The root is the files root's directory, not its repository's root.
    root = member.package.package_root
    asserts.equals(env, "../" + _DIRECTORIES.repo_name + "/packages/b", root)

    # `lib/src` ships a BUILD file, which would cut it out of the package.
    asserts.equals(env, [root + "/lib/b.dart", root + "/lib/src/c.dart"], sorted([f.short_path for f in member.srcs]))
    return analysistest.end(env)

_member_in_directory_test = analysistest.make(_member_in_directory_test_impl)

def _exported_test_impl(ctx):
    env = analysistest.begin(ctx)
    files = analysistest.target_under_test(env)[DefaultInfo].files.to_list()
    asserts.equals(env, ["../" + _DIRECTORIES.repo_name + "/packages/b/android/build.gradle"], [f.short_path for f in files])
    return analysistest.end(env)

# A file no filegroup of the root covers, which another repository names by
# label, as a Flutter plugin's member names its platform sources.
_exported_test = analysistest.make(_exported_test_impl)

def _member_links_nothing_test_impl(ctx):
    env = unittest.begin(ctx)
    asserts.equals(env, [], LINKS)
    return unittest.end(env)

_member_links_nothing_test = unittest.make(_member_links_nothing_test_impl)

def _walk_stays_in_root_test_impl(ctx):
    env = unittest.begin(ctx)

    # `packages/b/escape` links to `outside`: its BUILD file is not the root's.
    asserts.true(env, OUTSIDE_BUILD_FILE)

    # It and `loop`, a link to `packages/b` itself, are deleted.
    asserts.equals(env, [], LINKS_KEPT)
    return unittest.end(env)

_walk_stays_in_root_test = unittest.make(_walk_stays_in_root_test_impl)

def pub_files_directory_test_suite(name):
    """The test of `@pub_files_linked`, which links `packages/a` of a repository.

    Args:
        name: The suite's name.
    """
    _linked_files_test(name = name + "_linked", target_under_test = "@pub_files_linked//:files")
    _member_by_label_test(name = name + "_member_by_label", target_under_test = "@pub_fixture_member//:fixture")
    _member_in_directory_test(name = name + "_member_in_directory", target_under_test = "@pub_fixture_member_in_directory//:b")
    _member_links_nothing_test(name = name + "_member_links_nothing", size = "small")
    _walk_stays_in_root_test(name = name + "_walk_stays_in_root", size = "small")
    native.filegroup(
        name = name + "_exported_files",
        srcs = ["@pub_files_directories//packages/b:android/build.gradle"],
        testonly = True,
    )
    _exported_test(name = name + "_exported", target_under_test = name + "_exported_files")
    native.test_suite(name = name, tests = [name + "_linked", name + "_member_by_label", name + "_member_in_directory", name + "_member_links_nothing", name + "_exported", name + "_walk_stays_in_root"])
