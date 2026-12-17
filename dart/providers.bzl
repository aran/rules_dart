"""Providers for Dart rules."""

load(
    "//dart/private:package_info.bzl",
    _DartCodeAssetInfo = "DartCodeAssetInfo",
    _DartDataAssetInfo = "DartDataAssetInfo",
    _DartLinkedCodeAssetInfo = "DartLinkedCodeAssetInfo",
    _DartPackageInfo = "DartPackageInfo",
    _check_dsym = "check_dsym",
)

# The upstream `code_assets` link-mode vocabulary, verbatim (see
# `code_assets/lib/src/code_assets/syntax.g.dart`). Declared here, next to the
# provider whose field carries it, so that consumers in other rule sets —
# rules_flutter builds its own bundling layer over `DartCodeAssetInfo` — share
# one definition rather than keeping a copy that can drift.
#
# `static` is deliberately absent: upstream reserves it, but neither the Dart
# VM nor the Flutter engine implements it (dart-lang/sdk#49418).
CODE_ASSET_LINK_MODES = (
    "dynamic_loading_bundle",
    "dynamic_loading_system",
    "dynamic_loading_executable",
    "dynamic_loading_process",
)

DartInfo = provider(
    doc = """Information about a Dart library's sources and transitive dependencies.

Read this directly off any target that provides it. To *build* one, call \
`dart_info()` from `//dart:utils.bzl` rather than this constructor — or \
`dart_info_no_package()` when the target ships no Dart package and provides \
`DartInfo` only to satisfy a `deps` attribute requiring one. Either takes what \
a target contributes itself and merges every dependency's closure internally, \
so a field added here needs no change in the rule sets that produce `DartInfo` \
— rules_flutter and rules_dart_proto both do. Constructing it here means \
enumerating and merging each field by hand, and a field left empty rather than \
forwarded silently discards every dependency's values.""",
    fields = {
        "packages": "tuple[DartPackageInfo]: The packages this target contributes itself, also found in `transitive_packages`. One for a library; none for a target built by `dart_info_no_package()`; several for a library over packages that depend on each other (pub allows a dependency cycle, Bazel does not), each keeping its own name and `package_root`.",
        "srcs": "list[File]: This target's own Dart sources (or its source directory), without its dependencies', whichever of its `packages` they belong to. The unit a per-library kernel compile builds.",
        "deps": "dict[Label, tuple[str]]: The targets this one depends on directly, as passed to `dart_info()` from whatever attribute or toolchain they came, each with the names of the packages it contributes (its `packages`). The modules a per-library compile builds against, and the packages it may import.",
        "indirect_deps": "list[Label]: Targets one of `deps` depends on that this target's sources import, which the layering check accepts as direct. See `dart_info()`.",
        "transitive_srcs": "depset[File]: All transitive Dart source files, including this library's own sources.",
        "transitive_src_dirs": "depset[File]: The directories (tree artifacts or source directories) among `transitive_srcs`. An action that lists a directory's files must declare it; one that only names a source by path need not declare the file, so an edit to its body does not rerun the action. Optional on providers built before it existed.",
        "transitive_resources": "depset[File]: Non-Dart files shipped inside `lib/` (see `dart_library`'s `resources`) by this library and all transitive deps. Carried beside `transitive_srcs` rather than within it because the two are routed differently: everything that stages a whole package wants both, and nothing that feeds the compiler wants these.",
        "transitive_packages": "depset[DartPackageInfo]: Package records for this library and all transitive deps.",
        "runfiles": "runfiles or None: What this library and its transitive deps need at run time (their `data`), merged into the runfiles of every `dart_binary`/`dart_test` that reaches them. None when none has any; absent from a provider built before it existed.",
        "transitive_code_asset_files": "depset[File]: The dynamic libraries of every transitive code asset. Carried separately from `transitive_packages` because a depset of providers cannot be turned back into files for runfiles.",
        "analysis_only": "struct: What the analyzer reads and the compiler does not, from `dart_info()`'s `analysis_deps` of this target and every one it reaches (Flutter's `sky_engine`, whose `_embedder.yaml` gives the analyzer `dart:ui`): `packages` (depset[DartPackageInfo]), `srcs` and `resources` (depset[File]), as `transitive_packages`, `transitive_srcs` and `transitive_resources` are for the compile closure. Whatever analyzes or generates code from source against this library stages them beside that closure. Absent from a provider built by hand, which names none.",
        "summaries": "struct: The analyzer summaries analysis against summaries (`--@rules_dart//dart:analysis_summaries`) reads, declared by `dart_info()` and built only when an analysis reads them: `transitive` (depset[File]: this target's summary and every one it depends on, what a dependent reads), `deps` (depset[File]: those of its dependencies alone, what its own files are analyzed against), `sdk` (File or None: the SDK summary a `sky_engine` it reaches makes with its `_embedder.yaml`; None for the SDK's own), `sdk_owner` (Label or None: that `sky_engine`) and `error` (str or None: why analysis against summaries cannot read them, reported by an analysis that needs them). Absent from a provider built by hand, whose dependents' analysis against summaries fails.",
    },
)

