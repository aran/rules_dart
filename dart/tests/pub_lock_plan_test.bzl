"""Unit tests for `plan_pub_locks`: what serves each package of a build's locks.

rules_dart's `pub` and rules_flutter's `flutter_pub` both plan with it, so each
case here is a behaviour both extensions have.
"""

load("@bazel_skylib//lib:unittest.bzl", "asserts", "unittest")
load("//dart/pub:pub_lock_package.bzl", "plan_pub_locks")
load(":small_suite.bzl", "small_unittest_suite")

_COMMIT_A = "0123456789abcdef0123456789abcdef01234567"
_COMMIT_B = "89abcdef0123456789abcdef0123456789abcdef"
_SHA = "0" * 64
_OTHER_SHA = "1" * 64

_ROOT = struct(name = "root", is_root = True)
_DEP = struct(name = "dep", is_root = False)
_OTHER = struct(name = "other", is_root = False)

def _lock(module, lock, packages, name = "deps", resolve = {}, build_from_pubspec = [], ignored = {}):
    return struct(
        module = module,
        tag = struct(name = name, lock = Label(lock), resolve = resolve, build_from_pubspec = build_from_pubspec, ignored = ignored),
        packages = packages,
    )

def _hosted(version = "1.0.0", sha256 = _SHA):
    return {"source": "hosted", "version": version, "description": {"sha256": sha256}}

def _git(ref):
    return {"source": "git", "version": "1.0.0", "description": {"url": "https://example.invalid/foo.git", "resolved-ref": ref, "path": "."}}

def _path(path):
    return {"source": "path", "version": "0.1.0", "description": {"path": path, "relative": "True"}}

def _sdk():
    return {"source": "sdk", "version": "0.0.0", "description": "flutter"}

def _plan(locks, declarations = [], **kwargs):
    return plan_pub_locks(locks, "dart_pub", declarations, **kwargs)

def _contains(env, text, *fragments):
    for fragment in fragments:
        asserts.true(env, fragment in text, "expected {} in:\n{}".format(repr(fragment), text))

def _every_refusal_at_once_test_impl(ctx):
    env = unittest.begin(ctx)

    # As the extension plans: with the `module_ctx`, which nothing here reads.
    # A declaration refused before the locks are looked at hides none of theirs.
    locks = [
        _lock(_ROOT, "//a:pubspec.lock", {"foo": _git(_COMMIT_A)}),
        _lock(_ROOT, "//b:pubspec.lock", {"foo": _git(_COMMIT_B)}, name = "b"),
    ]
    unpinned = struct(module = _ROOT, tag = struct(name = "path", version = "1.9.1", sha256 = ""))
    errors = "\n".join(_plan(locks, [unpinned], ctx = struct()).errors)
    _contains(env, errors, 'No sha256 is pinned for pub package "path"', 'Git package "foo" is locked differently across lock files')
    return unittest.end(env)

def _root_git_wins_test_impl(ctx):
    env = unittest.begin(ctx)

    # Another module's lock pins another commit: the root's lock decides.
    root = _lock(_ROOT, "//:pubspec.lock", {"foo": _git(_COMMIT_A)})
    dep = _lock(_DEP, "@dep//:pubspec.lock", {"foo": _git(_COMMIT_B)}, name = "dep_deps")
    plan = _plan([root, dep])
    asserts.equals(env, [], plan.errors)
    asserts.equals(env, _COMMIT_A, plan.git["foo"].entry.resolved_ref)
    asserts.equals(env, ["@@//:pubspec.lock"], plan.git["foo"].locks)
    asserts.equals(env, {"deps": ["foo"], "dep_deps": ["foo"]}, plan.hubs)

    # Two locks of other modules have no precedence: they must agree.
    plan = _plan([dep, _lock(_OTHER, "@other//:pubspec.lock", {"foo": _git(_COMMIT_A)})])
    _contains(env, "\n".join(plan.errors), 'Git package "foo" is locked differently across lock files')
    return unittest.end(env)

