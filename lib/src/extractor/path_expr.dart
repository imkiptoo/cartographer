import 'package:analyzer/dart/ast/ast.dart';
import 'package:analyzer/dart/ast/visitor.dart';

/// Stands in for a part of a location that is only known at runtime, such as
/// the `$id` in `'/orders/$id'`.
const pathWildcard = '\u0000';

/// A string-valued expression reduced to what can be known without running
/// the app: literal text, references to named constants and functions,
/// alternatives, and holes for runtime values.
sealed class PathExpr {
  const PathExpr();
}

class PathLiteral extends PathExpr {
  const PathLiteral(this.value);
  final String value;
}

class PathUnknown extends PathExpr {
  const PathUnknown();
}

class PathConcat extends PathExpr {
  const PathConcat(this.parts);
  final List<PathExpr> parts;
}

class PathChoice extends PathExpr {
  const PathChoice(this.options);
  final List<PathExpr> options;
}

/// A reference to a variable, getter, or function declared in the project,
/// e.g. `Routes.home` or `Routes.order(id)`.
class PathRef extends PathExpr {
  const PathRef({
    required this.name,
    required this.file,
    this.qualifier,
    this.scope,
  });

  final String name;

  /// The file the reference appears in, for resolving private names.
  final String file;

  /// `Routes` in `Routes.home`; null for a bare name.
  final String? qualifier;

  /// The class the reference appears in, so a bare name can refer to a
  /// sibling member.
  final String? scope;
}

/// Project-wide index of declarations whose value may be (part of) a route
/// path: `final`/`const` variables and fields, getters, and functions.
class StringDeclarations {
  final Map<String, List<PathExpr>> _byKey = {};

  static String memberKey(String container, String name) => '$container.$name';

  static String topLevelKey(String name, String file) =>
      name.startsWith('_') ? '$file|$name' : name;

  void add(String key, PathExpr value) {
    (_byKey[key] ??= []).add(value);
  }

  void addAll(StringDeclarations other) {
    other._byKey.forEach((key, values) {
      (_byKey[key] ??= []).addAll(values);
    });
  }

  /// The key [ref] resolves to, or null when nothing (or more than one
  /// thing) is declared under that name.
  String? keyFor(PathRef ref) {
    final candidates = ref.qualifier != null
        ? [memberKey(ref.qualifier!, ref.name)]
        : [
            if (ref.scope != null) memberKey(ref.scope!, ref.name),
            topLevelKey(ref.name, ref.file),
          ];
    for (final key in candidates) {
      final found = _byKey[key];
      if (found == null) continue;
      return found.length == 1 ? key : null;
    }
    return null;
  }

  /// Every string [expr] can evaluate to. Parts that depend on runtime
  /// values come back as [pathWildcard].
  Set<String> evaluate(PathExpr expr) => _evaluate(expr, <String>{});

  static const _maxAlternatives = 64;

  Set<String> _evaluate(PathExpr expr, Set<String> visiting) {
    switch (expr) {
      case PathLiteral(:final value):
        return {value};
      case PathUnknown():
        return {pathWildcard};
      case PathChoice(:final options):
        final out = <String>{};
        for (final option in options) {
          out.addAll(_evaluate(option, visiting));
        }
        return out.length > _maxAlternatives ? {pathWildcard} : out;
      case PathConcat(:final parts):
        var out = <String>{''};
        for (final part in parts) {
          final values = _evaluate(part, visiting);
          final next = <String>{};
          for (final prefix in out) {
            for (final value in values) {
              next.add(_collapse(prefix + value));
            }
          }
          if (next.length > _maxAlternatives) return {pathWildcard};
          out = next;
        }
        return out;
      case PathRef():
        final key = keyFor(expr);
        if (key == null || !visiting.add(key)) return {pathWildcard};
        final result = _evaluate(_byKey[key]!.single, visiting);
        visiting.remove(key);
        return result;
    }
  }

  static String _collapse(String value) =>
      value.replaceAll(RegExp('$pathWildcard+'), pathWildcard);
}

/// Turns an expression into a [PathExpr].
///
/// Purely syntactic, so it works whether or not the project's dependencies
/// resolve. Local `final` variables are followed to their initializer;
/// parameters and anything else only known at runtime become [PathUnknown].
class PathExprBuilder {
  PathExprBuilder({required this.file});

  final String file;

  static const _maxDepth = 12;

  PathExpr build(Expression expr) => _build(expr, 0);

