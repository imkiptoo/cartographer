import 'package:analyzer/dart/ast/ast.dart';
import 'package:analyzer/dart/ast/visitor.dart';
import 'package:analyzer/source/line_info.dart';
import 'package:path/path.dart' as p;

import 'helper_visitor.dart';
import 'path_expr.dart';
import 'route_table.dart';

/// AST visitor that finds:
///   * widget classes (subclass of StatelessWidget, StatefulWidget, or common
///     variants like ConsumerWidget/HookWidget),
///   * the root widget passed to `runApp(...)`,
///   * navigation pushes from one widget to another — directly via
///     Navigator.push*, or indirectly via a known [HelperInfo],
///   * go_router route tables (`GoRoute`, `ShellRoute`, `StatefulShellRoute`)
///     and the `context.go` / `context.push` calls that navigate them.
///
/// Everything is attributed to a *scope*: the widget a call sits in, or —
/// for code outside any widget — the top-level function, variable or class
/// that holds it. The extractor later hands those on to the widgets that use
/// them.
class NavigationVisitor extends RecursiveAstVisitor<void> {
  NavigationVisitor({
    required String filePath,
    required String projectRoot,
    this.knownHelpers = const {},
    this.lineInfo,
  })  : _filePath = filePath,
        _relativePath = p.relative(filePath, from: projectRoot) {
    _paths = PathExprBuilder(file: _relativePath);
  }

  final String _filePath;
  final String _relativePath;

  /// The visited file, relative to the project root.
  String get relativePath => _relativePath;
  final Map<String, HelperInfo> knownHelpers;
  final LineInfo? lineInfo;
  late final PathExprBuilder _paths;

  final List<DiscoveredWidget> widgets = [];
  final List<DiscoveredEdge> edges = [];

  /// go_router navigation calls, to be resolved against the route table.
  final List<RouterCall> routerCalls = [];

  /// Route trees not nested inside another route.
  final List<RouteDecl> routes = [];
  final List<RouterDecl> routers = [];

  /// Scopes that build a `MaterialApp.router` (or Cupertino/Widgets
  /// equivalent), i.e. where the router's initial location is shown.
  final List<String> routerApps = [];

  /// The widget passed to `runApp`, followed by whatever it wraps through
  /// `child:` — `ProviderScope(child: MyApp())` gives both names.
  List<String> rootCandidates = const [];

  /// Every name each scope mentions, for finding who uses a helper.
  final Map<String, Set<String>> references = {};

  final List<String> _scopes = [];
  var _inExtension = false;
  final Set<AstNode> _parsedRoutes = Set.identity();

  static const _widgetBases = {
    'StatelessWidget',
    'StatefulWidget',
    'ConsumerWidget',
    'ConsumerStatefulWidget',
    'HookWidget',
    'HookConsumerWidget',
    'StatefulHookConsumerWidget',
  };

  static const _pushMethods = {
    'push',
    'pushNamed',
    'pushReplacement',
    'pushReplacementNamed',
    'pushAndRemoveUntil',
    'pushNamedAndRemoveUntil',
  };

  static const _routerMethods = {
    'go',
    'push',
    'pushReplacement',
    'replace',
  };

  static const _routerNamedMethods = {
    'goNamed',
    'pushNamed',
    'pushReplacementNamed',
    'replaceNamed',
  };

  static const _appCtors = {
    'MaterialApp',
    'CupertinoApp',
    'WidgetsApp',
  };

  static const _routeCtors = {
    'GoRoute',
    'ShellRoute',
    'StatefulShellRoute',
  };

  String get _scope => _scopes.isEmpty ? '' : _scopes.last;

  void _within(String scope, void Function() visit) {
    _scopes.add(scope);
    visit();
    _scopes.removeLast();
  }

  @override
  void visitClassDeclaration(ClassDeclaration node) {
    final superClause = node.extendsClause?.superclass;
    final superName = superClause?.name.lexeme;
    final className = node.namePart.typeName.lexeme;
    if (superName != null && _widgetBases.contains(superName)) {
      widgets.add(DiscoveredWidget(
        name: className,
        relativePath: _relativePath,
        filePath: _filePath,
      ));
    }
    // For State<MyScreen> (and ConsumerState<MyScreen> etc.), pushes
    // performed in _MyScreenState are attributed to MyScreen.
    var scope = className;
    if (superName != null &&
        superName.endsWith('State') &&
        superClause?.typeArguments != null) {
      final typeArgs = superClause!.typeArguments!.arguments;
      if (typeArgs.isNotEmpty && typeArgs.first is NamedType) {
        scope = (typeArgs.first as NamedType).name.lexeme;
      }
    }
    _within(scope, () => super.visitClassDeclaration(node));
  }

