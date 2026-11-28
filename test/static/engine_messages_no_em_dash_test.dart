// Copyright 2026 Ferrite Engineering LLC
// SPDX-License-Identifier: Apache-2.0

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

/// No finding message LintCrux writes carries an em dash.
///
/// The messages reach every findings list, export and `lint` document, and
/// the suite's copy rules keep em dashes out of anything a user reads. The
/// engines are where LintCrux writes its own finding messages, so every line
/// of code under `lib/services/engines/` is checked; comment lines are not.
///
/// A message that is reworded also changes the finding's baseline
/// fingerprint: add its old words to `reworded_finding_messages.dart` in the
/// same change, or every baseline that froze it counts it as new.
void main() {
  test('engine code holds no em dash outside comments', () {
    final offenders = <String>[];
    final files =
        Directory('lib/services/engines')
            .listSync(recursive: true)
            .whereType<File>()
            .where((f) => f.path.endsWith('.dart'))
            .toList()
          ..sort((a, b) => a.path.compareTo(b.path));
    expect(files, isNotEmpty);
    for (final file in files) {
      final lines = file.readAsLinesSync();
      for (var i = 0; i < lines.length; i++) {
        final trimmed = lines[i].trimLeft();
        if (trimmed.startsWith('//')) continue;
        if (lines[i].contains('—')) {
          offenders.add('${p.normalize(file.path)}:${i + 1}: $trimmed');
        }
      }
    }
    expect(offenders, isEmpty);
  });
}
