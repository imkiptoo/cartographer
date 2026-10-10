import 'package:cartographer/cartographer.dart';
import 'package:test/test.dart';

import 'support/temp_project.dart';

/// A small go_router app: a tab shell over three branches, nested routes,
/// a page helper, and navigation written every way the extractor reads.
const _app = <String, String>{
  'main.dart': r'''
import 'package:flutter/material.dart';
import 'go_router.dart';
import 'router.dart';

void main() {
  runApp(ProviderScope(child: const App()));
}

class App extends StatelessWidget {
  const App();

  Widget build(BuildContext context) =>
      MaterialApp.router(routerConfig: router);
}
''',
  'routes.dart': r'''
abstract final class Routes {
  static const home = '/home';
  static const orders = '/orders';
  static const settings = '/settings';
  static const about = '$settings/about';
  static const login = '/login';

  static String order(String id) => '$orders/$id';
  static String search({String? q}) =>
      '/search${q == null ? '' : '?q=$q'}';
}
''',
  'router.dart': r'''
import 'package:flutter/material.dart';
import 'go_router.dart';
import 'routes.dart';
import 'screens.dart';

final router = GoRouter(
  initialLocation: Routes.home,
  redirect: (context, state) => null,
  routes: [
    GoRoute(
      path: Routes.login,
      name: 'login',
      builder: (context, state) => const LoginScreen(),
    ),
    GoRoute(
      path: '/lock',
      pageBuilder: (context, state) =>
          CustomTransitionPage(child: const LockScreen()),
    ),
    GoRoute(
      path: '/search',
      pageBuilder: (context, state) => _page(
        state,
        SearchScreen(query: state.uri.queryParameters['q']),
      ),
    ),
    StatefulShellRoute.indexedStack(
      builder: (context, state, shell) => TabShell(shell: shell),
      branches: [
        StatefulShellBranch(
          routes: [
            GoRoute(path: Routes.home, builder: (c, s) => const HomeScreen()),
          ],
        ),
        StatefulShellBranch(
          routes: [
            GoRoute(
              path: Routes.orders,
              builder: (c, s) => const OrdersScreen(),
              routes: [
                GoRoute(path: 'new', builder: (c, s) => const NewOrderScreen()),
                GoRoute(
                  path: ':id',
                  builder: (c, s) => OrderScreen(id: s.pathParameters['id']!),
                ),
              ],
            ),
          ],
        ),
        StatefulShellBranch(
          routes: [
            GoRoute(
              path: Routes.settings,
              builder: (c, s) => const SettingsScreen(),
              routes: [
                GoRoute(
                  path: 'about',
                  name: 'about',
                  builder: (c, s) => const AboutScreen(),
                ),
              ],
            ),
          ],
        ),
      ],
    ),
  ],
);

Object _page(Object state, Widget child) => MaterialPage(child: child);
''',
  'screens.dart': r'''
import 'package:flutter/material.dart';
import 'go_router.dart';
import 'routes.dart';

class TabShell extends StatelessWidget {
  const TabShell({required this.shell});
  final Object shell;
}

class HomeScreen extends ConsumerStatefulWidget {
  const HomeScreen();
}

class _HomeScreenState extends ConsumerState<HomeScreen> {
  bool busy = false;

  void open(BuildContext context, String id) {
    context.push(Routes.order(id));
    context.push('${Routes.orders}/new');
    context.go(Routes.settings);
    context.push(Routes.search(q: 'tea'));
    context.push('/search?q=tea');
    context.push(busy ? Routes.login : '/lock');
    openAbout(context);
  }

  Widget build(BuildContext context) => const OrdersBanner();
}

/// Not routed anywhere: a part of whichever screen shows it.
class OrdersBanner extends StatelessWidget {
  const OrdersBanner();

  void tap(BuildContext context) => context.go(Routes.orders);
}

/// Navigation outside any widget, credited to the widgets that call it.
void openAbout(BuildContext context) => context.pushNamed('about');

class JobQueue {
  void push(String job) {}
  void go() {}
}

class OrdersScreen extends StatelessWidget {
  const OrdersScreen();

  void open(BuildContext context, dynamic jobs) {
    final target = Routes.order('1');
    context.push(target);
    context.push(
      Uri(path: Routes.login, queryParameters: {'from': 'orders'}).toString(),
    );
    // Not navigation, and must not be reported as unresolved either.
    JobQueue().push('/orders');
    JobQueue().go();
    jobs.push('reindex');
  }
}

class SettingsScreen extends StatelessWidget {
  const SettingsScreen({this.returnTo});
  final String? returnTo;

  void leave(BuildContext context) {
    final router = GoRouter.of(context);
    router.goNamed('login');
    context.go(returnTo ?? Routes.home);
    context.push('/nowhere');
  }
}

class NewOrderScreen extends StatelessWidget {
  const NewOrderScreen();
}

class OrderScreen extends StatelessWidget {
  const OrderScreen({required this.id});
  final String id;
}

class AboutScreen extends StatelessWidget {
  const AboutScreen();
}

class LoginScreen extends StatelessWidget {
  const LoginScreen();
}

class LockScreen extends StatelessWidget {
  const LockScreen();
}

class SearchScreen extends StatelessWidget {
  const SearchScreen({this.query});
  final String? query;
}
''',
};

