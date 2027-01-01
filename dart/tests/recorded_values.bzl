"""What a test repository found when it was fetched, as a target a test reads.

A test that loaded a `.bzl` file of the repository would stop a consumer, for
whom the repository does not exist, from loading the test's package.
"""

RecordedValuesInfo = provider(
    doc = "What a test repository found when it was fetched.",
    fields = {"values": "The names it found, a list of strings."},
)

def _recorded_values_impl(ctx):
    return [RecordedValuesInfo(values = ctx.attr.values)]

recorded_values = rule(
    implementation = _recorded_values_impl,
    attrs = {"values": attr.string_list(doc = "The names the repository found.")},
    doc = "Holds the names a test repository found when it was fetched.",
    provides = [RecordedValuesInfo],
)

def recorded_values_build_content(**targets):
    """The BUILD file of a repository that records `targets`.

    Args:
        **targets: Each target's name and its list of strings.

    Returns:
        The file's content.
    """
    return "\n".join([
        "load({}, \"recorded_values\")".format(json.encode(str(Label(":recorded_values.bzl")))),
    ] + [
        "recorded_values(name = {}, values = {}, visibility = [\"//visibility:public\"])".format(
            json.encode(name),
            json.encode(values),
        )
        for name, values in targets.items()
    ]) + "\n"