  PathExpr _build(Expression expr, int depth) {
    if (depth > _maxDepth) return const PathUnknown();
    PathExpr next(Expression e) => _build(e, depth + 1);

    if (expr is SimpleStringLiteral) return PathLiteral(expr.value);
    if (expr is AdjacentStrings) {
      return PathConcat([for (final s in expr.strings) next(s)]);
    }
    if (expr is StringInterpolation) {
      return PathConcat([
        for (final element in expr.elements)
          if (element is InterpolationString)
            PathLiteral(element.value)
          else if (element is InterpolationExpression)
            next(element.expression),
      ]);
    }
    if (expr is ParenthesizedExpression) return next(expr.expression);
    if (expr is AsExpression) return next(expr.expression);
    if (expr is PostfixExpression && expr.operator.lexeme == '!') {
      return next(expr.operand);
    }
    if (expr is ConditionalExpression) {
      return PathChoice([next(expr.thenExpression), next(expr.elseExpression)]);
    }
    if (expr is BinaryExpression) {
      final op = expr.operator.lexeme;
      if (op == '??') {
        return PathChoice([next(expr.leftOperand), next(expr.rightOperand)]);
      }
      if (op == '+') {
        return PathConcat([next(expr.leftOperand), next(expr.rightOperand)]);
      }
      return const PathUnknown();
    }
    if (expr is SwitchExpression) {
      return PathChoice([for (final c in expr.cases) next(c.expression)]);
    }
    if (expr is SimpleIdentifier) return _identifier(expr, depth);
    if (expr is PrefixedIdentifier) {
      return _ref(expr.identifier.name, qualifier: expr.prefix.name, at: expr);
    }
    if (expr is PropertyAccess) {
      final qualifier = _lastName(expr.target);
      if (qualifier == null) return const PathUnknown();
      return _ref(expr.propertyName.name, qualifier: qualifier, at: expr);
    }
    if (expr is InstanceCreationExpression) {
      if (expr.constructorName.type.name.lexeme == 'Uri') {
        return _uri(expr.argumentList, depth);
      }
      return const PathUnknown();
    }
    if (expr is MethodInvocation) return _invocation(expr, depth);
    return const PathUnknown();
  }

  PathExpr _invocation(MethodInvocation expr, int depth) {
    final name = expr.methodName.name;
    final target = expr.target;
    final args = expr.argumentList.arguments;
    if (target == null) {
      // `Uri(path: ...)` parses as a plain call when unresolved.
      if (name == 'Uri') return _uri(expr.argumentList, depth);
      return _ref(name, at: expr);
    }
    if (name == 'toString' && args.isEmpty) return _build(target, depth + 1);
    final qualifier = _lastName(target);
    if (qualifier == 'Uri' && name == 'parse' && args.length == 1) {
      return _build(args.first.argumentExpression, depth + 1);
    }
    if (qualifier == null) return const PathUnknown();
    return _ref(name, qualifier: qualifier, at: expr);
  }

  /// `Uri(path: x, queryParameters: ...)` → `x`. The query never decides
  /// which route matches.
  PathExpr _uri(ArgumentList args, int depth) {
    for (final arg in args.arguments) {
      if (arg is NamedArgument && arg.name.lexeme == 'path') {
        return _build(arg.argumentExpression, depth + 1);
      }
    }
    return const PathUnknown();
  }

  String? _lastName(Expression? target) {
    if (target is SimpleIdentifier) return target.name;
    if (target is PrefixedIdentifier) return target.identifier.name;
    if (target is PropertyAccess) return target.propertyName.name;
    return null;
  }

  PathExpr _ref(String name, {String? qualifier, required AstNode at}) {
    return PathRef(
      name: name,
      file: file,
      qualifier: qualifier,
      scope: qualifier == null ? _enclosingContainer(at) : null,
    );
  }

  /// A bare name: a parameter (unknown), a local variable (follow its
  /// initializer when it can't be reassigned), or a declaration to look up.
  PathExpr _identifier(SimpleIdentifier id, int depth) {
    final name = id.name;
    for (var node = id.parent; node != null; node = node.parent) {
      if (node is Block) {
        for (final statement in node.statements) {
          if (statement.end > id.offset) break;
          if (statement is! VariableDeclarationStatement) continue;
          final list = statement.variables;
          for (final variable in list.variables) {
            if (variable.name.lexeme != name) continue;
            final init = variable.initializer;
            if (init == null || !(list.isFinal || list.isConst)) {
              return const PathUnknown();
            }
            return _build(init, depth + 1);
          }
        }
      }
      final parameters = switch (node) {
        FunctionExpression() => node.parameters,
        MethodDeclaration() => node.parameters,
        ConstructorDeclaration() => node.parameters,
        _ => null,
      };
      if (parameters != null &&
          parameters.parameters.any((p) => p.name?.lexeme == name)) {
        return const PathUnknown();
      }
    }
    return _ref(name, at: id);
  }