def _package_metadata_init(
        label,
        package_name,
        package_root,
        language_version,
        version = "",
        code_assets = (),
        data_assets = (),
        unreplaced_hook = "",
        link_hook = None,
        link_hook_assets = (),
        linked_code_assets = (),
        license_file = None,
        fetched_identity = None):
    # `language_version` has no default, as for `DartPackageInfo`: an absent
    # one compiles the package at the SDK's own, so omitting it and stating
    # `""` are different intentions.
    return {
        "label": label,
        "package_name": package_name,
        "package_root": package_root,
        "language_version": language_version,
        "version": version,
        "code_assets": tuple(code_assets),
        "data_assets": tuple(data_assets),
        "unreplaced_hook": unreplaced_hook,
        "link_hook": link_hook,
        "link_hook_assets": tuple(link_hook_assets),
        "linked_code_assets": tuple(linked_code_assets),
        "license_file": license_file,
        "fetched_identity": fetched_identity,
    }

DartPackageMetadataInfo, _raw_package_metadata_info = provider(
    init = _package_metadata_init,
    doc = """A Dart package's own facts, declared once: the Bazel stand-in for its \
`pubspec.yaml`, made by `dart_package_metadata`.

Distinct from `DartPackageInfo`, which is a *record of a package in the build \
graph*, accumulated by `dart_info()` and carried in depsets. This is the \
*declaration* every target of the package names with `package`, so a fact is \
stated in one place and every record of the package carries it, whichever of \
its targets a program reaches. Build a record from it with \
`package_info_from_metadata()`.

Its location is the package root, as a pubspec's directory is: an executable \
naming it belongs to the package wherever its own BUILD file sits.

Deliberately a leaf: it carries no `DartInfo`, so a `dart_package_metadata` \
cannot be mistaken for a dependency. `attr.label(providers = ...)` is \
require-only, and a target providing `DartInfo` would make \
`dart_library(deps = [":pkg"])` legal with nothing to say about it.

A codegen rule returns the declaration it was built for, or, when it names \
none, one with only the package name (`label` `None`), so the library \
collecting its output can check that both name the same package. Every field \
but `label`, `package_name`, `package_root` and `language_version` may be \
left out, and is then empty.""",
    fields = {
        "label": "Label or None: The `dart_package_metadata` target. `None` on the provider a codegen rule naming no declaration returns.",
        "package_name": "str: The Dart package name used in `package:` imports. Required.",
        "package_root": "str: The package root's short_path: the directory of the declaring BUILD file, which is at the root. Empty for the main repository's root.",
        "language_version": "str: Dart language version implied by the package's `environment.sdk` constraint, in `<major>.<minor>` form. Empty when the package states none.",
        "version": "str: The package's own resolved version; empty when unknown, as for a hand-written package.",
        "code_assets": "tuple[DartCodeAssetInfo]: Native code assets the package owns.",
        "data_assets": "tuple[struct]: Data assets the package owns, each as `DartDataAssetInfo.assets` holds one.",
        "unreplaced_hook": "str: `hook/build.dart` when the package has a build hook and no `code_assets` or `data_assets` replace it; empty otherwise.",
        "link_hook": "File or None: The package's `hook/link.dart`.",
        "link_hook_assets": "tuple[str]: The ids of the data assets `link_hook` promises to emit in every program.",
        "linked_code_assets": "tuple[DartLinkedCodeAssetInfo]: Native code the package links into each program.",
        "license_file": "File or None: The package's license text.",
        "fetched_identity": "struct or None: What a fetcher fetched the package as, or `None` for a package built in the workspace. See `DartPackageInfo.fetched_identity`.",
    },
)