/// Just enough of Flutter and go_router for the fixture to resolve, so the
/// analyzer hands the extractor real constructor calls and static types —
/// what it sees in an app whose dependencies are fetched.
const _stubs = r'''
class Widget {
  const Widget();
}

class StatelessWidget extends Widget {
  const StatelessWidget();
}

class StatefulWidget extends Widget {
  const StatefulWidget();
}

class ConsumerStatefulWidget extends StatefulWidget {
  const ConsumerStatefulWidget();
}

class State<T> {}

class ConsumerState<T> extends State<T> {}

class BuildContext {}

class GoRouterState {
  Uri get uri => Uri();
  Map<String, String> get pathParameters => const {};
}

class RouteBase {
  const RouteBase();
}

class GoRoute extends RouteBase {
  const GoRoute({
    required String path,
    String? name,
    Object? Function(BuildContext, GoRouterState)? builder,
    Object? Function(BuildContext, GoRouterState)? pageBuilder,
    List<RouteBase> routes = const [],
  });
}

class StatefulShellBranch {
  const StatefulShellBranch({required List<RouteBase> routes});
}

class StatefulShellRoute extends RouteBase {
  const StatefulShellRoute.indexedStack({
    required Object? Function(BuildContext, GoRouterState, Object) builder,
    required List<StatefulShellBranch> branches,
  });
}

class GoRouter {
  GoRouter({
    String? initialLocation,
    Object? Function(BuildContext, GoRouterState)? redirect,
    required List<RouteBase> routes,
  });

  static GoRouter of(BuildContext context) => throw UnimplementedError();

  void go(String location) {}
  void goNamed(String name) {}
}

extension GoRouterHelper on BuildContext {
  void go(String location) {}
  void push(String location) {}
  void pushNamed(String name) {}
}

class MaterialApp {
  const MaterialApp.router({Object? routerConfig});
}

class MaterialPage {
  const MaterialPage({required Widget child});
}

class CustomTransitionPage {
  const CustomTransitionPage({required Widget child});
}

class ProviderScope {
  const ProviderScope({required Widget child});
}

void runApp(Object app) {}
''';

Set<String> _edges(SitemapResult result, [String? type]) => {
      for (final e in result.edges)
        if (type == null || e['type'] == type) '${e['src']} -> ${e['dst']}',
    };

Map<String, dynamic> _node(SitemapResult result, String id) =>
    result.nodes.firstWhere((n) => n['id'] == id);

