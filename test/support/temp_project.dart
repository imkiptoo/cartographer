import 'dart:io';

import 'package:path/path.dart' as p;

/// Writes a throwaway project with the given `lib/` [files] (path → source)
/// and returns its root. The caller deletes it.
///
/// The project has no dependencies, so `package:flutter` and
/// `package:go_router` imports don't resolve — which is exactly how
/// cartographer sees an app whose `pub get` hasn't been run.
Future<Directory> writeTempProject(Map<String, String> files) async {
  final root = await Directory.systemTemp.createTemp('cart_test_');
  await File(p.join(root.path, 'pubspec.yaml')).writeAsString('''
name: fixture
description: cartographer test fixture
version: 0.0.0
publish_to: none
environment:
  sdk: ^3.4.0
''');
  for (final entry in files.entries) {
    final file = File(p.join(root.path, 'lib', entry.key));
    await file.parent.create(recursive: true);
    await file.writeAsString(entry.value);
  }
  return root;
}