  @override
  void visitMixinDeclaration(MixinDeclaration node) =>
      _within(node.name.lexeme, () => super.visitMixinDeclaration(node));

  @override
  void visitEnumDeclaration(EnumDeclaration node) => _within(
      node.namePart.typeName.lexeme, () => super.visitEnumDeclaration(node));

  @override
  void visitExtensionDeclaration(ExtensionDeclaration node) {
    // Extension methods are called by their own name, never the
    // extension's, so each method is its own scope.
    _inExtension = true;
    super.visitExtensionDeclaration(node);
    _inExtension = false;
  }

  @override
  void visitMethodDeclaration(MethodDeclaration node) {
    if (_inExtension) {
      _within(node.name.lexeme, () => super.visitMethodDeclaration(node));
    } else {
      super.visitMethodDeclaration(node);
    }
  }

  @override
  void visitFunctionDeclaration(FunctionDeclaration node) {
    if (node.parent is CompilationUnit) {
      _within(node.name.lexeme, () => super.visitFunctionDeclaration(node));
    } else {
      super.visitFunctionDeclaration(node);
    }
  }

  @override
  void visitTopLevelVariableDeclaration(TopLevelVariableDeclaration node) {
    for (final variable in node.variables.variables) {
      _within(variable.name.lexeme, () => variable.accept(this));
    }
  }

  @override
  void visitSimpleIdentifier(SimpleIdentifier node) {
    _mention(node.name);
    super.visitSimpleIdentifier(node);
  }

  @override
  void visitNamedType(NamedType node) {
    _mention(node.name.lexeme);
    super.visitNamedType(node);
  }

  void _mention(String name) {
    if (_scopes.isEmpty) return;
    (references[_scope] ??= {}).add(name);
  }

  @override
  void visitMethodInvocation(MethodInvocation node) {
    final methodName = node.methodName.name;

    // runApp(SomeWidget()) — top-level call defining the root widget.
    if (methodName == 'runApp' && node.target == null) {
      final args = node.argumentList.arguments;
      if (args.isNotEmpty) {
        final chain = _wrapperChain(args.first.argumentExpression);
        if (chain.isNotEmpty) rootCandidates = chain;
      }
    }

    final target = node.realTarget;
    if (_isNavigatorReceiver(target)) {
      // Direct Navigator.push.
      if (_pushMethods.contains(methodName)) {
        final dst = _extractPushDestination(node.argumentList);
        _record(dst, 'push');
      }
    } else if (target != null) {
      _routerCall(node, target);
    }

    // Indirect push via a known helper function/method.
    final helper = knownHelpers[methodName];
    if (helper != null) {
      final dst = _destinationFromHelperCall(node.argumentList, helper);
      _record(dst, 'push');
    }

    // Unresolved code parses `GoRoute(...)` as a call rather than a
    // constructor; treat both alike.
    _visitCreation(node);

    super.visitMethodInvocation(node);
  }

  @override
  void visitInstanceCreationExpression(InstanceCreationExpression node) {
    _visitCreation(node);
    super.visitInstanceCreationExpression(node);
  }

  void _visitCreation(Expression node) {
    final creation = _Creation.of(node);
    if (creation == null) return;

    if (_appCtors.contains(creation.type)) {
      if (creation.constructor == 'router') {
        routerApps.add(_scope);
      }
      final home = creation.named('home');
      if (home != null) _record(_Creation.of(home)?.type, 'push');
    } else if (_routeCtors.contains(creation.type)) {
      if (!_parsedRoutes.contains(node)) routes.add(_parseRoute(creation));
    } else if (creation.type == 'GoRouter' &&
        const {null, 'routingConfig'}.contains(creation.constructor)) {
      routers.add(RouterDecl(
        file: _relativePath,
        line: _line(node),
        initialLocation: _pathOf(creation.named('initialLocation')),
        hasRedirect: creation.named('redirect') != null,
      ));
    }
  }

  // ── go_router ────────────────────────────────────────────────────────

  void _routerCall(MethodInvocation node, Expression target) {
    final methodName = node.methodName.name;
    final isNamed = _routerNamedMethods.contains(methodName);
    if (!isNamed && !_routerMethods.contains(methodName)) return;
    final args = node.argumentList.arguments;
    if (args.isEmpty || args.first is NamedArgument) return;
    final certain = _isRouterReceiver(target);
    if (certain == false) return;
    routerCalls.add(RouterCall(
      src: _scope,
      file: _relativePath,
      line: _line(node),
      method: methodName,
      isNamed: isNamed,
      target: _paths.build(args.first.argumentExpression),
      receiverCertain: certain == true,
      source: '$methodName(${args.first.argumentExpression.toSource()})',
    ));
  }

