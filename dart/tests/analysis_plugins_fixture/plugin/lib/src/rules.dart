import 'package:analyzer/analysis_rule/analysis_rule.dart';
import 'package:analyzer/analysis_rule/rule_context.dart';
import 'package:analyzer/analysis_rule/rule_visitor_registry.dart';
import 'package:analyzer/dart/ast/ast.dart';
import 'package:analyzer/dart/ast/visitor.dart';
import 'package:analyzer/error/error.dart';

/// Reports each `await`: a warning, on unless the options turn it off.
class NoAwait extends AnalysisRule {
  /// What it reports.
  static const code = LintCode(
    'no_await',
    'No await expressions.',
    correctionMessage: "Try removing the 'await'.",
    severity: DiagnosticSeverity.WARNING,
  );

  /// The rule.
  NoAwait() : super(name: 'no_await', description: 'Reports awaits.');

  @override
  LintCode get diagnosticCode => code;

  @override
  void registerNodeProcessors(
    RuleVisitorRegistry registry,
    RuleContext context,
  ) {
    registry.addAwaitExpression(this, _Visitor(this));
  }
}

/// Reports each class whose name starts with `Bad`: a lint, off unless the
/// options turn it on.
class NoBadNames extends AnalysisRule {
  /// What it reports.
  static const code = LintCode(
    'no_bad_names',
    "The class '{0}' starts with 'Bad'.",
  );

  /// The rule.
  NoBadNames()
    : super(name: 'no_bad_names', description: 'Reports bad class names.');

  @override
  LintCode get diagnosticCode => code;

  @override
  void registerNodeProcessors(
    RuleVisitorRegistry registry,
    RuleContext context,
  ) {
    registry.addClassDeclaration(this, _Visitor(this));
  }
}

/// Reports each class whose name starts with `Stray` under a code it does not
/// declare: a warning rule, on unless the options turn it off.
class NoStrays extends MultiAnalysisRule {
  /// What it declares it reports.
  static const declared = LintCode('no_strays', 'Never reported.');

  /// What it reports.
  static const undeclared = LintCode(
    'stray_class',
    "The class '{0}' starts with 'Stray'.",
    severity: DiagnosticSeverity.ERROR,
  );

  /// The rule.
  NoStrays()
    : super(name: 'no_strays', description: 'Reports stray class names.');

  @override
  List<DiagnosticCode> get diagnosticCodes => [declared];

  @override
  void registerNodeProcessors(
    RuleVisitorRegistry registry,
    RuleContext context,
  ) {
    registry.addClassDeclaration(this, _StrayVisitor(this));
  }
}

class _StrayVisitor extends SimpleAstVisitor<void> {
  _StrayVisitor(this.rule);

  final MultiAnalysisRule rule;

  @override
  void visitClassDeclaration(ClassDeclaration node) {
    final name = node.namePart.typeName;
    if (name.lexeme.startsWith('Stray')) {
      rule.reportAtToken(
        name,
        diagnosticCode: NoStrays.undeclared,
        arguments: [name.lexeme],
      );
    }
  }
}

class _Visitor extends SimpleAstVisitor<void> {
  _Visitor(this.rule);

  final AnalysisRule rule;

  @override
  void visitAwaitExpression(AwaitExpression node) => rule.reportAtNode(node);

  @override
  void visitClassDeclaration(ClassDeclaration node) {
    final name = node.namePart.typeName;
    if (name.lexeme.startsWith('Bad')) {
      rule.reportAtToken(name, arguments: [name.lexeme]);
    }
  }
}
