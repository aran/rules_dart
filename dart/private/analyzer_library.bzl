"""`@rules_dart//dart:analyzer`: `package:analyzer` of the resolved Dart SDK, for programs that read its summaries."""

load("//dart:providers.bzl", "DartInfo")
load("//dart/private:dart_deps.bzl", "DART_TOOLCHAIN_TYPES_ATTR")
load("//dart/private:exec_groups.bzl", "PORTABLE_EXEC_GROUPS", "portable_sdk")

visibility("//dart/...")

_TYPE = Label("//dart:analyzer_library_toolchain_type")

_REGISTER = (
    "Register a `dart_analyzer_library_toolchain` (`@rules_dart//dart:toolchain.bzl`) whose " +
    "`library` is the `//analyzer` of the `dart_analyzer_source` its `dart_analyzer_toolchain` " +
    "builds the summary analyzer from, with that SDK's `version`. The `dart` extension " +
    "registers one for each SDK it declares; a rule set that registers its own analyzer " +
    "toolchain registers this one beside it."
)

def _current_analyzer_library_impl(ctx):
    toolchain = ctx.toolchains[_TYPE]
    sdk = portable_sdk(ctx)
    if toolchain == None:
        fail(("%s: no analyzer library toolchain (`@rules_dart//dart:analyzer_library_toolchain_type`) " +
              "is registered for the Dart %s SDK. %s") % (ctx.label, sdk.version, _REGISTER))
    if toolchain.version != sdk.version:
        fail(("%s: the analyzer library toolchain that resolved is of the Dart %s SDK, and the " +
              "Dart SDK is %s; a summary is read only by the analyzer of the SDK that wrote it. %s") %
             (ctx.label, toolchain.version, sdk.version, _REGISTER))
    library = toolchain.library
    return [library[DefaultInfo], library[DartInfo]]

current_analyzer_library = rule(
    implementation = _current_analyzer_library_impl,
    attrs = {
        # The aspects that compile and check libraries reach the library
        # through the toolchain.
        DART_TOOLCHAIN_TYPES_ATTR: attr.label_list(default = [_TYPE]),
    },
    exec_groups = PORTABLE_EXEC_GROUPS,
    toolchains = [config_common.toolchain_type(_TYPE, mandatory = False)],
    doc = "Passes on the `DartInfo` of the resolved analyzer library toolchain's `library`, after checking it is of the resolved Dart SDK.",
)