void main() {
  // The same app, seen both ways: with its imports unresolved (constructor
  // calls parse as method calls, receivers have no type), and resolved.
  final variants = <String, Map<String, String>>{
    'dependencies not fetched': _app,
    'dependencies resolved': {..._app, 'go_router.dart': _stubs},
  };

  for (final MapEntry(key: variant, value: files) in variants.entries) {
    group('go_router ($variant)', () {
      late SitemapResult result;

      setUpAll(() async {
        final project = await writeTempProject(files);
        try {
          result = await extractSitemap(projectRoot: project);
        } finally {
          await project.delete(recursive: true);
        }
      });

      test('every routed screen is a node, with its route', () {
        expect(
          result.nodes.map((n) => n['id']).toSet(),
          {
            'main',
            'App',
            'TabShell',
            'HomeScreen',
            'OrdersScreen',
            'NewOrderScreen',
            'OrderScreen',
            'SettingsScreen',
            'AboutScreen',
            'LoginScreen',
            'LockScreen',
            'SearchScreen',
          },
        );
        expect(_node(result, 'HomeScreen')['route'], '/home');
        expect(_node(result, 'NewOrderScreen')['route'], '/orders/new');
        expect(_node(result, 'OrderScreen')['route'], '/orders/:id');
        expect(_node(result, 'AboutScreen')['route'], '/settings/about');
        expect(_node(result, 'LockScreen')['route'], '/lock');
        expect(result.meta['router'], 'go_router');
      });

      test('the entry runs through runApp wrappers to the initial route', () {
        expect(result.meta['entry'], 'main');
        expect(_edges(result), contains('main -> App'));
        // /home sits in the shell, so the app opens on the shell.
        expect(_edges(result), contains('App -> TabShell'));
      });

      test('a shell embeds the first route of each branch', () {
        expect(_edges(result, 'embed'), {
          'TabShell -> HomeScreen',
          'TabShell -> OrdersScreen',
          'TabShell -> SettingsScreen',
        });
      });

      test('navigation calls resolve to the screens they open', () {
        expect(_edges(result, 'push'), {
          'main -> App',
          'App -> TabShell',
          // Routes.order(id) → /orders/:id, never the literal /orders/new.
          'HomeScreen -> OrderScreen',
          // '${Routes.orders}/new'
          'HomeScreen -> NewOrderScreen',
          'HomeScreen -> SettingsScreen',
          // With and without a query string.
          'HomeScreen -> SearchScreen',
          // Both arms of a conditional.
          'HomeScreen -> LoginScreen',
          'HomeScreen -> LockScreen',
          // pushNamed, inside a top-level function HomeScreen calls.
          'HomeScreen -> AboutScreen',
          // Inside OrdersBanner, a part of HomeScreen.
          'HomeScreen -> OrdersScreen',
          // Through a local variable, and through Uri(path:).toString().
          'OrdersScreen -> OrderScreen',
          'OrdersScreen -> LoginScreen',
          // goNamed on a GoRouter.
          'SettingsScreen -> LoginScreen',
          // The known half of `returnTo ?? Routes.home`.
          'SettingsScreen -> HomeScreen',
        });
      });

      test('one edge per pair of screens, however many call sites', () {
        final pairs = [
          for (final e in result.edges) '${e['src']} -> ${e['dst']}',
        ];
        expect(pairs.length, pairs.toSet().length);
      });

      test('edges say how they were found', () {
        final edge = result.edges.firstWhere(
            (e) => e['src'] == 'HomeScreen' && e['dst'] == 'OrderScreen');
        expect(edge['via'], 'push /orders/:id');
      });

      test('what cannot be resolved is reported, not guessed', () {
        final unresolved =
            (result.meta['unresolved'] as List).cast<Map<String, dynamic>>();
        expect(unresolved.map((u) => u['call']), [
          'go(returnTo ?? Routes.home)',
          "push('/nowhere')",
        ]);
        expect(unresolved.first['reason'], contains('only known at runtime'));
        expect(unresolved.first['reason'], startsWith('partly resolved'));
        expect(unresolved.last['reason'], 'no route matches /nowhere');
        expect(
            unresolved.every((u) => u['file'] == 'lib/screens.dart'), isTrue);
        expect(unresolved.every((u) => (u['line'] as int) > 0), isTrue);
      });

      test('redirects are called out as not drawn', () {
        expect((result.meta['notes'] as List).single, contains('redirect'));
      });
    });
  }

  group('navigation outside a widget', () {
    late SitemapResult result;

    setUpAll(() async {
      final project = await writeTempProject({
        'main.dart': r'''
import 'package:flutter/material.dart';

void main() => runApp(const HomeScreen());

class HomeScreen extends StatelessWidget {
  const HomeScreen();

  void tap(BuildContext context) => openDetail(context);
}

class DetailScreen extends StatelessWidget {
  const DetailScreen();
}

class HelpScreen extends StatelessWidget {
  const HelpScreen();
}

void openDetail(BuildContext context) {
  Navigator.of(context).push(
    MaterialPageRoute(builder: (_) => const DetailScreen()),
  );
}
''',
        'deep_links.dart': r'''
import 'package:flutter/material.dart';
import 'main.dart';

/// Nothing in lib/ calls this.
void openHelp(BuildContext context) {
  Navigator.of(context).push(
    MaterialPageRoute(builder: (_) => const HelpScreen()),
  );
}
''',
      });
      try {
        result = await extractSitemap(projectRoot: project);
      } finally {
        await project.delete(recursive: true);
      }
    });

    test('is credited to the widget that calls it', () {
      expect(_edges(result), contains('HomeScreen -> DetailScreen'));
    });

    test('falls back to a node for the file when no widget does', () {
      expect(
        _edges(result),
        contains('file:lib/deep_links.dart -> HelpScreen'),
      );
      final node = _node(result, 'file:lib/deep_links.dart');
      expect(node['label'], 'deep_links.dart');
      expect(node['file'], 'lib/deep_links.dart');
    });

    test('does not claim a router is in use', () {
      expect(result.meta.containsKey('router'), isFalse);
      expect(result.meta.containsKey('unresolved'), isFalse);
    });
  });
}
