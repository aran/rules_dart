"""The `launcher_config` output group of `dart_binary` and `dart_test`."""

load("@bazel_skylib//lib:unittest.bzl", "analysistest", "asserts")

def _launcher_config_test_impl(ctx):
    env = analysistest.begin(ctx)
    target = analysistest.target_under_test(env)
    configs = getattr(target[OutputGroupInfo], "launcher_config", depset()).to_list()
    if not ctx.attr.launched:
        asserts.equals(env, [], configs)
        return analysistest.end(env)
    asserts.equals(env, [target.label.name + ".launcher.json"], [f.basename for f in configs])
    if configs:
        asserts.true(
            env,
            configs[0] in target[DefaultInfo].default_runfiles.files.to_list(),
            "the launcher configuration must be in the runfiles the launcher reads it from",
        )
    return analysistest.end(env)

launcher_config_test = analysistest.make(
    _launcher_config_test_impl,
    attrs = {"launched": attr.bool(default = True)},
)
