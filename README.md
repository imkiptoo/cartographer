# cartographer

[![Pub Version](https://img.shields.io/pub/v/cartographer.svg)](https://pub.dev/packages/cartographer)
[![Pub Points](https://img.shields.io/pub/points/cartographer)](https://pub.dev/packages/cartographer/score)
[![CI](https://github.com/imkiptoo/cartographer/actions/workflows/ci.yml/badge.svg)](https://github.com/imkiptoo/cartographer/actions/workflows/ci.yml)
[![License: MIT](https://img.shields.io/badge/license-MIT-blue.svg)](LICENSE)

Auto-discover and visualize a Flutter app's navigation graph as an interactive sitemap — `Navigator` pushes and `go_router` routes alike.

Dev-only — never bundled into your release build.

📦 **pub.dev:** [pub.dev/packages/cartographer](https://pub.dev/packages/cartographer)

## Install

Cartographer is a CLI tool you point *at* a project, not a library you import. Install it once with `dart pub global` from [pub.dev](https://pub.dev/packages/cartographer):

```bash
dart pub global activate cartographer
```

Then from any Flutter project:

```bash
cartographer --project . --watch
```

> **Note**: cartographer depends on `analyzer ^13.0.0`, which requires `meta ^1.18.0`. The current stable Flutter SDK pins `meta` at an older version, so you cannot currently add cartographer as a `dev_dependencies` entry in a Flutter project's `pubspec.yaml` — pub resolution will fail. Global activation sidesteps the conflict because cartographer resolves its own dependencies independently of your app.

## Use

```bash
cartographer                       # extract current dir, serve, open browser
cartographer --watch               # live-reload on lib/ changes
cartographer --project ../some-app # analyze a different project
cartographer --output map.json     # CI mode: write JSON, no server
cartographer --fixture map.json    # serve a pre-extracted snapshot (fast viewer iteration)
cartographer --port 8765           # pin a port (default: random free port)
cartographer --no-open             # don't auto-open browser
```

You can also drop any cartographer JSON snapshot directly onto the viewer (or pick one with the "Upload JSON…" button) — useful for sharing a snapshot with someone who doesn't have your project source.

## What it detects

- **`runApp(MyApp())`** — sets the entry node.
- **`MaterialApp(home: X)`** (also `CupertinoApp`, `WidgetsApp`) — connects the root widget to its first screen so the entry chain doesn't break.
- **Direct `Navigator.push*` calls** — `push`, `pushReplacement`, `pushAndRemoveUntil` (and named variants) over `MaterialPageRoute`, `CupertinoPageRoute`, or `PageRouteBuilder`.
- **`Navigator.of(context).push(...)`**.
- **Custom navigation helpers** — any top-level function or method that takes a `Widget` parameter and internally calls `Navigator.push*` is automatically recognized. Calls to it are recorded as push edges with the widget arg as the destination. Catches common app patterns like `navigateWithFade(context, screen)` or `pushScreen(context, screen)`.
- **State-class attribution** — pushes performed inside `_MyScreenState` are credited to `MyScreen` (also `ConsumerState<MyScreen>` and other `*State<MyScreen>` classes).
- **Navigation outside a widget** — a push inside a top-level function, a provider or a controller class is credited to the widgets that use it by name. When none does, the file itself becomes a node, so the edge isn't lost.

### go_router

- **The route table** — `GoRoute`, `ShellRoute` and `StatefulShellRoute` (including `.indexedStack`), with nested `routes:` joined onto their parent's path. Every routed screen becomes a node carrying its path, whether or not anything navigates to it.
- **The screen behind a route** — the first widget of yours inside `builder:` / `pageBuilder:`, so `_page(state, const HomeScreen())` and `CustomTransitionPage(child: const LockScreen())` both work.
- **Navigation calls** — `go`, `push`, `pushReplacement`, `replace` and their `*Named` variants on a `BuildContext` or a `GoRouter`. The location is read statically:
  - constants (`Routes.home`), also when built from other constants (`'$settings/about'`);
  - interpolation and concatenation (`'${Routes.settings}/devices'`);
  - functions that build a path (`Routes.order(id)` → `/orders/:id`);
  - both arms of `a ? b : c` and `a ?? b`, and `switch` expressions;
  - local `final` variables, and `Uri(path: ...).toString()`;
  - query strings and fragments, which are ignored (`/pay?type=till` → `/pay`).

  A segment only known at runtime matches a `:param` segment and nothing else: `'/orders/$id'` is `/orders/:id`, never the literal `/orders/new`.
- **Shells** — a shell route's widget gets an *embed* edge to each route shown inside it (for `StatefulShellRoute`, the routes of every branch).
- **The entry** — `runApp` is followed through wrappers such as `ProviderScope(child: MyApp())`, and `MaterialApp.router` is linked to the route at `initialLocation` (default `/`); when that route sits in a shell, to the shell.
- **Parts of a screen** — in a go_router app every screen is in the route table, so a widget that navigates but isn't routed (an app bar, a list tile) is a part of a screen: what it opens is credited to the screens that use it.

Anything that can't be resolved — a location held in a field, a path matching no route — is listed after extraction with its file and line, and kept in the snapshot under `meta.unresolved`. It is never guessed at.

## Viewer features

- **2D and 3D modes** in a single page; toggle in the top-right. Mode persists across reloads.
- **Light and dark themes** that respect `prefers-color-scheme` by default, with a manual toggle.
- **Path mode** — toggle on, click any node to see the shortest BFS path from the entry chain. The whole reachable graph is colored by depth (green → lime → yellow → amber → orange → red → crimson). Each node's step number renders inside its circle.
- **Filters** — click categories to hide/show.
- **Focus on click** — clicking a node frames it + its direct neighbours.
- **3D extras** — floor grid, orientation gizmo (FRONT/TOP/RIGHT cube), zoom / pan / grid tool stack, auto-rotate toggle.

## Configuration

Drop a `cartographer.yaml` at the project root to customize categories and the layout:

```yaml
categories:
  - id: auth
    label: Authentication
    match: lib/views/auth/    # any file under here gets cat: auth
  - id: home
    label: Home Shell
    match: lib/views/home/

anchors:
  auth: { fx: 0.18, fy: 0.25 }   # fractional canvas coords for the cluster
  home: { fx: 0.50, fy: 0.30 }

exclude:
  - lib/generated/              # skip these files entirely
```

All keys are optional. Without a config, cartographer infers categories from file paths and arranges clusters in a circle.

## What it doesn't (yet)

- Named `Navigator` routes / `MaterialApp.routes` tables.
- `auto_route`, and go_router's typed routes (`@TypedGoRoute`, `HomeRoute().go(context)`).
- **go_router redirects.** Where a `redirect:` callback sends someone is decided at runtime — usually from auth state — so it is not drawn. Screens only ever reached by a redirect (a splash, a login gate) appear as nodes with nothing leading to them, and cartographer prints a note when a router uses redirects.
- Locations only known at runtime (`context.go(widget.returnTo)`): reported, not drawn.
- Routes whose `builder:` is a function reference rather than a closure that constructs the screen.
- Embedded children in general (one widget inside another's `build()`), outside the two cases above.
- Runtime-built route tables.

## Example app

`example/` contains a fictional bookstore — 24 screens organized into auth / home / browse / cart / profile / settings flows, with navigation depth 5 and a mix of direct `Navigator.push` and a custom `pushScreen` helper. To visualize it from a checkout of this repo:

```bash
flutter pub get -C example
cartographer --project example --watch
```

You should see 26 nodes and 32 edges across 7 categories.

## License

MIT — see [LICENSE](LICENSE).
