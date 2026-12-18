"""Unit tests for the BUILD files of a pub package's repositories, as another fetcher writes them.

rules_flutter's `flutter_pub` writes its packages' source and library
repositories through `make_pub_member_build_content` and
`make_pub_library_build_content`, with rules of its own, so what both
fetchers share is fixed here: the package's facts, the partition of `lib/`,
and `package:test`'s runner wherever `test` is in its cycle.
"""

load("@bazel_skylib//lib:unittest.bzl", "asserts", "unittest")
load("//dart/pub:pub_lock_package.bzl", "make_pub_library_build_content", "make_pub_member_build_content", "pub_hosted_source")
load(":small_suite.bzl", "small_unittest_suite")

_RULES = "@other_rules//pub:generated.bzl"

def _contains(env, text, *fragments):
    for fragment in fragments:
        asserts.true(env, fragment in text, "expected {} in:\n{}".format(repr(fragment), text))

def _member_test_impl(ctx):
    env = unittest.begin(ctx)
    plain = make_pub_member_build_content("glyphs", "3.13", "1.0.0")
    _contains(
        env,
        plain,
        'load("@rules_dart//dart/pub:pub_library.bzl", "pub_package_member")\n',
        '\npub_package_member(\n    name = "glyphs",\n',
        '    srcs = glob(["lib/**/*.dart"], allow_empty = True),\n',
        '        exclude = ["lib/**/*.dart"],\n',
        '    package = ":pubspec-metadata",\n    visibility = ["//visibility:public"],\n)\n',
    )

    # The constraints of its pubspec, for whatever reads them
    # (`dart_analysis_config`'s check of its analyzer plugins).
    _contains(
        env,
        make_pub_member_build_content("glyphs", "3.13", "1.0.0", dependency_constraints = {"meta": "^1.0.0", "analyzer": "any"}),
        '    dependency_constraints = {\n        "analyzer": "any",\n        "meta": "^1.0.0",\n    },\n',
    )

    # A fetched package's, as JSON, so a pubspec stating none (`{}`) is told
    # apart from a fetcher recording none, which writes nothing.
    source = pub_hosted_source("glyphs", "1.0.0", "a" * 64)
    _contains(
        env,
        make_pub_member_build_content("glyphs", "3.13", "1.0.0", source = source, dependency_constraints = {"meta": "^1.0.0"}),
        '    dependency_constraints = "{\\"meta\\":\\"^1.0.0\\"}",\n',
    )
    _contains(
        env,
        make_pub_member_build_content("glyphs", "3.13", "1.0.0", source = source, dependency_constraints = {}),
        '    dependency_constraints = "{}",\n',
    )
    unrecorded = make_pub_member_build_content("glyphs", "3.13", "1.0.0", source = source)
    asserts.true(env, "dependency_constraints" not in unrecorded, unrecorded)

    # Another fetcher's rule, with its attributes, loads and targets, states the
    # same facts.
    theirs = make_pub_member_build_content(
        "glyphs",
        "3.13",
        "1.0.0",
        rule = (_RULES, "plugin_member"),
        attrs = '    platforms = [":android"],\n',
        loads = 'load("@other_rules//pub:platform.bzl", "platform")\n',
        targets = '\nplatform(name = "android")\n',
    )
    _contains(
        env,
        theirs,
        'load("%s", "plugin_member")\n' % _RULES,
        'load("@other_rules//pub:platform.bzl", "platform")\n',
        '\nplugin_member(\n    name = "glyphs",\n',
        '    package = ":pubspec-metadata",\n    platforms = [":android"],\n    visibility = ["//visibility:public"],\n)\n',
    )
    asserts.true(env, theirs.endswith('\nplatform(name = "android")\n'), theirs)
    asserts.true(env, theirs.rfind("\nload(") < theirs.find("\ndart_package_metadata("), theirs)
    asserts.true(env, "pub_package_member" not in theirs, theirs)

    # The facts are the same whichever rule declares the member.
    facts = plain[plain.find("\ndart_package_metadata("):plain.find("\npub_package_member(")]
    _contains(env, theirs, facts)
    return unittest.end(env)

def _member_over_files_test_impl(ctx):
    env = unittest.begin(ctx)
    files = "@@+r+files//dir:"
    content = make_pub_member_build_content(
        "glyphs",
        "3.13",
        "1.0.0",
        unreplaced_hook = "hook/build.dart",
        link_hook = "hook/link.dart",
        license_file = "NOTICES",
        files = files,
    )

    # Its files stay in the repository that fetched them: the member globs
    # nothing and roots the package there.
    _contains(
        env,
        content,
        '    srcs = ["%slib_srcs"],\n' % files,
        '    resources = ["%slib_resources"],\n' % files,
        '    build_hook = "%shook/build.dart",\n' % files,
        '    license_file = "%sNOTICES",\n' % files,
        '    link_hook = "%shook/link.dart",\n' % files,
        '    root = "%sBUILD.bazel",\n' % files,
    )
    asserts.true(env, "glob(" not in content, content)

    plain = make_pub_member_build_content("glyphs", "3.13", "1.0.0")
    asserts.true(env, "root = " not in plain, plain)
    return unittest.end(env)

