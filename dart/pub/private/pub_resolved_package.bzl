"""A locked package that `pub.from_lock(resolve = ...)` maps to a workspace target.

The mapped package's library repository holds one of these in place of a
`pub_library`: the hub's label and every locked package that depends on the
package reach the workspace target through it. A repository rule cannot see
providers, so whether the target is the package the lock names is checked
here, at analysis.

Everything else the target carries of Dart's is handed on as it is, so the
label is the target to whatever reads it: its library, what the
`dart_analyze` aspect stages for an executable, the runner `package:test`'s
target carries for `dart_test`, and its output groups (validations, the
unused-dependency report). The target is held in `deps`, which aspects that
follow only that attribute (rules_android's) reach it through, as
rules_flutter's own forwarder of a mapped package does.
"""

load("//dart:providers.bzl", "DartAnalyzableInfo", "DartInfo")
load("//dart/private:dart_test_runner.bzl", "DartTestRunnerInfo")

# Loaded by the BUILD files rules_dart writes into the repositories the `pub`
# extension creates, which are other repositories.
visibility("public")

# What a Dart target can carry beyond `DefaultInfo` and `DartInfo`, handed on
# where it has it.
_FORWARDED = [DartAnalyzableInfo, DartTestRunnerInfo, OutputGroupInfo]

def _pub_resolved_package_impl(ctx):
    target = ctx.attr.deps
    info = target[DartInfo]
    names = [p.package_name for p in info.packages]
    if ctx.attr.package_name not in names:
        fail(
            ("pub.from_lock(): `resolve` maps package `%s` to %s, which is %s. " +
             "Map `%s` to the target that builds that package.") % (
                ctx.attr.package_name,
                target.label,
                "the Dart package `%s`" % "`, `".join(names) if names else "no Dart package",
                ctx.attr.package_name,
            ),
        )
    return [target[DefaultInfo], info] + [target[p] for p in _FORWARDED if p in target]

pub_resolved_package = rule(
    implementation = _pub_resolved_package_impl,
    attrs = {
        "package_name": attr.string(mandatory = True, doc = "The package the lock names."),
        "deps": attr.label(
            mandatory = True,
            providers = [DartInfo],
            doc = "The workspace target that serves it.",
        ),
    },
    doc = "Passes on the target a locked package is mapped to, once it is that package.",
)
