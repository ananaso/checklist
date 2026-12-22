import 'dart:io';

import 'package:checklist_core/checklist_core.dart';
import 'package:test/test.dart';

void main() {
  test("appVersion matches the app's pubspec.yaml", () {
    final pubspec = File('../../pubspec.yaml').readAsStringSync();
    final version = RegExp(
      r'^version: *([^+\s]+)',
      multiLine: true,
    ).firstMatch(pubspec)!.group(1);
    expect(appVersion, version);
  });

  test('only the same major version is compatible', () {
    final major = majorVersion(appVersion)!;
    expect(isCompatibleServer('$major.99.0'), isTrue);
    expect(isCompatibleServer('${major + 1}.0.0'), isFalse);
    expect(isCompatibleServer('${major - 1}.0.0'), isFalse);
    expect(isCompatibleServer(null), isFalse);
  });
}