def _root_path_wins_test_impl(ctx):
    env = unittest.begin(ctx)

    # The root builds `m` from its directory. Another module's lock lists it
    # elsewhere and builds or ignores it there, or maps it: none of that counts.
    root = _lock(_ROOT, "//:pubspec.lock", {"m": _path("m")}, build_from_pubspec = ["m"])
    elsewhere = _lock(_DEP, "//dep:pubspec.lock", {"m": _path("../elsewhere/m")}, name = "dep_deps", build_from_pubspec = ["m"])
    ignoring = _lock(_DEP, "//dep:pubspec.lock", {"m": _path("m")}, name = "dep_deps", ignored = {"m": "unused"})
    mapping = _lock(_DEP, "//dep:pubspec.lock", {"m": _path("m")}, name = "dep_deps", resolve = {"m": "//dep:m"})
    for dep in (elsewhere, ignoring, mapping):
        plan = _plan([root, dep])
        asserts.equals(env, [], plan.errors)
        asserts.equals(env, ["m"], plan.built.keys())
        asserts.equals(env, "@@//m", plan.built["m"].entry.directory)
        asserts.equals(env, {}, plan.ignored)
        asserts.equals(env, {}, plan.resolved)
        asserts.equals(env, ["m"], plan.hubs["dep_deps"])
    return unittest.end(env)

def _root_sdk_decides_nothing_test_impl(ctx):
    env = unittest.begin(ctx)

    # The root's lock lists `foo` from the SDK, which pub fetches nothing for:
    # another module's mapping of it still serves it, and its entry is refused.
    root = _lock(_ROOT, "//:pubspec.lock", {"foo": _sdk()})
    mapping = _lock(_DEP, "@dep//:pubspec.lock", {"foo": _sdk()}, name = "dep_deps", resolve = {"foo": "@dep//:foo"})
    plan = _plan([root, mapping])
    asserts.equals(env, [], plan.errors)
    asserts.equals(env, "@dep//:foo", plan.resolved["foo"].target)
    asserts.equals(env, {}, plan.unsupplied)
    asserts.equals(env, {"deps": ["foo"], "dep_deps": ["foo"]}, plan.hubs)

    hosted = _lock(_DEP, "@dep//:pubspec.lock", {"foo": _hosted()}, name = "dep_deps")
    plan = _plan([root, hosted])
    _contains(env, "\n".join(plan.errors), 'Package "foo" is listed by @@//:pubspec.lock (the root module) (as a `sdk` package)')

    # An SDK entry the caller supplies names that copy, so the root decides it.
    def flutter_sdk(name, info):
        return "the Flutter SDK" if info["source"] == "sdk" else None

    plan = _plan([root, mapping], supplied = flutter_sdk, extension = "flutter_pub")
    asserts.equals(env, [], plan.errors)
    asserts.equals(env, {}, plan.resolved)
    asserts.equals(env, "the Flutter SDK", plan.supplied["foo"].by)
    return unittest.end(env)

def _resolve_and_build_disagree_test_impl(ctx):
    env = unittest.begin(ctx)

    # A package one lock maps and another builds from its pubspec is refused,
    # whichever of them comes first.
    mapping = _lock(_ROOT, "//one:pubspec.lock", {"m": _path("m")}, resolve = {"m": "//m"})
    building = _lock(_ROOT, "//two:pubspec.lock", {"m": _path("m")}, name = "two", build_from_pubspec = ["m"])
    ignoring = _lock(_ROOT, "//two:pubspec.lock", {"m": _path("m")}, name = "two", ignored = {"m": "unused"})
    for locks in ([mapping, building], [building, mapping], [mapping, ignoring]):
        plan = _plan(locks)
        _contains(env, "\n".join(plan.errors), 'Package "m" is mapped by `resolve` in the `pub.from_lock()` for @@//one:pubspec.lock')
    return unittest.end(env)