  String? _enclosingContainer(AstNode node) {
    for (AstNode? n = node; n != null; n = n.parent) {
      if (n is ClassDeclaration) return n.namePart.typeName.lexeme;
      if (n is EnumDeclaration) return n.namePart.typeName.lexeme;
      if (n is MixinDeclaration) return n.name.lexeme;
      if (n is ExtensionDeclaration) return n.name?.lexeme;
    }
    return null;
  }
}

/// First-pass visitor: indexes every declaration that could hold or build a
/// route path, so `Routes.home` and `Routes.order(id)` can be read back at
/// their call sites.
class StringDeclarationVisitor extends RecursiveAstVisitor<void> {
  StringDeclarationVisitor({required this.file})
      : _builder = PathExprBuilder(file: file);

  final String file;
  final PathExprBuilder _builder;
  final StringDeclarations declarations = StringDeclarations();

  final List<String> _containers = [];

  void _within(String? name, void Function() visit) {
    _containers.add(name ?? '');
    visit();
    _containers.removeLast();
  }

  @override
  void visitClassDeclaration(ClassDeclaration node) => _within(
      node.namePart.typeName.lexeme, () => super.visitClassDeclaration(node));

  @override
  void visitEnumDeclaration(EnumDeclaration node) => _within(
      node.namePart.typeName.lexeme, () => super.visitEnumDeclaration(node));

  @override
  void visitMixinDeclaration(MixinDeclaration node) =>
      _within(node.name.lexeme, () => super.visitMixinDeclaration(node));

  @override
  void visitExtensionDeclaration(ExtensionDeclaration node) =>
      _within(node.name?.lexeme, () => super.visitExtensionDeclaration(node));

  @override
  void visitTopLevelVariableDeclaration(TopLevelVariableDeclaration node) {
    _variables(node.variables);
    super.visitTopLevelVariableDeclaration(node);
  }

  @override
  void visitFieldDeclaration(FieldDeclaration node) {
    _variables(node.fields);
    super.visitFieldDeclaration(node);
  }

  @override
  void visitFunctionDeclaration(FunctionDeclaration node) {
    // Local functions are out of reach of other files; skip them.
    if (node.parent is CompilationUnit) {
      _function(
          node.name.lexeme, node.returnType, node.functionExpression.body);
    }
    super.visitFunctionDeclaration(node);
  }

  @override
  void visitMethodDeclaration(MethodDeclaration node) {
    _function(node.name.lexeme, node.returnType, node.body);
    super.visitMethodDeclaration(node);
  }

  void _variables(VariableDeclarationList list) {
    if (!(list.isFinal || list.isConst)) return;
    for (final variable in list.variables) {
      final init = variable.initializer;
      if (init == null) continue;
      _add(variable.name.lexeme, _builder.build(init));
    }
  }

  void _function(String name, TypeAnnotation? returnType, FunctionBody body) {
    if (returnType is NamedType &&
        !const {'String', 'Uri'}.contains(returnType.name.lexeme)) {
      return;
    }
    final returns = <Expression>[];
    if (body is ExpressionFunctionBody) {
      returns.add(body.expression);
    } else if (body is BlockFunctionBody) {
      body.block.accept(_ReturnCollector(returns));
    }
    if (returns.isEmpty) return;
    final options = [for (final r in returns) _builder.build(r)];
    _add(name, options.length == 1 ? options.single : PathChoice(options));
  }

  void _add(String name, PathExpr value) {
    if (value is PathUnknown) return;
    final container = _containers.isEmpty ? null : _containers.last;
    if (container == '') return; // unnamed extension: nothing can refer to it
    declarations.add(
      container == null
          ? StringDeclarations.topLevelKey(name, file)
          : StringDeclarations.memberKey(container, name),
      value,
    );
  }
}

/// Collects the `return` expressions of a function body, without descending
/// into closures nested inside it.
class _ReturnCollector extends RecursiveAstVisitor<void> {
  _ReturnCollector(this.returns);
  final List<Expression> returns;

  @override
  void visitReturnStatement(ReturnStatement node) {
    final expr = node.expression;
    if (expr != null) returns.add(expr);
  }

  @override
  void visitFunctionExpression(FunctionExpression node) {}
}
