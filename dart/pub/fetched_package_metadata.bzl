"""The package declarations of the BUILD files a fetcher's repository generates.

Every package BUILD file rules_dart's `pub` writes loads one of these, and so
does every one another rule set's fetcher writes (rules_flutter's
`flutter_pub`), so that two fetchers' copies of one package are declared alike:
this file is the contract between them. It is no API a workspace states its
own packages with: a target of the main repository fails.
`make_package_metadata_content(source = ...)` (`pub_lock_package.bzl`) writes
the target, and `pub_package_identity(source).loads` its load.
"""

load(
    "//dart/private:dart_package_metadata.bzl",
    _fetched_local_git_package_metadata = "fetched_local_git_package_metadata",
    _fetched_package_metadata = "fetched_package_metadata",
    _fetched_path_package_metadata = "fetched_path_package_metadata",
)

visibility("public")

fetched_package_metadata = _fetched_package_metadata
fetched_local_git_package_metadata = _fetched_local_git_package_metadata
fetched_path_package_metadata = _fetched_path_package_metadata
