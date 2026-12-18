"""Which `analyzer` the analyzer plugins and the code generators of one build are built on.

`analyzer_binding_test` follows the plugin analyzer of the root
`analysis_config` to the plugins it compiles in, and a library to the
generators of its sources, and collects every `analyzer` package each
reaches. The plugins
must be on the Dart SDK's own, built from its source, the one that reads its
summaries; the generator on the one the lock resolves, fetched from pub.
"""

load("@bazel_skylib//lib:unittest.bzl", "analysistest", "asserts")
load("@rules_dart//dart:providers.bzl", "DartAnalyzableInfo", "DartInfo")

_AnalyzersInfo = provider(
    doc = "The `analyzer` packages a target reaches.",
    fields = {"records": "list[DartPackageInfo]"},
)

_FOLLOWED = ["binary", "deps", "generator", "parts", "plugins", "srcs"]

def _closure(target):
    if DartInfo in target:
        return target[DartInfo].transitive_packages.to_list()
    if DartAnalyzableInfo in target:
        return target[DartAnalyzableInfo].dart_info.transitive_packages.to_list()
    return []

def _analyzers_impl(target, ctx):
    records = [r for r in _closure(target) if r.package_name == "analyzer"]
    for name in _FOLLOWED:
        value = getattr(ctx.rule.attr, name, None)
        for dep in value if type(value) == "list" else ([value] if value else []):
            if type(dep) == "Target" and _AnalyzersInfo in dep:
                records += dep[_AnalyzersInfo].records
    return [_AnalyzersInfo(records = records)]

_analyzers = aspect(implementation = _analyzers_impl, attr_aspects = _FOLLOWED)

def _impl(ctx):
    env = analysistest.begin(ctx)
    plugins = analysistest.target_under_test(env)[_AnalyzersInfo].records
    codegen = ctx.attr.codegen[_AnalyzersInfo].records
    asserts.true(env, plugins, "the plugins reach no `analyzer`")
    asserts.true(env, codegen, "the generator reaches no `analyzer`")
    for record in plugins:
        asserts.equals(env, None, record.fetched_identity, "a plugin reaches `analyzer` from %s, not the SDK's source" % record.label)
    for record in codegen:
        asserts.true(env, record.fetched_identity != None, "the generator reaches `analyzer` from %s, not pub" % record.label)
    return analysistest.end(env)

analyzer_binding_test = analysistest.make(
    _impl,
    attrs = {"codegen": attr.label(aspects = [_analyzers], mandatory = True)},
    extra_target_under_test_aspects = [_analyzers],
)
