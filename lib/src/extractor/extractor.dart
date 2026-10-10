import 'dart:io';
import 'dart:math' as math;

import 'package:analyzer/dart/analysis/analysis_context_collection.dart';
import 'package:analyzer/dart/analysis/results.dart';
import 'package:path/path.dart' as p;

import '../config.dart';
import '../version.dart';
import 'helper_visitor.dart';
import 'navigation_visitor.dart';
import 'path_expr.dart';
import 'route_table.dart';

/// Result of extracting a sitemap from a Flutter project.
class SitemapResult {
  SitemapResult({
    required this.categories,
    required this.clusterAnchors,
    required this.nodes,
    required this.edges,
    required this.meta,
  });

  final List<Map<String, dynamic>> categories;
  final Map<String, Map<String, double>> clusterAnchors;
  final List<Map<String, dynamic>> nodes;
  final List<Map<String, dynamic>> edges;
  final Map<String, dynamic> meta;

  Map<String, dynamic> toJson() => {
        'categories': categories,
        'clusterAnchors': clusterAnchors,
        'nodes': nodes,
        'edges': edges,
        'meta': meta,
      };

  factory SitemapResult.fromJson(Map<String, dynamic> json) {
    final rawAnchors = json['clusterAnchors'] as Map<String, dynamic>? ?? {};
    final anchors = <String, Map<String, double>>{};
    rawAnchors.forEach((k, v) {
      if (v is Map) {
        anchors[k] = {
          'fx': (v['fx'] as num).toDouble(),
          'fy': (v['fy'] as num).toDouble(),
        };
      }
    });
    return SitemapResult(
      categories: ((json['categories'] as List?) ?? [])
          .cast<Map<String, dynamic>>()
          .toList(),
      clusterAnchors: anchors,
      nodes: ((json['nodes'] as List?) ?? [])
          .cast<Map<String, dynamic>>()
          .toList(),
      edges: ((json['edges'] as List?) ?? [])
          .cast<Map<String, dynamic>>()
          .toList(),
      meta: (json['meta'] as Map<String, dynamic>?) ?? const {},
    );
  }
}

/// Walk [projectRoot]/lib using package:analyzer and produce a sitemap of
/// widget classes and the navigation between them: Navigator pushes and
/// go_router routes.
///
/// [onProgress] is invoked as files are processed, with the phase label and
/// the (processed, total) file counts for that phase.
typedef ExtractProgress = void Function(String phase, int current, int total);

Future<SitemapResult> extractSitemap({
  required Directory projectRoot,
  CartographerConfig? config,
  ExtractProgress? onProgress,
}) async {
  final libDir = Directory(p.join(projectRoot.path, 'lib'));
  if (!await libDir.exists()) {
    throw StateError('No lib/ directory found in ${projectRoot.path}');
  }

  final cfg = config ?? await CartographerConfig.load(projectRoot);
  // package:analyzer requires absolute AND normalized paths — `Directory('.')`
  // gives an absolute path that still contains `./`, which it rejects.
  final rootPath = p.normalize(projectRoot.absolute.path);
  final libPath = p.normalize(libDir.absolute.path);
  final collection = AnalysisContextCollection(
    includedPaths: [libPath],
  );

  bool excluded(String filePath) {
    final rel = p.relative(filePath, from: rootPath);
    return cfg.isExcluded(rel);
  }

  // Collect all dart files upfront so progress totals are exact.
  final allFiles = <(String, dynamic)>[]; // (path, context) pairs
  for (final ctx in collection.contexts) {
    for (final filePath in ctx.contextRoot.analyzedFiles()) {
      if (!filePath.endsWith('.dart')) continue;
      if (excluded(filePath)) continue;
      allFiles.add((filePath, ctx));
    }
  }

  final graph = _GraphBuilder(cfg);
  final helpers = <String, HelperInfo>{};

  // Pass 1: discover navigation helpers and route-path declarations across
  // the project.
  onProgress?.call('pass 1/2: helpers', 0, allFiles.length);
  for (var i = 0; i < allFiles.length; i++) {
    final (filePath, ctx) = allFiles[i];
    final unit = await ctx.currentSession.getResolvedUnit(filePath);
    if (unit is ResolvedUnitResult) {
      final visitor = HelperDiscoveryVisitor();
      unit.unit.accept(visitor);
      helpers.addAll(visitor.helpers);

      final strings = StringDeclarationVisitor(
        file: p.relative(filePath, from: rootPath),
      );
      unit.unit.accept(strings);
      graph.declarations.addAll(strings.declarations);
    }
    onProgress?.call('pass 1/2: helpers', i + 1, allFiles.length);
  }

  // Pass 2: extract widgets, runApp, routes, and edges (using helpers).
  onProgress?.call('pass 2/2: navigation', 0, allFiles.length);
  for (var i = 0; i < allFiles.length; i++) {
    final (filePath, ctx) = allFiles[i];
    final unit = await ctx.currentSession.getResolvedUnit(filePath);
    if (unit is ResolvedUnitResult) {
      final visitor = NavigationVisitor(
        filePath: filePath,
        projectRoot: rootPath,
        knownHelpers: helpers,
        lineInfo: unit.lineInfo,
      );
      unit.unit.accept(visitor);
      graph.addFile(visitor);
    }
    onProgress?.call('pass 2/2: navigation', i + 1, allFiles.length);
  }

  return graph.build();
}