DartPackageInfo = _DartPackageInfo

DartAnalyzableInfo = provider(
    doc = """An executable target's analyzable closure: everything \
the `dart_analyze` aspect needs to stage a project around its entrypoint.

Provided by executable rules — `dart_binary`, `dart_test`, `dart_js_binary`, \
`dart_wasm_binary` here, and downstream by rules whose target is an executable \
that *also* contributes a package (a `flutter_test` whose `srcs` are its own \
package's `lib/` files). The executables here contribute one too when they \
name a `package`. A library needs nothing extra: for it `DartInfo` *is* \
the analyzable closure, and the aspect accepts either provider, which is what \
keeps `dart_proto_library` analyzable without adopting anything. The aspect \
checks a target's own files: its `DefaultInfo` `.dart` files (a library's \
sources), its nested `DartInfo.srcs` and this provider's `entry_srcs`.

The separation is what makes an entrypoint analyzable without making it a valid \
dependency. Every `deps` attribute in this rule set and downstream ones gates on \
`providers = [DartInfo]`, so an executable returning `DartInfo` would make \
`dart_library(deps = [":some_binary"])` legal — and Bazel has no way to express \
"provides it but is not a dep", `attr.label(providers = ...)` being require-only. \
A distinct outer provider that *nests* the `DartInfo` says the same thing \
structurally: consumable by whoever asks for it, invisible to whoever asks for \
`DartInfo`.

Build one with either constructor in `//dart:utils.bzl`, never by hand. \
`dart_analyzable_info()` takes the rule's `label` and `dart_info()`'s `packages`, \
`deps`, `srcs` and `resources`, and builds the nested `DartInfo` as `dart_info()` \
does, less a summary of its own, for a target whose sources *are* packages: without their \
records its own `package:<self>/…` imports resolve against nothing and every \
one of them reports `uri_does_not_exist`. `dart_analyzable_info_no_package()` \
takes `dart_info_no_package()`'s and builds it through that, for an entrypoint \
that contributes no package — under pub it belongs to the root package but sits \
outside its `lib/`.""",
    fields = {
        "dart_info": "DartInfo: the dependency closure, as the `dart_analyzable_info*()` constructors build it — package-less, or carrying this target's own package records. Its `srcs` are the target's own `lib/` files, which a target's `DefaultInfo` (a web bundle, a test executable) need not list.",
        "entry_srcs": "depset[File]: the target's own sources that belong to no package's `lib/` — its `main`, a `test/` entrypoint — and which therefore no `DartPackageInfo` can name. Sources that *are* a package's `lib/` files ride the nested `DartInfo` instead.",
    },
)

DartPackageConfigInfo = provider(
    doc = "A generated `package_config.json` file that maps `package:` URIs to source locations.",
    fields = {
        "file": "File: The generated package_config.json.",
    },
)

DartCompileInfo = provider(
    doc = "Information about a compiled Dart output.",
    fields = {
        "executable": "File: The compiled output file.",
        "compile_mode": "str: The compilation mode used (`exe`, `aot-snapshot` or `kernel`).",
    },
)

DartCodeAssetInfo = _DartCodeAssetInfo

def _link_inputs_init(library, inputs = None, gone = False):
    if type(library) != "File":
        fail("DartLinkInputsInfo: `library` must be a File, got %s." % type(library))
    if type(gone) != "bool":
        fail("DartLinkInputsInfo: `gone` must be a bool, got %s." % type(gone))
    if inputs != None and type(inputs) != "depset":
        fail("DartLinkInputsInfo: `inputs` must be a depset of Files, got %s." % type(inputs))

    # What the library was linked from is either known or gone.
    if gone and inputs != None:
        fail("DartLinkInputsInfo: states both `inputs` and `gone`. Pass `inputs` when the files exist, and `gone = True` when they do not.")
    if not gone and inputs == None:
        fail("DartLinkInputsInfo: states neither `inputs` nor `gone`. Pass `inputs`, or `gone = True` when what the library was linked from no longer exists.")
    return {"library": library, "inputs": inputs, "gone": gone}