def _ignored_and_listed_disagree_test_impl(ctx):
    env = unittest.begin(ctx)

    # A package one lock ignores and another lists from pub.dev, git or the
    # SDK is refused, whichever comes first and whichever module holds it.
    ignoring = _lock(_ROOT, "//one:pubspec.lock", {"m": _path("m")}, ignored = {"m": "unused"})
    for listed in (_hosted(), _git(_COMMIT_A), _sdk()):
        other = _lock(_ROOT, "//two:pubspec.lock", {"m": listed}, name = "two")
        for locks in ([ignoring, other], [other, ignoring]):
            plan = _plan(locks)
            _contains(
                env,
                "\n".join(plan.errors),
                'Package "m" is ignored by the `pub.from_lock()` for @@//one:pubspec.lock (the root module) and listed by @@//two:pubspec.lock (the root module) (as a `%s` package)' % listed["source"],
                "make the locks agree, or map it with `resolve`",
            )
    dep_ignoring = _lock(_DEP, "@dep//:pubspec.lock", {"m": _path("m")}, name = "dep_deps", ignored = {"m": "unused"})
    plan = _plan([_lock(_ROOT, "//:pubspec.lock", {"m": _hosted()}), dep_ignoring])
    _contains(env, "\n".join(plan.errors), 'Package "m" is ignored by the `pub.from_lock()` for ', ":pubspec.lock (module `dep`) and listed by @@//:pubspec.lock (the root module)")

    # Ignored in every lock that lists it, it is not refused; nor when the
    # root's lock decides it as a path package.
    plan = _plan([ignoring, _lock(_ROOT, "//two:pubspec.lock", {"m": _path("m")}, name = "two", ignored = {"m": "unused"})])
    asserts.equals(env, [], plan.errors)
    plan = _plan([ignoring, _lock(_DEP, "@dep//:pubspec.lock", {"m": _hosted()}, name = "dep_deps")])
    asserts.equals(env, [], plan.errors)
    asserts.equals(env, ["m"], plan.ignored.keys())
    return unittest.end(env)

def _supplied_by_caller_test_impl(ctx):
    env = unittest.begin(ctx)

    def flutter_sdk(name, info):
        return "the Flutter SDK" if info["source"] == "sdk" else None

    # A package the caller supplies is its, for the whole build, as a target
    # `resolve` names is: another lock's entry of it is not fetched.
    one = _lock(_ROOT, "//one:pubspec.lock", {"flutter_test": _sdk(), "meta": _hosted()})
    two = _lock(_ROOT, "//two:pubspec.lock", {"flutter_test": _hosted()}, name = "two")
    plan = _plan([one, two], supplied = flutter_sdk, extension = "flutter_pub")
    asserts.equals(env, [], plan.errors)
    asserts.equals(env, [], plan.warnings)
    asserts.equals(env, ["meta"], plan.hosted.keys())
    asserts.equals(env, "the Flutter SDK", plan.supplied["flutter_test"].by)
    asserts.equals(env, "sdk", plan.supplied["flutter_test"].source)
    asserts.equals(env, {}, plan.unsupplied)
    asserts.equals(env, ["flutter_test"], plan.hubs["two"])
    asserts.equals(env, "the Flutter SDK supplies", plan.not_built["flutter_test"])

    # A `resolve` of it still wins.
    mapped = _lock(_ROOT, "//three:pubspec.lock", {"flutter_test": _sdk()}, name = "three", resolve = {"flutter_test": "//fork"})
    plan = _plan([one, mapped], supplied = flutter_sdk)
    asserts.equals(env, "//fork", plan.resolved["flutter_test"].target)
    asserts.equals(env, {}, plan.supplied)

    # Building it from a pubspec too is refused.
    building = _lock(_ROOT, "//four:pubspec.lock", {"flutter_test": _path("ft")}, name = "four", build_from_pubspec = ["flutter_test"])
    plan = _plan([one, building], supplied = flutter_sdk, extension = "flutter_pub")
    _contains(
        env,
        "\n".join(plan.errors),
        'Package "flutter_test" is supplied by the Flutter SDK, as the lock @@//one:pubspec.lock (the root module) lists it, and named by',
        "in the `flutter_pub.from_lock()` for @@//four:pubspec.lock (the root module)",
    )
    return unittest.end(env)

