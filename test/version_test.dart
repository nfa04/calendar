import 'dart:io';

import 'package:calendar_masha/version.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('the version shown in Settings is the one in pubspec.yaml', () {
    final line = File('pubspec.yaml')
        .readAsLinesSync()
        .firstWhere((l) => l.startsWith('version:'));
    expect(line.split(':')[1].trim().split('+').first, appVersion);
  });
}
