import 'dart:io';

import 'package:cartographer/src/version.dart';
import 'package:test/test.dart';
import 'package:yaml/yaml.dart';

void main() {
  test('the reported version is the pubspec version', () {
    final pubspec =
        loadYaml(File('pubspec.yaml').readAsStringSync()) as YamlMap;
    expect(cartographerVersion, pubspec['version']);
  });

  test('the changelog has an entry for the current version', () {
    final changelog = File('CHANGELOG.md').readAsStringSync();
    expect(changelog, contains('## [$cartographerVersion]'));
  });
}