def _unsupplied_sdk_test_impl(ctx):
    env = unittest.begin(ctx)
    plan = _plan([_lock(_ROOT, "//:pubspec.lock", {"flutter": _sdk(), "meta": _hosted()})])
    asserts.equals(env, [], plan.errors)
    asserts.equals(env, "a `sdk` package in @@//:pubspec.lock", plan.unsupplied["flutter"].why)
    asserts.equals(env, ["@@//:pubspec.lock"], plan.unsupplied["flutter"].locks)
    asserts.equals(env, ["meta"], plan.hubs["deps"])
    asserts.equals(env, 1, len(plan.warnings))
    _contains(env, plan.warnings[0], "pub.from_lock(deps): @@//:pubspec.lock lists packages from the Dart/Flutter SDK", "\n  flutter")

    # Every lock listing an unsupplied package is named, for a stub's message.
    odd = {"source": "svn", "version": "1.0.0", "description": {}}
    plan = _plan([
        _lock(_ROOT, "//b:pubspec.lock", {"odd": odd}, name = "b"),
        _lock(_ROOT, "//a:pubspec.lock", {"odd": odd}, name = "a"),
    ])
    asserts.equals(env, "svn", plan.unsupplied["odd"].source)
    asserts.equals(env, "@@//b:pubspec.lock", plan.unsupplied["odd"].lock_label)
    asserts.equals(env, ["@@//a:pubspec.lock", "@@//b:pubspec.lock"], plan.unsupplied["odd"].locks)
    asserts.equals(env, "nothing supplies: it is a `svn` package in @@//b:pubspec.lock", plan.not_built["odd"])
    asserts.equals(env, {"a": [], "b": []}, plan.hubs)

    return unittest.end(env)

def _unbuildable_and_fetched_disagree_test_impl(ctx):
    env = unittest.begin(ctx)

    # A package one lock lists from a source nothing builds, and another
    # fetches or builds, is refused, whichever comes first and whichever
    # module holds it: the copy built is not the one the first lock resolved.
    odd = {"source": "svn", "version": "1.0.0", "description": {}}
    for unbuildable in (_sdk(), odd):
        listing = _lock(_ROOT, "//one:pubspec.lock", {"m": unbuildable})
        for fetched in (_hosted(), _git(_COMMIT_A)):
            other = _lock(_ROOT, "//two:pubspec.lock", {"m": fetched}, name = "two")
            for locks in ([listing, other], [other, listing]):
                plan = _plan(locks)
                _contains(
                    env,
                    "\n".join(plan.errors),
                    'Package "m" is listed by @@//one:pubspec.lock (the root module) (as a `%s` package), a copy nothing in this build supplies, and by @@//two:pubspec.lock (the root module) (as a `%s` package)' % (unbuildable["source"], fetched["source"]),
                    "make the locks agree, or map it with `resolve`",
                )
        building = _lock(_ROOT, "//two:pubspec.lock", {"m": _path("m")}, name = "two", build_from_pubspec = ["m"])
        plan = _plan([listing, building])
        _contains(env, "\n".join(plan.errors), "and by @@//two:pubspec.lock (the root module) (as a `path` package)")
    dep = _lock(_DEP, "@dep//:pubspec.lock", {"m": _sdk()}, name = "dep_deps")
    plan = _plan([_lock(_ROOT, "//:pubspec.lock", {"m": _hosted()}), dep])
    _contains(env, "\n".join(plan.errors), 'Package "m" is listed by ', ":pubspec.lock (module `dep`) (as a `sdk` package), a copy nothing")

    # Mapped, supplied, or decided by the root's lock from git, it is not.
    mapped = _lock(_ROOT, "//two:pubspec.lock", {"m": _hosted()}, name = "two", resolve = {"m": "//m"})
    asserts.equals(env, [], _plan([_lock(_ROOT, "//one:pubspec.lock", {"m": _sdk()}), mapped]).errors)

    def flutter_sdk(name, info):
        return "the Flutter SDK" if info["source"] == "sdk" else None

    hosted = _lock(_ROOT, "//two:pubspec.lock", {"m": _hosted()}, name = "two")
    asserts.equals(env, [], _plan([_lock(_ROOT, "//one:pubspec.lock", {"m": _sdk()}), hosted], supplied = flutter_sdk).errors)
    asserts.equals(env, [], _plan([_lock(_ROOT, "//:pubspec.lock", {"m": _git(_COMMIT_A)}), dep]).errors)
    return unittest.end(env)

