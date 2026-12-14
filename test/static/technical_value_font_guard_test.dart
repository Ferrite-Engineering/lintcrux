// Copyright 2026 Ferrite Engineering LLC
// SPDX-License-Identifier: Apache-2.0

@TestOn('vm')
library;

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

// Rule paths, file paths, report text and diagnostics are technical values,
// and every one is set in the suite's one technical-value face: JetBrains
// Mono, bundled once by crux_theme (`kCruxTechnicalValueStyle`,
// `cruxTechnicalValueTextStyle`, `kCruxMonoFontFamily`). A family named by
// hand ('monospace', 'Menlo', 'Courier New', an unbundled 'JetBrainsMono')
// draws whatever the host has, so the same value looks different on each
// desktop. Comments are not read.

final _handNamedFamily = RegExp(
  """['"](?:monospace|Menlo|Courier New|Consolas|JetBrains ?Mono)['"]""",
);

String _code(String line) {
  final comment = line.indexOf('//');
  return comment < 0 ? line : line.substring(0, comment);
}

void main() {
  test('no font family is named by hand in lib/', () {
    final findings = <String>[];
    var scanned = 0;
    for (final file in Directory('lib').listSync(recursive: true)) {
      if (file is! File || !file.path.endsWith('.dart')) continue;
      if (file.path.endsWith('.g.dart')) continue;
      scanned++;
      final lines = file.readAsLinesSync();
      for (var i = 0; i < lines.length; i++) {
        if (_handNamedFamily.hasMatch(_code(lines[i]))) {
          findings.add(
            '${file.path.replaceAll(r'\', '/')}:${i + 1}: '
            '${lines[i].trim()}\n'
            '  use kCruxTechnicalValueStyle from crux_theme instead',
          );
        }
      }
    }
    expect(scanned, greaterThan(100));
    expect(findings, isEmpty, reason: findings.join('\n'));
  });
}
