// Copyright 2026 Ferrite Engineering LLC
// SPDX-License-Identifier: Apache-2.0

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

/// No finding message or headless line LintCrux writes carries an em dash.
///
/// Finding messages reach every findings list, export and `lint` document;
/// the headless runner's notes, the summary line, the importers' warnings and
/// the command line's own text reach stderr and every `--json` and MCP
/// answer. The suite's copy rules keep em dashes out of anything a user
/// reads, so every line of code under the directories below is checked;
/// comment lines are not.
///
/// A finding message that is reworded also changes the finding's baseline
/// fingerprint: add its old words to `reworded_finding_messages.dart` in the
/// same change, or every baseline that froze it counts it as new.
void main() {
  const dirs = <String>[
    'lib/services/engines',
    'lib/services/headless',
    'lib/services/import',
    'lib/headless',
    'lib/core/cli',
  ];

  test('engine and headless code holds no em dash outside comments', () {
    final offenders = <String>[];
    final files = <File>[
      for (final dir in dirs)
        ...Directory(dir)
            .listSync(recursive: true)
            .whereType<File>()
            .where((f) => f.path.endsWith('.dart')),
    ]..sort((a, b) => a.path.compareTo(b.path));
    expect(files, isNotEmpty);
    for (final dir in dirs) {
      expect(
        files.any((f) => p.isWithin(dir, f.path)),
        isTrue,
        reason: '$dir holds no Dart file; the guard would pass vacuously',
      );
    }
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