/// Accumulates what each file's [NavigationVisitor] found and, once every
/// file is in, resolves it into nodes and edges.
class _GraphBuilder {
  _GraphBuilder(this.config);

  final CartographerConfig config;
  final StringDeclarations declarations = StringDeclarations();

  final _widgets = <String, _WidgetInfo>{};
  final _rawEdges = <_Edge>[];
  final _routerCalls = <RouterCall>[];
  final _routeRoots = <RouteDecl>[];
  final _routers = <RouterDecl>[];
  final _routerApps = <_Scope>[];
  final _references = <_Scope, Set<String>>{};
  List<String> _rootCandidates = const [];

  void addFile(NavigationVisitor visitor) {
    for (final w in visitor.widgets) {
      _widgets[w.name] = _WidgetInfo(
        name: w.name,
        relativePath: w.relativePath,
      );
    }
    _rawEdges.addAll(visitor.edges.map((e) => _Edge(
          src: _Scope(e.src, e.file),
          dst: e.dst,
          type: e.type,
        )));
    _routerCalls.addAll(visitor.routerCalls);
    _routeRoots.addAll(visitor.routes);
    _routers.addAll(visitor.routers);
    for (final scope in visitor.routerApps) {
      _routerApps.add(_Scope(scope, visitor.relativePath));
    }
    visitor.references.forEach((scope, names) {
      (_references[_Scope(scope, visitor.relativePath)] ??= {}).addAll(names);
    });
    if (_rootCandidates.isEmpty) _rootCandidates = visitor.rootCandidates;
  }

