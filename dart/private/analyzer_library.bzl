"""The Dart SDK's own analyzer packages, for programs that read its summaries and for analyzer plugins.

`@rules_dart//dart:analyzer`, `:analysis_server_plugin` and `:analyzer_plugin`
are the packages of the resolved SDK's `dart_analyzer_library_toolchain`,
built from the source its summary analyzer is built on.
"""

load("//dart:providers.bzl", "DartInfo")
load("//dart/private:dart_deps.bzl", "DART_TOOLCHAIN_TYPES_ATTR")
load("//dart/private:exec_groups.bzl", "PORTABLE_EXEC_GROUPS", "portable_sdk")

# A source repository's generated BUILD file loads `dart_sdk_analyzer_packages`.
visibility("public")

_TYPE = Label("//dart:analyzer_library_toolchain_type")

_REGISTER = (
    "Register a `dart_analyzer_library_toolchain` (`@rules_dart//dart:toolchain.bzl`) whose " +
    "`packages` is the `:packages` of the `dart_analyzer_source` its `dart_analyzer_toolchain` " +
    "builds the summary analyzer from, with that SDK's `version`. The `dart` extension " +
    "registers one for each SDK it declares; a rule set that registers its own analyzer " +
    "toolchain registers this one beside it."
)

DartSdkAnalyzerPackagesInfo = provider(
    doc = "The analyzer packages one Dart SDK's source serves.",
    fields = {
        "packages": "dict of package name to `struct(default_info, dart_info)`: each package's library.",
        "unavailable": "dict of package name to why the SDK's source cannot build it.",
    },
)

def _dart_sdk_analyzer_packages_impl(ctx):
    packages = {}
    for target in ctx.attr.packages:
        own = target[DartInfo].packages
        if len(own) != 1:
            fail("%s: %s is %d packages; each of `packages` is one." % (ctx.label, target.label, len(own)))
        name = own[0].package_name
        if name in packages:
            fail("%s: `%s` is listed twice." % (ctx.label, name))
        packages[name] = struct(default_info = target[DefaultInfo], dart_info = target[DartInfo])
    return [DartSdkAnalyzerPackagesInfo(packages = packages, unavailable = dict(ctx.attr.unavailable))]

dart_sdk_analyzer_packages = rule(
    implementation = _dart_sdk_analyzer_packages_impl,
    attrs = {
        "packages": attr.label_list(doc = "The library of each package the SDK's source builds.", providers = [DartInfo]),
        "unavailable": attr.string_dict(doc = "Each package it cannot build, with why."),
    },
    doc = "The analyzer packages of one Dart SDK's source, as `fetch_dart_analyzer_source` writes them.",
)

def _current_sdk_package_impl(ctx):
    toolchain = ctx.toolchains[_TYPE]
    sdk = portable_sdk(ctx)
    what = "`package:%s`" % ctx.attr.package
    if toolchain == None:
        fail(("%s: no analyzer library toolchain (`@rules_dart//dart:analyzer_library_toolchain_type`) " +
              "is registered for the Dart %s SDK, whose %s this is. %s") % (ctx.label, sdk.version, what, _REGISTER))
    if toolchain.version != sdk.version:
        fail(("%s: the analyzer library toolchain that resolved is of the Dart %s SDK, and the " +
              "Dart SDK is %s; a summary is read only by the analyzer of the SDK that wrote it, " +
              "and an analyzer plugin runs on that analyzer. %s") %
             (ctx.label, toolchain.version, sdk.version, _REGISTER))
    packages = toolchain.packages
    if ctx.attr.package in packages.unavailable:
        fail("%s: %s" % (ctx.label, packages.unavailable[ctx.attr.package]))
    if ctx.attr.package not in packages.packages:
        fail(("%s: the analyzer library toolchain of the Dart %s SDK has no %s. %s") %
             (ctx.label, sdk.version, what, _REGISTER))
    library = packages.packages[ctx.attr.package]
    return [library.default_info, library.dart_info]

current_sdk_package = rule(
    implementation = _current_sdk_package_impl,
    attrs = {
        "package": attr.string(doc = "The package's name.", mandatory = True),
        # The aspects that compile and check libraries reach the library
        # through the toolchain.
        DART_TOOLCHAIN_TYPES_ATTR: attr.label_list(default = [_TYPE]),
    },
    exec_groups = PORTABLE_EXEC_GROUPS,
    toolchains = [config_common.toolchain_type(_TYPE, mandatory = False)],
    doc = "Passes on one package of the resolved analyzer library toolchain, after checking it is of the resolved Dart SDK.",
)
