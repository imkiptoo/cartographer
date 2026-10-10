import 'package:cartographer/src/extractor/path_expr.dart';
import 'package:cartographer/src/extractor/route_table.dart';
import 'package:test/test.dart';

RouteDecl _route(String path, String widget,
        {List<RouteDecl> children = const []}) =>
    RouteDecl(
      isShell: false,
      file: 'lib/router.dart',
      line: 1,
      path: PathLiteral(path),
      widgetCandidates: [widget],
      children: children,
    );

void main() {
  final table = RouteTable.build(
    roots: [
      _route('/', 'Root'),
      _route('/cards', 'Cards', children: [
        _route('link', 'LinkCard', children: [_route('verify', 'Verify')]),
        _route('wallet/:id', 'Wallet'),
        _route(':id', 'Card'),
      ]),
    ],
    declarations: StringDeclarations(),
    isWidget: (_) => true,
  );

  String? widgetAt(String location) => table.match(location)?.widget;

  group('RouteTable', () {
    test('joins nested paths onto their parents', () {
      expect(table.routes.map((r) => r.path), [
        '/',
        '/cards',
        '/cards/link',
        '/cards/link/verify',
        '/cards/wallet/:id',
        '/cards/:id',
      ]);
    });

    test('matches literal locations', () {
      expect(widgetAt('/'), 'Root');
      expect(widgetAt('/cards'), 'Cards');
      expect(widgetAt('/cards/link/verify'), 'Verify');
      expect(widgetAt('/missing'), isNull);
      expect(widgetAt('cards'), isNull);
    });

    test('ignores the query, the fragment and a trailing slash', () {
      expect(widgetAt('/cards?tab=bank'), 'Cards');
      expect(widgetAt('/cards/#top'), 'Cards');
      expect(widgetAt('/cards/link?from=$pathWildcard'), 'LinkCard');
    });

    test('prefers a literal segment over a parameter', () {
      expect(widgetAt('/cards/link'), 'LinkCard');
      expect(widgetAt('/cards/abc'), 'Card');
    });

    test('a runtime segment only matches a parameter', () {
      expect(widgetAt('/cards/$pathWildcard'), 'Card');
      expect(widgetAt('/cards/wallet/$pathWildcard'), 'Wallet');
      // Could be anything — including no route at all.
      expect(widgetAt('/cards/link/$pathWildcard'), isNull);
      expect(widgetAt('/cards/w$pathWildcard'), isNull);
      expect(widgetAt(pathWildcard), isNull);
    });

    test('reports a route whose path is not a constant', () {
      final broken = RouteTable.build(
        roots: [
          RouteDecl(
            isShell: false,
            file: 'lib/router.dart',
            line: 7,
            path: const PathUnknown(),
            widgetCandidates: const ['Screen'],
          ),
        ],
        declarations: StringDeclarations(),
        isWidget: (_) => true,
      );
      expect(broken.routes, isEmpty);
      expect(broken.problems.single.line, 7);
    });
  });
}