DartLinkInputsInfo, _raw_link_inputs_info = provider(
    init = _link_inputs_init,
    doc = """What a dynamic library a rule produces was linked from, stated by \
that rule.

`dart_code_asset` finds this itself when its `file` is the target that linked \
the library with a C++ toolchain. A rule returns this provider when that cannot \
work: it copies or renames a library, and forwards the inputs of the original, \
or it links with an action of its own. `dart_code_asset` prefers it to what it \
would find, carries `inputs` as `DartCodeAssetInfo.link_inputs`, and fails if \
`library` is not the library it binds.

A rule whose action links and then deletes the objects, or that copies a \
library whose objects are gone, passes `gone = True` and no `inputs`: \
`DartCodeAssetInfo.link_inputs` stays `None` and `link_inputs_gone` is `True`.""",
    fields = {
        "library": "File: The library this describes, the one the target provides.",
        "inputs": "depset[File] or None: What `library` was linked from: at least every object file and static archive of the link. Empty for a library linked from nothing Bazel knows. `None` when `gone` is `True`.",
        "gone": "bool: That what `library` was linked from existed and no longer does, because the action that linked it deleted it. Then `inputs` is `None`; `dart_code_asset` carries it as `DartCodeAssetInfo.link_inputs_gone`.",
    },
)

def _dsym_init(library, dsym):
    if type(library) != "File":
        fail("DartDsymInfo: `library` must be a File, got %s." % type(library))
    if type(dsym) != "File":
        fail("DartDsymInfo: `dsym` must be a File, got %s." % type(dsym))
    _check_dsym("DartDsymInfo", dsym)
    return {"library": library, "dsym": dsym}

DartDsymInfo, _raw_dsym_info = provider(
    init = _dsym_init,
    doc = """The dSYM of a dynamic library a rule produces, stated by that rule.

`dart_code_asset` finds a dSYM itself when the action that wrote its `file` \
wrote the dSYM too. A rule returns this provider when that cannot work: it \
copies, renames or strips a library and forwards the dSYM of the original, which \
still describes it because those keep the library's UUID, or a separate action \
makes the dSYM. `dart_code_asset` prefers it to what it would find, carries \
`dsym` as `DartCodeAssetInfo.dsym`, and fails if `library` is not the library \
it binds.""",
    fields = {
        "library": "File: The library this describes, the one the target provides.",
        "dsym": "File: The library's `.dSYM` directory.",
    },
)

DartRecordedUsesInfo = provider(
    doc = """The uses of `@RecordUse` definitions the compiler recorded while \
building an executable: which annotated classes were instantiated with which \
constant fields, which annotated static methods were called with which \
constant arguments.

Provided by a `dart_binary` with `record_use = True`, and read by \
`dart_program_assets`, which links the program over them: it hands the file to \
each package's `hook/link.dart` as `LinkInput.recordedUses`. The file is the \
JSON the Dart compiler writes, unchanged.""",
    fields = {
        "file": "File: The recorded-uses JSON.",
        "kind": "str: `aot` when the compiler recorded the uses — the `exe` and `aot-snapshot` modes, whose tree-shaking is what makes the set of uses known — or `empty` for the `kernel` mode, which records nothing; their file is the empty JSON object the compiler writes when there is nothing to record.",
        "package": "Label or None: the `dart_package_metadata` of the program's own package (its `package`), which the program's assets must name too.",
        "package_files": "list[File]: The program's own files under its package's `lib/`, which that package's link hook may import.",
    },
)

DartDataAssetInfo = _DartDataAssetInfo

DartLinkedCodeAssetInfo = _DartLinkedCodeAssetInfo