  SitemapResult build() {
    String? rootWidget;
    for (final candidate in _rootCandidates) {
      if (_widgets.containsKey(candidate)) {
        rootWidget = candidate;
        break;
      }
    }

    final unresolved = <Map<String, dynamic>>[];
    final notes = <String>[];
    final edges = [..._rawEdges.where((e) => _widgets.containsKey(e.dst))];

    final table = RouteTable.build(
      roots: _routeRoots,
      declarations: declarations,
      isWidget: _widgets.containsKey,
    );
    for (final problem in table.problems) {
      unresolved.add({
        'file': problem.file,
        'line': problem.line,
        'reason': problem.reason,
      });
    }
    _destinations
      ..addAll(_rawEdges.map((e) => e.dst))
      ..addAll(table.routes.map((r) => r.widget).nonNulls)
      ..addAll(table.shellChildren.map((pair) => pair.$1));
    if (rootWidget != null) _destinations.add(rootWidget);
    final usesRouter = _usesRouter = _routers.isNotEmpty || !table.isEmpty;
    if (usesRouter) {
      _addRouterEdges(table, edges, unresolved);
      if (_routers.any((r) => r.hasRedirect) || _routeRoots.any(_hasRedirect)) {
        notes.add('This app uses go_router redirects. Navigation that only '
            'happens through a redirect: callback is decided at runtime and '
            'is not drawn.');
      }
    }

    // Hand navigation that sits outside any widget to the widgets using it.
    final fileNodes = <String, String>{}; // node id → relative path
    final resolved = <({String src, String dst, String type, String? via})>[];
    final seen = <String>{};
    for (final edge in edges) {
      for (final src in _sourcesFor(edge.src, fileNodes)) {
        // Ten buttons that open the same route are one edge. Navigator
        // pushes keep one edge per call site, as they always have.
        if (edge.via != null &&
            !seen.add('$src\u0000${edge.dst}\u0000${edge.type}')) {
          continue;
        }
        resolved.add((src: src, dst: edge.dst, type: edge.type, via: edge.via));
      }
    }

    final involved = <String>{
      for (final e in resolved) ...[e.src, e.dst],
      for (final route in table.routes)
        if (route.widget != null) route.widget!,
      if (rootWidget != null) rootWidget,
    };

    final routesByWidget = <String, List<String>>{};
    for (final route in table.routes) {
      final widget = route.widget;
      if (widget == null) continue;
      final paths = routesByWidget[widget] ??= [];
      if (!paths.contains(route.path)) paths.add(route.path);
    }

    final hasEntry = rootWidget != null;
    final nodes = <Map<String, dynamic>>[];
    if (hasEntry) {
      nodes.add({
        'id': 'main',
        'label': 'main.dart',
        'cat': 'entry',
        'file': 'lib/main.dart',
        'size': 8,
      });
    }
    for (final name in involved) {
      final file = _widgets[name]?.relativePath ?? fileNodes[name];
      if (file == null) continue;
      final routes = routesByWidget[name];
      nodes.add({
        'id': name,
        'label': _widgets.containsKey(name) ? name : p.basename(file),
        'cat': config.categoryFor(file) ?? _inferCategory(file),
        'file': file,
        if (routes != null) 'route': routes.first,
        if (routes != null && routes.length > 1) 'routes': routes,
      });
    }

    final outEdges = <Map<String, dynamic>>[
      if (hasEntry)
        {
          'src': 'main',
          'dst': rootWidget,
          'type': 'push',
        },
      ...resolved.map((e) => {
            'src': e.src,
            'dst': e.dst,
            'type': e.type,
            if (e.via != null) 'via': e.via,
          }),
    ];

    final catIds = nodes.map((n) => n['cat'] as String).toSet().toList()
      ..sort();
    if (catIds.remove('entry')) catIds.insert(0, 'entry');

    final categories = <Map<String, dynamic>>[];
    for (var i = 0; i < catIds.length; i++) {
      final id = catIds[i];
      categories.add({
        'id': id,
        'label': config.labelFor(id) ?? _humanize(id),
        'color': _colorFor(id, i),
      });
    }

    // Auto-arrange categories in a circle; explicit anchors from config
    // override.
    final clusterAnchors = <String, Map<String, double>>{};
    for (var i = 0; i < catIds.length; i++) {
      final theta = (i / catIds.length) * 2 * math.pi - math.pi / 2;
      clusterAnchors[catIds[i]] = {
        'fx': 0.5 + 0.35 * math.cos(theta),
        'fy': 0.5 + 0.35 * math.sin(theta),
      };
    }
    if (clusterAnchors.containsKey('entry')) {
      clusterAnchors['entry'] = {'fx': 0.5, 'fy': 0.1};
    }
    for (final entry in config.anchors.entries) {
      if (clusterAnchors.containsKey(entry.key)) {
        clusterAnchors[entry.key] = {
          'fx': entry.value.fx,
          'fy': entry.value.fy
        };
      }
    }

    return SitemapResult(
      categories: categories,
      clusterAnchors: clusterAnchors,
      nodes: nodes,
      edges: outEdges,
      meta: {
        'entry': hasEntry ? 'main' : null,
        'generatedAt': DateTime.now().toUtc().toIso8601String(),
        'generator': 'cartographer $cartographerVersion',
        if (usesRouter) 'router': 'go_router',
        if (unresolved.isNotEmpty) 'unresolved': unresolved,
        if (notes.isNotEmpty) 'notes': notes,
      },
    );
  }

  static bool _hasRedirect(RouteDecl route) =>
      route.hasRedirect || route.children.any(_hasRedirect);

  /// Turns the route table and the calls that navigate it into edges.
  void _addRouterEdges(
    RouteTable table,
    List<_Edge> edges,
    List<Map<String, dynamic>> unresolved,
  ) {
    // A shell shows its child routes inside itself.
    for (final (shell, child) in table.shellChildren) {
      edges.add(_Edge(
        src: _Scope(shell, _widgets[shell]!.relativePath),
        dst: child,
        type: 'embed',
      ));
    }

    // MaterialApp.router shows whatever the router opens at.
    for (final app in _routerApps) {
      for (final router in _routers) {
        final initial = router.initialLocation;
        final locations =
            initial == null ? {'/'} : declarations.evaluate(initial);
        for (final location in locations) {
          final landing = table.match(location)?.landing;
          if (landing == null) {
            unresolved.add({
              'file': router.file,
              'line': router.line,
              'reason': 'the initial location does not match a route with '
                  'a project widget',
            });
            continue;
          }
          edges.add(_Edge(
            src: app,
            dst: landing,
            type: 'push',
            via: 'initial ${_printable(location)}',
          ));
        }
      }
    }

    for (final call in _routerCalls) {
      final targets = declarations.evaluate(call.target);
      final failures = <String>[];
      var matched = false;
      for (final target in targets) {
        final shown = _printable(target);
        if (target == pathWildcard) {
          failures.add('the target is only known at runtime');
          continue;
        }
        final route = call.isNamed ? table.byName(target) : table.match(target);
        if (route == null) {
          failures.add(call.isNamed
              ? 'no route is named "$shown"'
              : 'no route matches $shown');
        } else if (route.widget == null) {
          failures.add('route ${route.path} has no project widget');
        } else {
          matched = true;
          edges.add(_Edge(
            src: _Scope(call.src, call.file),
            dst: route.widget!,
            type: 'push',
            via: '${call.method} ${route.path}',
          ));
        }
      }
      // A call on something that may not be a router at all only counts
      // when it lands on a route.
      if (failures.isEmpty || (!call.receiverCertain && !matched)) continue;
      unresolved.add({
        'file': call.file,
        'line': call.line,
        'call': call.source,
        'reason': '${matched ? 'partly resolved: ' : ''}'
            '${failures.toSet().join('; ')}',
      });
    }
  }