  /// Whether [target] is a `BuildContext` or a `GoRouter`: true, false, or
  /// null when it can't be told (the project's dependencies don't resolve
  /// and the name gives nothing away).
  bool? _isRouterReceiver(Expression target) {
    final type = target.staticType?.getDisplayString().replaceAll('?', '');
    if (type != null && type != 'dynamic' && type != 'InvalidType') {
      return type == 'BuildContext' || type == 'GoRouter';
    }
    if (target is SimpleIdentifier) {
      final name = target.name.toLowerCase();
      if (name.endsWith('context') ||
          name == 'ctx' ||
          name.endsWith('router')) {
        return true;
      }
    }
    if (target is MethodInvocation &&
        target.methodName.name == 'of' &&
        _Creation.nameOf(target.target) == 'GoRouter') {
      return true;
    }
    return null;
  }

  RouteDecl _parseRoute(_Creation creation) {
    _parsedRoutes.add(creation.node);
    final isShell = creation.type != 'GoRoute';

    final candidates = <String>[];
    for (final name in const ['builder', 'pageBuilder']) {
      creation.named(name)?.accept(_WidgetCandidates(candidates));
    }

    // `routes:` for GoRoute/ShellRoute; `branches:` (each holding its own
    // `routes:`) for StatefulShellRoute.
    final children = <RouteDecl>[];
    for (final name in const ['routes', 'branches']) {
      final found = <_Creation>[];
      creation.named(name)?.accept(_TopRoutes(found));
      children.addAll(found.map(_parseRoute));
    }

    return RouteDecl(
      isShell: isShell,
      file: _relativePath,
      line: _line(creation.node),
      path: isShell ? null : _pathOf(creation.named('path')),
      name: _pathOf(creation.named('name')),
      widgetCandidates: candidates,
      children: children,
      hasRedirect: creation.named('redirect') != null,
    );
  }

  PathExpr? _pathOf(Expression? expr) =>
      expr == null ? null : _paths.build(expr);

  int _line(AstNode node) => lineInfo?.getLocation(node.offset).lineNumber ?? 0;

  // ── Navigator ────────────────────────────────────────────────────────

  void _record(String? dst, String type) {
    if (dst == null) return;
    edges.add(DiscoveredEdge(
      src: _scope,
      dst: dst,
      type: type,
      file: _relativePath,
    ));
  }

  /// `A(child: B(child: C()))` → `[A, B, C]`.
  List<String> _wrapperChain(Expression expr) {
    final chain = <String>[];
    Expression? current = expr;
    while (current != null) {
      final creation = _Creation.of(current);
      if (creation == null) break;
      chain.add(creation.type);
      current = creation.named('child');
    }
    return chain;
  }

  String? _destinationFromHelperCall(ArgumentList args, HelperInfo helper) {
    var posIndex = 0;
    for (final arg in args.arguments) {
      if (arg is NamedArgument) {
        if (helper.widgetNamedParams.contains(arg.name.lexeme)) {
          final dst = _widgetNameFromExpression(arg.argumentExpression);
          if (dst != null) return dst;
        }
      } else {
        if (helper.widgetPositions.contains(posIndex)) {
          final dst = _widgetNameFromExpression(arg.argumentExpression);
          if (dst != null) return dst;
        }
        posIndex++;
      }
    }
    return null;
  }

  bool _isNavigatorReceiver(Expression? target) {
    if (target == null) return false;
    if (target is SimpleIdentifier && target.name == 'Navigator') return true;
    if (target is MethodInvocation) {
      final t = target.target;
      if (t is SimpleIdentifier && t.name == 'Navigator') return true;
    }
    return false;
  }

  String? _extractPushDestination(ArgumentList args) {
    for (final arg in args.arguments) {
      final dst = _findWidgetInsideRoute(arg.argumentExpression);
      if (dst != null) return dst;
    }
    return null;
  }

  String? _findWidgetInsideRoute(Expression expr) {
    final creation = _Creation.of(expr);
    if (creation == null) return null;
    final ctorName = creation.type;
    final isRouteCtor = ctorName == 'MaterialPageRoute' ||
        ctorName == 'CupertinoPageRoute' ||
        ctorName == 'PageRouteBuilder' ||
        ctorName.endsWith('PageRoute');
    if (!isRouteCtor) return null;
    for (final name in const ['builder', 'pageBuilder']) {
      final builder = creation.named(name);
      if (builder == null) continue;
      final result = _widgetNameFromBuilder(builder);
      if (result != null) return result;
    }
    return null;
  }

  String? _widgetNameFromBuilder(Expression expr) {
    if (expr is! FunctionExpression) return null;
    final body = expr.body;
    Expression? inner;
    if (body is ExpressionFunctionBody) {
      inner = body.expression;
    } else if (body is BlockFunctionBody) {
      for (final stmt in body.block.statements) {
        if (stmt is ReturnStatement && stmt.expression != null) {
          inner = stmt.expression;
          break;
        }
      }
    }
    return inner == null ? null : _widgetNameFromExpression(inner);
  }

