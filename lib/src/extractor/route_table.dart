import 'path_expr.dart';

/// A `GoRoute`, `ShellRoute` or `StatefulShellRoute` as written in source,
/// before its path is resolved against its parents.
class RouteDecl {
  RouteDecl({
    required this.isShell,
    required this.file,
    required this.line,
    this.path,
    this.name,
    this.widgetCandidates = const [],
    this.children = const [],
    this.hasRedirect = false,
  });

  /// Shell routes have no path of their own; they wrap their children.
  final bool isShell;
  final String file;
  final int line;
  final PathExpr? path;
  final PathExpr? name;

  /// Every constructor-looking name inside `builder:` / `pageBuilder:`, in
  /// source order. The first that is a project widget is the screen.
  final List<String> widgetCandidates;
  final List<RouteDecl> children;
  final bool hasRedirect;
}

/// A `GoRouter(...)` as written in source.
class RouterDecl {
  RouterDecl({
    required this.file,
    required this.line,
    this.initialLocation,
    this.hasRedirect = false,
  });

  final String file;
  final int line;
  final PathExpr? initialLocation;
  final bool hasRedirect;
}

/// A route with its full path and the screen it shows.
class ResolvedRoute {
  ResolvedRoute({
    required this.path,
    required this.file,
    required this.line,
    this.name,
    this.widget,
    this.shells = const [],
  });

  final String path;
  final String file;
  final int line;
  final String? name;
  final String? widget;

  /// Widgets of the shell routes wrapping this one, outermost first.
  final List<String> shells;

  /// What the user lands on when the app opens at this route: the outermost
  /// shell when there is one, the screen otherwise.
  String? get landing => shells.isNotEmpty ? shells.first : widget;
}

/// Something in the route table that could not be read statically.
class RouteProblem {
  RouteProblem(this.file, this.line, this.reason);
  final String file;
  final int line;
  final String reason;
}

/// Every route in the project, with lookups by location and by name.
class RouteTable {
  RouteTable._();

  final List<ResolvedRoute> routes = [];

  /// `(shell widget, widget shown inside it)` pairs.
  final List<(String, String)> shellChildren = [];
  final List<RouteProblem> problems = [];

  bool get isEmpty => routes.isEmpty;

  factory RouteTable.build({
    required List<RouteDecl> roots,
    required StringDeclarations declarations,
    required bool Function(String name) isWidget,
  }) {
    final table = RouteTable._();
    for (final root in roots) {
      table._add(root, '', const [], declarations, isWidget);
    }
    return table;
  }

  /// Adds [decl] and its children; returns the widget a parent shell shows
  /// for it, if any.
  String? _add(
    RouteDecl decl,
    String parentPath,
    List<String> shells,
    StringDeclarations declarations,
    bool Function(String) isWidget,
  ) {
    String? widget;
    for (final candidate in decl.widgetCandidates) {
      if (isWidget(candidate)) {
        widget = candidate;
        break;
      }
    }

    if (decl.isShell) {
      final inner = widget == null ? shells : [...shells, widget];
      for (final child in decl.children) {
        final shown = _add(child, parentPath, inner, declarations, isWidget);
        if (widget != null && shown != null) {
          shellChildren.add((widget, shown));
        }
      }
      return widget;
    }

    final path = _single(decl.path, declarations);
    if (path == null) {
      problems.add(RouteProblem(decl.file, decl.line,
          'route path is not a constant; the route and its children were skipped'));
      return null;
    }
    final fullPath = joinPath(parentPath, path);
    final name = _single(decl.name, declarations);
    if (widget == null && !decl.hasRedirect) {
      problems.add(RouteProblem(decl.file, decl.line,
          'no project widget found in the builder of route $fullPath'));
    }
    routes.add(ResolvedRoute(
      path: fullPath,
      file: decl.file,
      line: decl.line,
      name: name,
      widget: widget,
      shells: shells,
    ));
    for (final child in decl.children) {
      _add(child, fullPath, shells, declarations, isWidget);
    }
    return widget;
  }

  static String? _single(PathExpr? expr, StringDeclarations declarations) {
    if (expr == null) return null;
    final values = declarations.evaluate(expr);
    if (values.length != 1) return null;
    final value = values.single;
    return value.contains(pathWildcard) ? null : value;
  }

  /// Joins a sub-route's path onto its parent's, the way go_router does.
  static String joinPath(String parent, String path) {
    final relative = path.startsWith('/') ? path.substring(1) : path;
    final joined =
        parent.isEmpty || parent == '/' ? '/$relative' : '$parent/$relative';
    return normalize(joined);
  }

  /// Drops the query, fragment and any trailing slash from a location.
  static String normalize(String location) {
    var path = location;
    final cut = path.indexOf(RegExp('[?#]'));
    if (cut >= 0) path = path.substring(0, cut);
    while (path.length > 1 && path.endsWith('/')) {
      path = path.substring(0, path.length - 1);
    }
    return path;
  }

  ResolvedRoute? byName(String name) {
    for (final route in routes) {
      if (route.name == name) return route;
    }
    return null;
  }

  /// The route a location lands on, or null.
  ///
  /// [location] may contain [pathWildcard] where a segment is only known at
  /// runtime. A wildcard only ever matches a `:param` segment: `/orders/$id`
  /// is taken to mean `/orders/:id`, never the literal `/orders/new`.
  ResolvedRoute? match(String location) {
    final path = normalize(location);
    if (!path.startsWith('/')) return null;
    final segments = _segments(path);

    ResolvedRoute? best;
    var bestLiterals = -1;
    for (final route in routes) {
      final pattern = _segments(route.path);
      if (pattern.length != segments.length) continue;
      var literals = 0;
      var matches = true;
      for (var i = 0; i < pattern.length && matches; i++) {
        final isParam = pattern[i].startsWith(':');
        if (segments[i] == pathWildcard) {
          matches = isParam;
        } else if (segments[i].contains(pathWildcard)) {
          matches = false;
        } else if (!isParam) {
          matches = pattern[i] == segments[i];
          literals++;
        }
      }
      if (matches && literals > bestLiterals) {
        best = route;
        bestLiterals = literals;
      }
    }
    return best;
  }

  static List<String> _segments(String path) =>
      path.split('/').where((s) => s.isNotEmpty).toList();
}