  /// Wildcards as they should read in a report.
  static String _printable(String location) =>
      location.replaceAll(pathWildcard, '*');

  /// The node(s) an edge recorded in [scope] starts from.
  ///
  /// A screen is its own source. Anything else — a top-level function, a
  /// provider, a controller class, a helper widget — is followed back to the
  /// screens that mention it by name. When nothing does, the widget (or,
  /// outside any widget, the file) becomes the source so the edge isn't
  /// lost.
  Set<String> _sourcesFor(_Scope scope, Map<String, String> fileNodes) {
    if (_isNode(scope.name)) return {scope.name};

    final sources = <String>{};
    final visited = <_Scope>{scope};
    final queue = [scope];
    while (queue.isNotEmpty) {
      final carrier = queue.removeLast();
      if (carrier.name.isEmpty) continue;
      final private = carrier.name.startsWith('_');
      _references.forEach((user, names) {
        if (!names.contains(carrier.name)) return;
        if (private && user.file != carrier.file) return;
        if (!visited.add(user)) return;
        if (_isNode(user.name)) {
          sources.add(user.name);
        } else {
          queue.add(user);
        }
      });
    }
    if (sources.isNotEmpty) return sources;
    if (_widgets.containsKey(scope.name)) return {scope.name};

    final id = 'file:${scope.file}';
    fileNodes[id] = scope.file;
    return {id};
  }

  /// Whether a scope stands in the graph under its own name: a widget that
  /// something navigates *to*.
  ///
  /// Other widgets are parts of a screen, and what they push is credited to
  /// the screen that uses them. Without a route table there is no telling a
  /// part from a screen reached some way cartographer can't see, so there
  /// only private widgets (`_Tile`) are treated as parts.
  bool _isNode(String name) {
    if (!_widgets.containsKey(name)) return false;
    if (_destinations.contains(name)) return true;
    return !_usesRouter && !name.startsWith('_');
  }

  final _destinations = <String>{};
  var _usesRouter = false;
}

String _inferCategory(String relativePath) {
  final parts = p.split(relativePath);
  if (parts.isNotEmpty && parts.first == 'lib') parts.removeAt(0);
  const containers = {'views', 'screens', 'pages', 'features', 'src'};
  for (var i = 0; i < parts.length - 1; i++) {
    if (containers.contains(parts[i])) {
      return parts[i + 1];
    }
  }
  if (parts.length > 1) return parts.first;
  return 'default';
}

/// Pin well-known ids to the viewer's original palette so colors stay
/// consistent across maps that share these categories.
const _pinnedColors = <String, String>{
  'entry': '#f9c74f',
  'auth': '#f8961e',
  'shell': '#f94144',
  'settings': '#9d4edd',
  'animal': '#43aa8b',
  'health': '#f3722c',
  'breeding': '#ec4899',
  'batch': '#4cc9f0',
  'production': '#90be6d',
  'debug': '#6c757d',
};

/// Fallback palette cycled by category index for ids not in [_pinnedColors].
const _palette = <String>[
  '#577590',
  '#277da1',
  '#80b918',
  '#8338ec',
  '#06d6a0',
  '#ef476f',
  '#00afb9',
  '#fb5607',
  '#3a86ff',
  '#ffbe0b',
  '#fb6f92',
  '#c77dff',
];

String _colorFor(String id, int index) {
  return _pinnedColors[id] ?? _palette[index % _palette.length];
}

String _humanize(String id) {
  return id
      .split(RegExp(r'[_\-\s]'))
      .where((s) => s.isNotEmpty)
      .map((s) => s[0].toUpperCase() + s.substring(1))
      .join(' ');
}

class _WidgetInfo {
  _WidgetInfo({required this.name, required this.relativePath});
  final String name;
  final String relativePath;
}

class _Edge {
  _Edge({required this.src, required this.dst, required this.type, this.via});
  final _Scope src;
  final String dst;
  final String type;

  /// How the edge was found, e.g. `push /settings/devices`.
  final String? via;
}

/// Where a navigation call sits: a named scope within a file.
class _Scope {
  const _Scope(this.name, this.file);
  final String name;
  final String file;

  @override
  bool operator ==(Object other) =>
      other is _Scope && other.name == name && other.file == file;

  @override
  int get hashCode => Object.hash(name, file);
}
