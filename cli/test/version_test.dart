import 'dart:io';

import 'package:test/test.dart';

import '../bin/hqplugin.dart' show hqpluginVersion;

void main() {
  test('--version prints the pubspec version', () {
    final pubspec = File('pubspec.yaml').readAsStringSync();
    final version = RegExp(
      r'^version: (\S+)$',
      multiLine: true,
    ).firstMatch(pubspec)!.group(1);
    expect(hqpluginVersion, version);
  });
}
