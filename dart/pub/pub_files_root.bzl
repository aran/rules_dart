"""For a repository rule that fetches a pub package's files itself.

A source repository links a files repository in with `link_pub_files` from
`pub_lock_package.bzl`. rules_dart's own files repositories are made by
`pub.from_lock()`; a rule set that fetches a package's files from elsewhere
calls `write_pub_files_root` once its files are in place. One repository may
hold several packages, each in a directory of its own that it marks as a root
(`directory`), for source repositories to link in from there.

Load nothing heavier than this file into such a rule: each `.bzl` it loads is
part of the cache key of every package's files.
"""

load("//dart/pub/private:pub_files_names.bzl", "FILES_LOAD", "FILES_MARKER", "files_load_content", "files_root_prefix")

def write_pub_files_root(rctx, fetched = None, directory = ""):
    """Writes what a files root has beside the package's files.

    Call it after the files are fetched: it writes over any `BUILD.bazel` the
    package ships, so the root is a package with nothing in it, and writes the
    file whose load `link_pub_files` returns.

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
    rctx.file(prefix + FILES_MARKER, "")
    rctx.file(prefix + FILES_LOAD, files_load_content(fetched))