DartProgramAssetsInfo = provider(
    doc = """The assets one program ships: the data and code assets of its packages, \
after their link hooks when the program is linked.

What a package declares is a fact of the package, the same in every program; \
what a program ships is the result of one operation over the program, its \
packages and whether it is linked, which `dart_program_assets` and \
`dart_program_assets_actions()` perform. A bundler, `dart_binary` and \
`dart_test` all take what they ship from it, so no two of them can disagree.

Read it through the helpers in `//dart:utils.bzl`, not field by field: \
`program_assets_action_args()` hands an action every asset in one param file, \
which `ProgramAssets.read` (`@rules_dart//dart/program_assets`) reads into \
what ships, `link_outputs` applied; `program_kernel_code_assets()` is what a \
kernel of the program maps; `program_asset_file()` is one asset by id at \
analysis time. A consumer reading `data_assets` and `code_assets` alone misses \
what the link hooks emit.

The same shape whether or not the program is linked; unlinked, \
`link_outputs` is empty.""",
    fields = {
        "data_assets": "dict[str, File]: The data assets that ship and are known at analysis time, by id: those of packages without a link hook, and the ids each hook promises in its package's `link_hook_assets`.",
        "code_assets": "dict[str, DartCodeAssetInfo]: The code assets that ship and are known at analysis time, by id: those of packages without a link hook, every package's `linked_code_assets` (linked for this program), and the program's own.",
        "link_outputs": "tuple[struct]: One per package whose link hook ran, sorted by package: `package` (its name); `data_assets` (a directory holding each data asset the hook emitted, other than the ones it promises, at its name); `code_assets` (dict[str, DartCodeAssetInfo]: the package's code assets, which the hook chose among, by id); `code_selection` (a File naming the ids of those it kept, one per line, or `None` when it had none to choose among). Empty when the program is not linked.",
    },
)

DartAnalysisOptionsInfo = provider(
    doc = """An `analysis_options.yaml` together with the packages its \
`include:` directives resolve against.

A shared lint ruleset is published as a pub package and pulled in by \
`package:` URI, which the analyzer resolves through the staged project's \
`package_config.json`. So an options file can carry package dependencies, and \
the only alternative — adding the ruleset to the analyzed library's own `deps` \
— leaks a lint-only package into that library's `DartInfo`, and from there \
into every binary and test downstream of it.

Produced by `dart_analysis_options` and consumed by `dart_analysis_config` \
(for the `dart_analyze` aspect), which stages these packages for options resolution alone: \
they are resolvable from the project, never themselves analyzed, and never \
merged into the analyzed target's provider.""",
    fields = {
        "file": "File: The `analysis_options.yaml`.",
        "packages": "list[DartPackageInfo]: Package records for every package the includes may reference.",
        "transitive_srcs": "depset[File]: Dart sources of those packages.",
        "transitive_resources": "depset[File]: Non-Dart `lib/` files of those packages — where a published ruleset's yaml actually lives.",
    },
)

DartKernelSdkInfo = provider(
    doc = """The compiler and platform one kernel target compiles with: for \
`dart_module_aspect`, and for `dart_whole_program_kernel_action`.

A kernel is only valid for the platform it was compiled against, so the VM \
(rules_dart) and Flutter (rules_flutter) each supply one of these. Everything \
that differs between the two is here; the compiles are otherwise the same \
code. A rule set or a user with a Dart SDK or engine of their own (a fork, a \
local build) fills it from that SDK's files, typically from the toolchain \
that SDK is registered as, so nothing about which SDK compiles is fixed in \
rules_dart.

A platform has one platform `.dill` per kind of runtime it runs on: the VM \
has a debug runtime (what `dart run` starts) and a product one, Flutter a \
debug, a profile and a release one. `runtimes` names each, and a compile asks for one by its name.""",
    fields = {
        "target": "str: The front end's target name (`vm`, `flutter`).",
        "aot_runtime": "File: The `dartaotruntime` that runs the snapshots.",
        "kernel_worker": "File or None: `kernel_worker_aot.dart.snapshot`, which compiles modules. None for a platform that compiles whole programs only.",
        "frontend_server": "File: `frontend_server_aot.dart.snapshot`, which compiles an executable's entrypoint and whole programs.",
        "runtimes": "dict[str, struct]: The kinds of runtime a kernel can be compiled for, by name (`debug` and `product` for the VM), each made by `dart_kernel_runtime()`: the platform `.dill` a kernel for that runtime compiles against, in whose directory the front end finds the SDK; the environment declarations that runtime fixes, e.g. `dart.vm.product=true`; and the front-end flags a whole-program compile for it takes.",
        "module_runtime": "str: The entry of `runtimes` a test compiles for, as `dart test` runs it: its modules and the entrypoint linked with them, and its whole program when it is compiled as one.",
        "libraries_spec": "File or None: The `libraries.json` that lists the `dart:` libraries `target` provides, which modules are split by. None for a platform that compiles whole programs only.",
        "libraries_target": "str: The entry in `libraries_spec` to read (its `include` entries are followed).",
        "tool_files": "depset[File]: What the tools read at run time beyond the files named above; the actions take nothing else of the SDK. Empty for the VM, whose front end reads only its snapshot, its runtime and the platform.",
        "outline_tool": "FilesToRunProvider or None: Writes the outlines dependents compile against (`outline_tool [--load <dill>]... [--module <dill> --outline <dill>]...`, or the same in an `@paramsfile`, one per line), run by the module action. It must be built on the `pkg/kernel` of the same SDK as `kernel_worker`, whose kernel format alone it reads: a `dart_kernel_source` repository's `:outline_tool` for a released Dart SDK. None, or unset, compiles them against full modules.",
    },
)

