"""Unit tests for `with_own_packages`: the packages a lock belongs to, which it never lists."""

load("@bazel_skylib//lib:unittest.bzl", "asserts", "unittest")

# buildifier: disable=bzl-visibility
load("//dart/pub/private:pub_lock_own.bzl", "with_own_packages")
load(":small_suite.bzl", "small_unittest_suite")

_HTTP = {"http": {"source": "hosted", "version": "1.0.0", "description": {}}}

def _own(pubspecs, names, lock = "//app:pubspec.lock"):
    """`with_own_packages` where `pubspecs` maps a directory from the lock's to its pubspec's fields, or an error."""
    reads = []

    def read(_ctx, directory):
        reads.append(directory)
        found = pubspecs.get(directory)
        if found == None:
            return None
        if type(found) == "string":
            return struct(error = found, pubspec = None)
        return struct(error = None, pubspec = struct(name = found["name"], fields = found))

    def subdirectories(directory):
        prefix = "" if directory == "." else directory + "/"
        return sorted({p[len(prefix):].split("/")[0]: True for p in pubspecs if p != "." and p.startswith(prefix)})

    result = with_own_packages(
        None,
        Label(lock),
        _HTTP,
        names,
        read = read,
        directory_of = lambda _ctx, _lock, path: path,
        subdirectories_of = subdirectories,
    )
    return struct(
        added = {name: info["description"]["path"] for name, info in result.packages.items() if name not in _HTTP},
        packages = result.packages,
        errors = result.errors,
        reads = reads,
    )

def _root_package_test_impl(ctx):
    env = unittest.begin(ctx)
    pubspecs = {".": {"name": "app", "version": "2.8.0"}}
    own = _own(pubspecs, ["app", "http"])
    asserts.equals(env, [], own.errors)
    asserts.equals(env, _HTTP | {
        "app": {"source": "path", "version": "2.8.0", "description": {"path": ".", "relative": "True"}},
    }, own.packages)
    asserts.equals(env, "0.0.0", _own({".": {"name": "app"}}, ["app"]).packages["app"]["version"])

    # A typo, and any name with no pubspec beside the lock, are left to be refused.
    asserts.equals(env, {}, _own(pubspecs, ["ap"]).added)
    asserts.equals(env, {}, _own({}, ["app"]).added)
    return unittest.end(env)

def _reads_only_when_needed_test_impl(ctx):
    env = unittest.begin(ctx)
    asserts.equals(env, [], _own({".": {"name": "app"}}, ["http"]).reads)
    asserts.equals(env, ["."], _own({".": {"name": "app", "workspace": ["a"]}, "a": {"name": "a"}}, ["app"]).reads)
    return unittest.end(env)

def _workspace_member_test_impl(ctx):
    env = unittest.begin(ctx)
    pubspecs = {
        ".": {"name": "ws", "workspace": ["pkgs/args/", "./tools", "missing"]},
        "pkgs/args": {"name": "args"},
        "tools": {"name": "tools", "workspace": ["nested"]},
        "tools/nested": {"name": "nested"},
        "third_party/fork": {"name": "fork"},
    }
    want = {"args": "pkgs/args", "nested": "tools/nested", "tools": "tools", "ws": "."}
    for lock in ("//app:pubspec.lock", "//:pubspec.lock"):
        own = _own(pubspecs, want.keys(), lock = lock)
        asserts.equals(env, want, own.added)
        asserts.equals(env, [], own.errors)

    # A package of the repository that is no member.
    asserts.equals(env, {}, _own(pubspecs, ["fork"]).added)
    return unittest.end(env)

def _workspace_glob_test_impl(ctx):
    env = unittest.begin(ctx)

    def workspace(glob):
        return {
            ".": {"name": "ws", "workspace": [glob]},
            "pkgs/a_core": {"name": "a_core"},
            "pkgs/a_core_b": {"name": "a_core_b"},
            "pkgs/b": {"name": "b"},
            "pkgs/.hidden": {"name": "hidden"},
            "deep/x/lib": {"name": "deep"},
        }

    names = ["a_core", "a_core_b", "b", "hidden", "deep"]
    for glob, found in {
        "pkgs/*": ["a_core", "a_core_b", "b"],
        "pkgs/a_*": ["a_core", "a_core_b"],
        "pkgs/*_core": ["a_core"],
        "pkgs/a*co*b": ["a_core_b"],
        "*/b": ["b"],
        "deep/*/lib": ["deep"],
    }.items():
        asserts.equals(env, sorted(found), sorted(_own(workspace(glob), names).added.keys()), glob)

    # One not read here is said to be, when a name is not found without it.
    for glob in ("pkgs/**", "pkgs/{a,b}", "pkgs/?", "pkgs/[ab]"):
        own = _own(workspace(glob), ["b"])
        asserts.true(env, len(own.errors) == 1 and "`" + glob + "`" in own.errors[0], str(own.errors))
        asserts.equals(env, [], _own(workspace(glob), ["ws"]).errors)
    return unittest.end(env)

def _refused_pubspec_test_impl(ctx):
    env = unittest.begin(ctx)
    own = _own({".": "Error on line 1"}, ["app"])
    asserts.equals(env, 1, len(own.errors))
    asserts.true(env, "`app/pubspec.yaml`" in own.errors[0] and "Error on line 1" in own.errors[0], own.errors[0])
    return unittest.end(env)

_root_package_test = unittest.make(_root_package_test_impl)
_reads_only_when_needed_test = unittest.make(_reads_only_when_needed_test_impl)
_workspace_member_test = unittest.make(_workspace_member_test_impl)
_workspace_glob_test = unittest.make(_workspace_glob_test_impl)
_refused_pubspec_test = unittest.make(_refused_pubspec_test_impl)

def pub_lock_own_test_suite(name):
    small_unittest_suite(name, _root_package_test, _reads_only_when_needed_test, _workspace_member_test, _workspace_glob_test, _refused_pubspec_test)