def _highest_version_test_impl(ctx):
    env = unittest.begin(ctx)
    a = _lock(_ROOT, "//a:pubspec.lock", {"path": _hosted("1.9.1")}, name = "a")
    b = _lock(_ROOT, "//b:pubspec.lock", {"path": _hosted("1.9.0", _OTHER_SHA)}, name = "b")
    c = _lock(_DEP, "//c:pubspec.lock", {"path": _hosted("1.9.1")}, name = "c")
    plan = _plan([a, b, c])
    asserts.equals(env, [], plan.errors)
    asserts.equals(env, "1.9.1", plan.hosted["path"].version)
    asserts.equals(env, False, plan.hosted["path"].declared)
    asserts.equals(env, ["@@//a:pubspec.lock", "@@//c:pubspec.lock"], plan.hosted["path"].locks)
    asserts.equals(env, {"path": "1.9.1"}, plan.fetched)
    _contains(env, "\n".join(plan.warnings), 'Package "path" is built at 1.9.1, newer than the root module asks for')

    # The root's level makes a raised request an error, and names its tag.
    plan = _plan([a, b], check = "error", extension = "flutter_pub")
    _contains(env, "\n".join(plan.errors), "`flutter_pub.settings(check_direct_dependencies = \"off\")`")
    return unittest.end(env)

def _declarations_test_impl(ctx):
    env = unittest.begin(ctx)
    lock = _lock(_ROOT, "//:pubspec.lock", {"tuple": _hosted("2.0.1")})
    newer = struct(module = _DEP, tag = struct(name = "tuple", version = "2.0.2", sha256 = _OTHER_SHA))
    plan = _plan([lock], [newer])
    asserts.equals(env, [], plan.errors)
    asserts.equals(env, True, plan.hosted["tuple"].declared)
    asserts.equals(env, [], plan.hosted["tuple"].locks)
    asserts.equals(env, ["tuple"], plan.declared)
    _contains(env, "\n".join(plan.warnings), "2.0.2, from `pub.package()` in module `dep`")

    # The root's lock listing it from the SDK names no copy, so the other
    # module's declaration serves it.
    sdk = _lock(_ROOT, "//:pubspec.lock", {"tuple": _sdk()})
    plan = _plan([sdk], [newer])
    asserts.equals(env, [], plan.errors)
    asserts.equals(env, "2.0.2", plan.hosted["tuple"].version)
    asserts.equals(env, {}, plan.unsupplied)
    return unittest.end(env)

def _mapping_errors_come_first_test_impl(ctx):
    env = unittest.begin(ctx)

    # A wrong mapping stops the planning: what serves the lock is unknown.
    unmapped = _lock(_ROOT, "//:pubspec.lock", {"m": _path("m"), "a": _git(_COMMIT_A)})
    other = _lock(_ROOT, "//b:pubspec.lock", {"a": _git(_COMMIT_B)}, name = "b")
    plan = _plan([unmapped, other], extension = "flutter_pub")
    asserts.equals(env, 1, len(plan.errors))
    _contains(env, plan.errors[0], 'flutter_pub.from_lock(name = "deps", lock = "@@//:pubspec.lock"):', "it lists `m` as a `path` package")
    asserts.equals(env, {}, plan.hubs)
    return unittest.end(env)

