"""Rules for building, testing, and analyzing Dart code.

Load this file from your BUILD files to access the following rules:

- `dart_library`: Collects Dart sources and propagates dependency information. Does not compile.
- `dart_package_metadata`: Declares a Dart package's facts once (the Bazel stand-in for its `pubspec.yaml`); every target of the package names it with `package`.
- `dart_package_cycle`: Packages that import each other, built as one library from a `dart_package_member` of each.
- `dart_binary`: Compiles a Dart application (`exe`, `aot-snapshot` or `kernel`).
- `dart_test`: Runs a Dart test file using the Dart VM.
- `dart_analysis_options`: An `analysis_options.yaml` plus the packages its `include:` directives resolve against.
- `dart_analysis_config`: Lists every `dart_analysis_options` for the `dart_analyze` aspect (`//dart:analyze.bzl`), which runs the analyzer and the `dart format` check under `bazel test`.
- `dart_analysis_test`: Runs the `dart_analyze` aspect's checks on named targets `bazel test //...` cannot reach (tagged `manual`, fixtures).
- `dart_js_binary`: Compiles a Dart web application to JavaScript.
- `dart_wasm_binary`: Compiles a Dart web application to WebAssembly.
- `dart_codegen`: Runs a Dart code generator on source files, producing generated .dart outputs.
- `dart_aggregate_codegen`: Runs a package-level aggregate code generator over all sources.
- `dart_sqlcodegen`: Like `dart_codegen` but accepts non-Dart inputs (e.g. `.drift` files).
- `dart_code_asset`: Binds a Bazel-built native dynamic library to a Dart code-asset id, for use in `dart_test`/`dart_binary` `code_assets`.
- `dart_data_asset`: Binds a file to a Dart data-asset id, for the `data_assets` of a `dart_package_metadata`.
- `dart_linked_code_asset`: Native code a package links into each program, exporting the symbols the program's recorded uses reach, for the `linked_code_assets` of a `dart_package_metadata`.
- `dart_program_assets`: The assets a program ships, after its packages' `hook/link.dart` over a `dart_binary`'s recorded uses when linked.
"""

load("//dart:providers.bzl", _DartCodeAssetInfo = "DartCodeAssetInfo", _DartDataAssetInfo = "DartDataAssetInfo")
load("//dart/private:dart_aggregate_codegen.bzl", _dart_aggregate_codegen = "dart_aggregate_codegen")
load("//dart/private:dart_analysis_config.bzl", _dart_analysis_config = "dart_analysis_config")
load("//dart/private:dart_analysis_options.bzl", _dart_analysis_options = "dart_analysis_options")
load("//dart/private:dart_analysis_test.bzl", _dart_analysis_test = "dart_analysis_test")
load("//dart/private:dart_binary.bzl", _dart_binary = "dart_binary")
load("//dart/private:dart_code_asset.bzl", _dart_code_asset = "dart_code_asset")
load("//dart/private:dart_codegen.bzl", _dart_codegen = "dart_codegen")
load("//dart/private:dart_data_asset.bzl", _dart_data_asset = "dart_data_asset")
load("//dart/private:dart_library.bzl", _dart_library = "dart_library")
load("//dart/private:dart_linked_code_asset.bzl", _dart_linked_code_asset = "dart_linked_code_asset")
load("//dart/private:dart_package_cycle.bzl", _dart_package_cycle = "dart_package_cycle", _dart_package_member = "dart_package_member")
load("//dart/private:dart_package_metadata.bzl", _dart_package_metadata = "dart_package_metadata")
load("//dart/private:dart_sqlcodegen.bzl", _dart_sqlcodegen = "dart_sqlcodegen")
load("//dart/private:dart_test.bzl", _dart_test = "dart_test")
load("//dart/private:dart_web_application.bzl", _dart_js_binary = "dart_js_binary", _dart_wasm_binary = "dart_wasm_binary")
load("//dart/private:program_assets.bzl", _dart_program_assets = "dart_program_assets")

dart_library = _dart_library
dart_package_metadata = _dart_package_metadata
dart_package_member = _dart_package_member
dart_package_cycle = _dart_package_cycle
dart_binary = _dart_binary
dart_test = _dart_test
dart_analysis_options = _dart_analysis_options
dart_analysis_config = _dart_analysis_config
dart_analysis_test = _dart_analysis_test
dart_js_binary = _dart_js_binary
dart_wasm_binary = _dart_wasm_binary
dart_codegen = _dart_codegen
dart_aggregate_codegen = _dart_aggregate_codegen
dart_sqlcodegen = _dart_sqlcodegen
dart_code_asset = _dart_code_asset
dart_data_asset = _dart_data_asset
dart_linked_code_asset = _dart_linked_code_asset
dart_program_assets = _dart_program_assets
DartCodeAssetInfo = _DartCodeAssetInfo
DartDataAssetInfo = _DartDataAssetInfo
