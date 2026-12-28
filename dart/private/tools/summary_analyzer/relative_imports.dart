// The linter's `prefer_relative_imports`, for a package split across targets.
import 'package:analyzer/analysis_rule/rule_context.dart';
import 'package:analyzer/analysis_rule/rule_visitor_registry.dart';
import 'package:analyzer/dart/ast/ast.dart';
import 'package:analyzer/dart/ast/visitor.dart';
import 'package:analyzer/dart/element/element.dart';
import 'package:analyzer/src/summary/package_bundle_reader.dart';
import 'package:analyzer/utilities/extensions/uri.dart';
import 'package:linter/src/rules/prefer_relative_imports.dart';

/// `prefer_relative_imports` that also fires for a library read from a
/// summary.
///
/// The linter's own rule asks whether the imported file is under the
/// package's root. A library from a summary has no file, only its URI, so
/// that rule never fires for one. Its URI is enough: both libraries are in
/// the `lib/` of the package it names. Reported by the rule itself, the
/// diagnostic follows `// ignore:` comments and the options' severities as
/// any other.
class PreferRelativeImportsAcrossTargets extends PreferRelativeImports {
  @override
  void registerNodeProcessors(
    RuleVisitorRegistry registry,
    RuleContext context,
  ) {
    super.registerNodeProcessors(registry, context);
    final library = context.libraryElement;
    if (!context.isInLibDir || library == null) return;
    registry.addImportDirective(this, _Visitor(this, library.uri));
  }
}

class _Visitor extends SimpleAstVisitor<void> {
  _Visitor(this._rule, this._library);

  final PreferRelativeImportsAcrossTargets _rule;
  final Uri _library;

  @override
  void visitImportDirective(ImportDirective node) {
    final imported = node.libraryImport?.uri;
    if (imported is DirectiveUriWithSource &&
        imported.source is InSummarySource &&
        imported.relativeUri.isSamePackageAs(_library)) {
      _rule.reportAtNode(node.uri);
    }
  }
}
