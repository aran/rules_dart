"""Unit tests for dart/digest.bzl, the check every download's digest passes."""

load("@bazel_skylib//lib:unittest.bzl", "asserts", "unittest")
load("//dart:digest.bzl", "digest_problem", "pinned_sha256")

# buildifier: disable=bzl-visibility
load("//dart/private:versions.bzl", "CROSS_TOOL_VERSIONS", "SOURCE_VERSIONS", "TOOL_VERSIONS")
load(":small_suite.bzl", "small_unittest_suite")

_SHA256 = "e1b7f9cbf0f4a1c3e3d2b5a6978c0d1e2f3a4b5c6d7e8f90123456789abcdef0"
_COMMIT = "0123456789abcdef0123456789abcdef01234567"

def _accepts_lowercase_hex_of_the_length_test_impl(ctx):
    env = unittest.begin(ctx)
    asserts.equals(env, None, digest_problem(_SHA256))
    asserts.equals(env, None, digest_problem("0" * 64))
    asserts.equals(env, None, digest_problem(_COMMIT, 40))
    asserts.equals(env, _SHA256, pinned_sha256("https://example.com/a.zip", _SHA256))
    return unittest.end(env)

def _says_what_is_wrong_test_impl(ctx):
    env = unittest.begin(ctx)

    # An empty digest is Bazel's "do not check".
    asserts.equals(env, "is empty", digest_problem(""))
    asserts.equals(env, "is not a string", digest_problem(None))
    asserts.equals(env, "is 63 characters long, not 64", digest_problem(_SHA256[:63]))
    asserts.equals(env, "is 65 characters long, not 64", digest_problem(_SHA256 + "0"))
    asserts.equals(env, "has `E`, which is not a lowercase hex digit", digest_problem(_SHA256.upper()))
    asserts.equals(env, "has `g`, which is not a lowercase hex digit", digest_problem(_SHA256[:63] + "g"))
    asserts.equals(env, "has ` `, which is not a lowercase hex digit", digest_problem(" " + _SHA256[1:]))
    asserts.true(env, digest_problem("sha256-47DEQpj8HBSa+/TImW+5JCeuQeRkm5NMpJWZG3hSuFU=") != None, "an SRI string")

    # A commit id is no SHA-256, nor the other way round.
    asserts.equals(env, "is 40 characters long, not 64", digest_problem(_COMMIT))
    asserts.equals(env, "is 64 characters long, not 40", digest_problem(_SHA256, 40))
    asserts.equals(env, "is 7 characters long, not 40", digest_problem(_COMMIT[:7], 40))
    return unittest.end(env)

def _every_pinned_digest_is_one_test_impl(ctx):
    env = unittest.begin(ctx)

    # What rules_dart pins would otherwise fail only when fetched.
    pinned = {"SOURCE_VERSIONS[%s]" % v: d for v, d in SOURCE_VERSIONS.items()}
    for table, entries in [("TOOL_VERSIONS", TOOL_VERSIONS), ("CROSS_TOOL_VERSIONS", CROSS_TOOL_VERSIONS)]:
        for version, digests in entries.items():
            for key, digest in digests.items():
                pinned["%s[%s][%s]" % (table, version, key)] = digest
    asserts.true(env, len(pinned) > len(TOOL_VERSIONS) * 6, "the tables were read")
    for where, digest in pinned.items():
        asserts.equals(env, None, digest_problem(digest), where)
    return unittest.end(env)

_t0_test = unittest.make(_accepts_lowercase_hex_of_the_length_test_impl)
_t1_test = unittest.make(_says_what_is_wrong_test_impl)
_t2_test = unittest.make(_every_pinned_digest_is_one_test_impl)

def digest_test_suite(name):
    small_unittest_suite(name, _t0_test, _t1_test, _t2_test)
