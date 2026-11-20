"""Checks a digest before anything is fetched by it.

To Bazel's downloader an empty `sha256` means "do not check": the bytes are
taken on trust. A repository rule therefore passes every digest it downloads by
through `pinned_sha256`, which refuses an empty or malformed one before any
request is made, naming what was to be fetched:

    load("@rules_dart//dart:digest.bzl", "pinned_sha256")

    repository_ctx.download(
        url = url,
        output = "archive.tar.gz",
        sha256 = pinned_sha256(url, repository_ctx.attr.sha256),
    )

`bazel run @overhead//downloads:check` fails on a download whose digest does
not go through it.

This file loads nothing, and must stay that way. Bazel's repository contents
cache keys a repository by the `.bzl` files its rule loads, so every edit here
stores again every repository whose rule checks its digests with it.
"""

_HEX = "0123456789abcdef"

def digest_problem(digest, length = 64):
    """Why `digest` is not `length` lowercase hex digits, or None when it is.

    Args:
        digest: The value, as declared.
        length: How many digits the digest has: 64 for a SHA-256, 40 for a
            git commit id.

    Returns:
        A reason that completes "it ...", or None.
    """
    if type(digest) != "string":
        return "is not a string"
    if not digest:
        return "is empty"
    if len(digest) != length:
        return "is {} characters long, not {}".format(len(digest), length)
    for c in digest.elems():
        if c not in _HEX:
            return "has `{}`, which is not a lowercase hex digit".format(c)
    return None

def pinned_sha256(artifact, sha256):
    """`sha256`, if it is a SHA-256 of 64 lowercase hex digits; otherwise fails.

    Call it where the digest is handed to the download, so that nothing reaches
    the downloader unchecked.

    Args:
        artifact: What is being fetched, for the message: its URL, or a name
            the user knows it by.
        sha256: The digest to check it against.

    Returns:
        `sha256`, unchanged.
    """
    problem = digest_problem(sha256)
    if problem:
        fail(("The SHA-256 pinned for {artifact} is {value}, which {problem}, so it is not fetched: " +
              "every download is checked against a SHA-256 of 64 lowercase hex digits. " +
              "Give the SHA-256 of {artifact} where it is declared.").format(
            artifact = artifact,
            value = repr(sha256),
            problem = problem,
        ))
    return sha256
