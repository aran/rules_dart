"""A hosted package's archive whose entry names are not ASCII, as fetched.

`pub_archive_names` fetches `nfc_names` 1.0.0 from the registry in
`pub_archive_registry/` with `fetch_pub_archive` and records the names of what
`lib/` holds, so a test can check that each keeps the archive's bytes: in
precomposed form (NFC), as the archive has it, on every host.
"""

load("//dart/pub/private:pub_archive.bzl", "fetch_pub_archive")
load(":recorded_values.bzl", "recorded_values_build_content")

_REGISTRY = Label("//dart/tests:pub_archive_registry/packages/nfc_names/versions/1.0.0.tar.gz")

def _pub_archive_names_impl(rctx):
    registry = rctx.path(_REGISTRY).dirname.dirname.dirname.dirname
    fetch_pub_archive(
        rctx,
        "nfc_names",
        "1.0.0",
        "9f39b71bc5af479cfdae2522c57d4b1eaf77e57efbcf4629563c017b999f25ef",
        # `file:///D:/...` on Windows, `file:///Users/...` elsewhere.
        base_url = "file:///" + str(registry).lstrip("/"),
    )
    names = sorted([child.basename for child in rctx.path("lib").readdir()])
    rctx.file("BUILD.bazel", recorded_values_build_content(names = names))

pub_archive_names = repository_rule(
    implementation = _pub_archive_names_impl,
    doc = "The names `fetch_pub_archive` extracts `nfc_names` 1.0.0's `lib/` to.",
)