def _library_test_impl(ctx):
    env = unittest.begin(ctx)
    owner = make_pub_library_build_content("dio", members = ["@m//:dio"], deps = ["@d//:meta"])
    _contains(
        env,
        owner,
        'load("@rules_dart//dart/pub:pub_library.bzl", "pub_library")\n',
        '\npub_library(\n    name = "dio",\n    members = [\n        "@m//:dio",\n    ],\n    deps = [\n        "@d//:meta",\n    ],\n    visibility = ["//visibility:public"],\n)\n',
    )
    aliased = make_pub_library_build_content("dio_web_adapter", owner = "@l//:dio")
    _contains(env, aliased, '\nalias(\n    name = "dio_web_adapter",\n    actual = "@l//:dio",\n')
    asserts.true(env, "load(" not in aliased, aliased)

    # Another fetcher's library rule, with its attributes.
    theirs = make_pub_library_build_content(
        "dio",
        members = ["@m//:dio"],
        rule = (_RULES, "plugin_library"),
        attrs = '    exports = [":x"],\n',
    )
    _contains(env, theirs, 'load("%s", "plugin_library")\n' % _RULES, '\nplugin_library(\n    name = "dio",\n', '    exports = [":x"],\n    visibility = ["//visibility:public"],\n')

    # Its further loads come before any target, and its further targets
    # follow the library or the alias.
    loads = 'load("%s", "plugin_native")\n' % _RULES
    targets = '\nplugin_native(name = "dio_native")\n'
    for content in [
        make_pub_library_build_content("dio", members = ["@m//:dio"], rule = (_RULES, "plugin_library"), loads = loads, targets = targets),
        make_pub_library_build_content("dio", owner = "@l//:dio", loads = loads, targets = targets),
    ]:
        asserts.true(env, content.index(loads) < content.index("\n\n"), content)
        asserts.true(env, content.endswith(targets), content)

    # A package the Dart SDK also builds is pub's under its own name only
    # where the analyzer binding is `pub`; another fetcher's library of it
    # too.
    for content in [
        make_pub_library_build_content("analyzer", members = ["@m//:analyzer"]),
        make_pub_library_build_content("analyzer", members = ["@m//:analyzer"], rule = (_RULES, "plugin_library")),
    ]:
        _contains(
            env,
            content,
            '    name = "analyzer__pub",\n',
            '\nalias(\n    name = "analyzer",\n    actual = select({\n        "@rules_dart//dart:is_sdk_analyzer_binding": "@rules_dart//dart:analyzer",\n        "//conditions:default": ":analyzer__pub",\n    }),\n',
        )

    # A cycle whose first package the Dart SDK also builds: its other packages
    # alias the pub library that builds the cycle, never the SDK's copy the
    # owner's name may be, from the label of the owner's library by its name.
    _contains(
        env,
        make_pub_library_build_content("dart_style", owner = "@l__analyzer//:analyzer"),
        '\nalias(\n    name = "dart_style",\n    actual = "@l__analyzer//:analyzer__pub",\n',
    )
    _contains(
        env,
        make_pub_library_build_content("_fe_analyzer_shared", owner = "@l//:x"),
        '\nalias(\n    name = "_fe_analyzer_shared__pub",\n    actual = "@l//:x",\n',
        '"@rules_dart//dart:is_sdk_analyzer_binding": "@rules_dart//dart/analysis:_fe_analyzer_shared",',
    )
    return unittest.end(env)

def _test_runner_in_any_cycle_test_impl(ctx):
    env = unittest.begin(ctx)

    # `package:test`'s library carries the runner whether it builds its cycle
    # or another package of the cycle does.
    for content in [
        make_pub_library_build_content("test", members = ["@m//:test", "@m//:test_core"]),
        make_pub_library_build_content("test", owner = "@l//:boot"),
        make_pub_library_build_content("test", members = ["@m//:test"], rule = (_RULES, "plugin_library")),
    ]:
        _contains(
            env,
            content,
            'load("@rules_dart//dart/pub:pub_library.bzl", "pub_test_runner")\n',
            '    name = "test_library",\n',
            '    visibility = ["//visibility:private"],\n',
            '\npub_test_runner(\n    name = "test",\n    library = ":test_library",\n    visibility = ["//visibility:public"],\n)\n',
        )
    _contains(env, make_pub_library_build_content("test", owner = "@l//:boot"), '    actual = "@l//:boot",\n')
    return unittest.end(env)

_member_test = unittest.make(_member_test_impl)
_member_over_files_test = unittest.make(_member_over_files_test_impl)
_library_test = unittest.make(_library_test_impl)
_test_runner_in_any_cycle_test = unittest.make(_test_runner_in_any_cycle_test_impl)

def build_content_test_suite(name):
    small_unittest_suite(name, _member_test, _member_over_files_test, _library_test, _test_runner_in_any_cycle_test)
