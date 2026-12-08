"""For a repository rule that fetches a pub package's files itself.

A source repository names a files repository's files by label, as
`pub_lock_package` does, or links them in with `link_pub_files` from
`pub_lock_package.bzl`. rules_dart's own files repositories are made by
`pub.from_lock()`; a rule set that fetches a package's files from elsewhere
calls `write_pub_files_root` once its files are in place. One repository may
hold several packages, each in a directory of its own that it marks as a root
(`directory`), for source repositories to name or link in from there.

Load nothing heavier than this file into such a rule: each `.bzl` it loads is
part of the cache key of every package's files.
"""

load("//dart/pub/private:pub_files_names.bzl", "FILES_BUILD", "FILES_LOAD", "FILES_MARKER", "drop_unbuildable_entries", "files_load_content", "files_root_prefix")

def write_pub_files_root(rctx, fetched = None, directory = ""):
    """Writes what a files root has beside the package's files.

    Call it after the files are fetched: it writes over any `BUILD.bazel` the
    package ships, and deletes any below the root and any symlink leaving it
    (`drop_unbuildable_entries`), whatever fetched the files, so the root is
    one package of all the package's files, which it exports, and of the targets a source
    repository names them by (`lib_srcs` and `lib_resources`), and writes the file
    that records what was fetched, whose load `link_pub_files` also returns.

    Args:
        rctx: The files repository's `repository_ctx`.
        fetched: What rules_dart's own files repositories fetched, which a
            source repository states the package's source from
            (`pub_files_fetched`). Leave it unset for files whose package
            states none.
        directory: The directory holding the package's files, relative to
            the repository's root, which is the default. A source repository
            names it by `pub_files_label(repo, directory)`.
    """
    prefix = files_root_prefix(directory)
    drop_unbuildable_entries(rctx, rctx.path(prefix or "."), build_files = True)
    rctx.file(prefix + FILES_MARKER, FILES_BUILD)
    rctx.file(prefix + FILES_LOAD, files_load_content(fetched))