  String? _widgetNameFromExpression(Expression expr) =>
      _Creation.of(expr)?.type;
}

/// A constructor call, whether the analyzer resolved it to an
/// [InstanceCreationExpression] or — in a project whose dependencies aren't
/// fetched — left it as a [MethodInvocation] on a capitalized name.
class _Creation {
  _Creation(this.node, this.type, this.constructor, this.arguments);

  final Expression node;
  final String type;

  /// `router` in `MaterialApp.router(...)`; null for the unnamed constructor.
  final String? constructor;
  final ArgumentList arguments;

  static _Creation? of(Expression expr) {
    if (expr is InstanceCreationExpression) {
      final name = expr.constructorName;
      return _Creation(
          expr, name.type.name.lexeme, name.name?.name, expr.argumentList);
    }
    if (expr is MethodInvocation) {
      final method = expr.methodName.name;
      final target = expr.target;
      final targetName = nameOf(target);
      if (targetName != null && _isTypeName(targetName)) {
        return _Creation(expr, targetName, method, expr.argumentList);
      }
      // Bare `Foo(...)`, or `prefix.Foo(...)` through an import prefix.
      if (_isTypeName(method) && (target == null || targetName != null)) {
        return _Creation(expr, method, null, expr.argumentList);
      }
    }
    return null;
  }

  static String? nameOf(Expression? expr) =>
      expr is SimpleIdentifier ? expr.name : null;

  static bool _isTypeName(String name) {
    final bare = name.startsWith('_') ? name.substring(1) : name;
    if (bare.isEmpty) return false;
    final first = bare[0];
    return first.toUpperCase() == first && first.toLowerCase() != first;
  }

  Expression? named(String name) {
    for (final arg in arguments.arguments) {
      if (arg is NamedArgument && arg.name.lexeme == name) {
        return arg.argumentExpression;
      }
    }
    return null;
  }
}

/// Collects the route constructors directly under a `routes:` / `branches:`
/// argument — through list literals, spreads, collection-ifs and
/// `StatefulShellBranch` — without descending into the routes themselves.
class _TopRoutes extends RecursiveAstVisitor<void> {
  _TopRoutes(this.found);
  final List<_Creation> found;

  bool _take(Expression node) {
    final creation = _Creation.of(node);
    if (creation == null ||
        !NavigationVisitor._routeCtors.contains(creation.type)) {
      return false;
    }
    found.add(creation);
    return true;
  }

  @override
  void visitInstanceCreationExpression(InstanceCreationExpression node) {
    if (!_take(node)) super.visitInstanceCreationExpression(node);
  }

  @override
  void visitMethodInvocation(MethodInvocation node) {
    if (!_take(node)) super.visitMethodInvocation(node);
  }
}

/// Collects, in source order, every constructor-looking name inside a route
/// builder: `_page(state, const HomeScreen())` gives `[HomeScreen]`,
/// `CustomTransitionPage(child: LockScreen())` gives both names.
class _WidgetCandidates extends RecursiveAstVisitor<void> {
  _WidgetCandidates(this.names);
  final List<String> names;

  @override
  void visitInstanceCreationExpression(InstanceCreationExpression node) {
    names.add(node.constructorName.type.name.lexeme);
    super.visitInstanceCreationExpression(node);
  }

  @override
  void visitMethodInvocation(MethodInvocation node) {
    final creation = _Creation.of(node);
    if (creation != null) names.add(creation.type);
    super.visitMethodInvocation(node);
  }
}

class DiscoveredWidget {
  DiscoveredWidget({
    required this.name,
    required this.relativePath,
    required this.filePath,
  });
  final String name;
  final String relativePath;
  final String filePath;
}

class DiscoveredEdge {
  DiscoveredEdge({
    required this.src,
    required this.dst,
    required this.type,
    required this.file,
  });

  /// The scope the navigation happens in: a widget, or the name of the
  /// top-level function/variable/class holding it. Empty when there is none.
  final String src;
  final String dst;
  final String type;
  final String file;
}

/// A `context.go(...)` / `router.push(...)` style call.
class RouterCall {
  RouterCall({
    required this.src,
    required this.file,
    required this.line,
    required this.method,
    required this.isNamed,
    required this.target,
    required this.receiverCertain,
    required this.source,
  });

  final String src;
  final String file;
  final int line;
  final String method;

  /// `goNamed` and friends: [target] is a route name, not a location.
  final bool isNamed;
  final PathExpr target;

  /// False when the receiver might not be a `BuildContext`/`GoRouter` at
  /// all; such calls only count if they land on a known route.
  final bool receiverCertain;

  /// The call as written, for reporting.
  final String source;
}