def _hub_names_test_impl(ctx):
    env = unittest.begin(ctx)
    meta = {"meta": _hosted()}
    decl = struct(module = _DEP, tag = struct(name = "path", version = "1.9.1", sha256 = _SHA))

    # The extension's own repositories, and a declaration's, are refused as a
    # hub's name, each once however many tags state it.
    plan = _plan([
        _lock(_ROOT, "//a:pubspec.lock", meta, name = "dart_pub_index"),
        _lock(_ROOT, "//b:pubspec.lock", meta, name = "dart_pub_index"),
        _lock(_DEP, "//c:pubspec.lock", meta, name = "dart_pub"),
        _lock(_ROOT, "//d:pubspec.lock", meta, name = "path"),
        _lock(_ROOT, "//e:pubspec.lock", meta, name = "dart_pubs"),
    ], [decl])
    errors = "\n".join(plan.errors)
    asserts.equals(env, 3, len(plan.errors), errors)
    _contains(
        env,
        errors,
        '`pub.from_lock(name = "dart_pub_index")` (in the root module) names its hub as the extension names the repositories every hub shares (`dart_pub`, `dart_pub_...` and `dart_pub-...`)',
        '`pub.from_lock(name = "dart_pub")` (in module `dep`)',
        '`pub.from_lock(name = "path")` (in the root module) names its hub as `pub.package(name = "path")` (in module `dep`) names the package\'s repository',
    )

    # Another extension's prefix and spelling.
    plan = plan_pub_locks([_lock(_ROOT, "//a:pubspec.lock", meta, name = "flutter_pub_lib__meta")], "flutter_pub", extension = "flutter_pub")
    _contains(env, "\n".join(plan.errors), '`flutter_pub.from_lock(name = "flutter_pub_lib__meta")`', "(`flutter_pub`, `flutter_pub_...` and `flutter_pub-...`)")
    plan = plan_pub_locks([_lock(_ROOT, "//a:pubspec.lock", meta, name = "flutter_pub-beta")], "flutter_pub", extension = "flutter_pub")
    _contains(env, "\n".join(plan.errors), '`flutter_pub.from_lock(name = "flutter_pub-beta")`')
    asserts.equals(env, [], plan_pub_locks([_lock(_ROOT, "//a:pubspec.lock", meta, name = "dart_pub_x")], "flutter_pub").errors)
    return unittest.end(env)

_t0_test = unittest.make(_root_git_wins_test_impl)
_t1_test = unittest.make(_root_path_wins_test_impl)
_t2_test = unittest.make(_resolve_and_build_disagree_test_impl)
_t3_test = unittest.make(_supplied_by_caller_test_impl)
_t4_test = unittest.make(_unsupplied_sdk_test_impl)
_t5_test = unittest.make(_highest_version_test_impl)
_t6_test = unittest.make(_declarations_test_impl)
_t7_test = unittest.make(_mapping_errors_come_first_test_impl)
_t8_test = unittest.make(_hub_names_test_impl)
_t9_test = unittest.make(_root_sdk_decides_nothing_test_impl)
_t10_test = unittest.make(_ignored_and_listed_disagree_test_impl)
_t11_test = unittest.make(_unbuildable_and_fetched_disagree_test_impl)
_t12_test = unittest.make(_every_refusal_at_once_test_impl)

def pub_lock_plan_test_suite(name):
    small_unittest_suite(name, _t0_test, _t1_test, _t2_test, _t3_test, _t4_test, _t5_test, _t6_test, _t7_test, _t8_test, _t9_test, _t10_test, _t11_test, _t12_test)
