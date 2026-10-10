# Changelog

All notable changes to cartographer will be documented in this file.

The format is based on [Keep a Changelog](https://keepachangelog.com/en/1.1.0/),
and this project adheres to [Semantic Versioning](https://semver.org/spec/v2.0.0.html).

## [0.3.0] - 2026-10-10

### Added
- **go_router support.** Apps that navigate with go_router used to come
  out as an empty map; they are now read in full:
  - the route table — `GoRoute`, `ShellRoute`, `StatefulShellRoute`, with
    nested paths joined onto their parents and constant paths
    (`Routes.home`) resolved;
  - the screen behind each route — the first project widget inside
    `builder:` / `pageBuilder:`, through page helpers and
    `CustomTransitionPage(child: ...)`;
  - `go`, `push`, `pushReplacement`, `replace` and the `*Named` variants
    on a `BuildContext` or `GoRouter`, with the location resolved
    statically: constants, interpolation, path-building functions
    (`Routes.order(id)` → `/orders/:id`), conditionals, local `final`
    variables, `Uri(path: ...)`, and query strings ignored;
  - *embed* edges from a shell to the routes shown inside it;
  - `MaterialApp.router` linked to the router's `initialLocation`.
- Routed screens carry their path(s) as `route` / `routes`, shown under
  the file name in the viewer; go_router edges carry how they were found
  as `via` (e.g. `push /orders/:id`).
- Navigation targets that can't be resolved are listed after extraction
  with file and line, and stored under `meta.unresolved`. Routers using
  `redirect:` get a note that redirects are not drawn (`meta.notes`).
- A warning when extraction finds nothing at all, instead of silently
  serving an empty map.
- `runApp` is followed through wrappers such as
  `ProviderScope(child: MyApp())` to find the root widget.
- Navigation inside a top-level function, a provider or a non-widget
  class is credited to the widgets that use it; when none does, the file
  becomes a node. These pushes used to be dropped (or left as edges
  pointing at a node that didn't exist).
- Pushes in `ConsumerState<MyScreen>` and other `*State<MyScreen>`
  classes are credited to `MyScreen`.

### Changed
- Pushes inside a private widget (`_Tile`) that nothing navigates to are
  credited to the widgets in the same file that use it, rather than
  making the private widget a node of its own.

### Fixed
- `--version` and the `generator` field of every snapshot said `0.1.0`
  whatever the installed version. Both now come from one constant that a
  test holds to `pubspec.yaml`.

## [0.2.1] - 2026-05-26

### Fixed
- `cartographer --project .` crashed with
  `Invalid argument(s): Only absolute normalized paths are supported`
  because `Directory('.').absolute.path` is absolute but contains a `./`
  segment that `package:analyzer` rejects. Project and lib paths are
  now normalized via `path.normalize()` before being handed to the
  analyzer.

## [0.2.0] - 2026-05-26

### Changed
- README rewritten for the published package: leads with
  `dart pub global activate cartographer` (the right install model for
  a CLI tool, and the only one that works around the analyzer 13 /
  Flutter SDK `meta` pin), surfaces the pub.dev page link, and
  documents the viewer's full feature set (2D/3D, themes, depth
  heatmap, upload + drag-drop).

### Fixed
- CI lint job now installs the Flutter SDK so `dart pub get` resolves
  the nested `example/` pubspec (Dart 3.11+ auto-discovers nested
  packages and the example depends on Flutter).

## [0.1.0] - 2026-05-26

### Added
- Initial extractor: discovers widgets and navigation edges from a Flutter
  app's `lib/` via `package:analyzer`.
- Detects `runApp`, direct `Navigator.push*` calls,
  `MaterialApp(home:)` entry chains, and custom navigation helpers
  (functions that take a `Widget` parameter and internally call
  `Navigator.push*`).
- Attributes pushes performed inside `State<MyScreen>` to `MyScreen`.
- `cartographer.yaml` config for category rules, anchor pins, and
  exclusions.
- Local HTTP server with static viewer assets and a dynamic
  `/data/extracted.js` endpoint.
- `--watch` mode with SSE live reload on `lib/` changes.
- `--fixture` mode that skips extraction and serves a pre-generated
  JSON snapshot — fast iteration on `viewer/*`.
- `--output` mode that writes JSON and exits (CI-friendly).
- ASCII progress bar driven from real file counts.
- Clean SIGINT shutdown that force-closes SSE clients.
- Unified 2D + 3D interactive viewer in a single page.
- Light/dark theme with `prefers-color-scheme` detection and pre-paint
  flash prevention.
- Path-mode depth heatmap: BFS distance from the entry chain colored
  green → lime → yellow → amber → orange → red → crimson.
- Upload JSON snapshot from the viewer (button + drag-and-drop).
- Empty-state hint when the viewer is served standalone (no
  `/data/extracted.js`).
- 3D viewer extras: floor grid, view gizmo, auto-rotate, zoom/pan/grid
  toolstack.
- Bookstore example app with 24 screens and navigation depth 5.