DartModuleInfo = provider(
    doc = """A target's compiled kernel modules and those of everything it \
depends on, from `dart_module_aspect`.

A target's sources are split as Dart's own modular build splits a package — \
one module per strongly connected component of their imports — and compiled into a directory of `.dill`s beside a \
`<directory>.json` manifest naming each module's libraries, its imports, and \
whether it compiled. An executable compiles its entrypoint against, and links, \
only the modules it reaches.

Modules compile against their dependencies' `outlines`, which an edit inside a \
function body leaves unchanged; only the link reads the full `modules`.""",
    fields = {
        "modules": "depset[File]: This target's module directory and every dependency's, dependencies first.",
        "outlines": "depset[File]: What dependents compile against, one directory per directory in `modules`, with the same files: `<directory>.outlines`, the modules without their function bodies, when the kernel SDK has an `outline_tool`; else the module directories themselves.",
        "manifests": "depset[File]: The `<directory>.json` manifest of each directory in `modules`.",
        "exported": "dict[Label, Target]: On a target that is not a library (a toolchain), the libraries it holds, for a library that names one in `DartInfo.deps`. Empty on a library.",
        "defines": "list[str]: The environment declarations (`KEY=VALUE`) of this target's configuration, which its modules were compiled in, the platform's aside. An executable's entrypoint must be compiled in the same.",
    },
)

DartSummaryAnalyzerInfo = provider(
    doc = """The summary analyzer and the summary of the SDK it analyzes against, or \
`enabled = False` with `--@rules_dart//dart:analysis_summaries` off.

`@rules_dart//dart/private:summary_analyzer` provides it, for a rule set that \
analyzes a target against `DartInfo.summaries` with its own aspect.""",
    fields = {
        "enabled": "bool: Whether analysis runs against summaries.",
        "error": "str or None: Why no summary analyzer is available, reported by an analysis that needs one.",
        "tool": "FilesToRunProvider: The summary analyzer.",
        "sdk_summary": "File: The SDK's summary.",
        "version": "str: The version of the SDK.",
    },
)

DartImportCheckInfo = provider(
    doc = """The import checks of a target and everything it depends on, from \
`dart_import_check_aspect`.

Each library of this repository is checked once — its imports against its \
own `deps` (strict deps, files of its own package, and, unless the \
`dart_layering_check` feature is off, layering) — by a validation action \
that compiles nothing. An executable puts `stamps` in its `_validation` output \
group, so building it runs every check its libraries need.""",
    fields = {
        "stamps": "depset[File]: The check results of this target and its dependencies.",
        "exported": "dict[Label, Target]: On a target that is not a library (a toolchain), the libraries it holds, for a library that names one in `DartInfo.deps`. Empty on a library.",
    },
)

DartUsedWithoutImportInfo = provider(
    doc = """Marks a target that a dependent may list in `deps` without importing \
any of its libraries.

Depending on such a target does something an import does not show: a Flutter \
plugin is registered with the app by native code, so the library that brings \
it into the app need not import it. The rule that builds the target returns \
this, and the unused-dependency check (`dart_unused_deps`, see \
`dart_import_check.bzl`) does not report it, wherever it is a dependency. It \
says nothing about which dependent needs the target.""",
    fields = {},
)
