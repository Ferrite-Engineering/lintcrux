// Copyright 2026 Ferrite Engineering LLC
// SPDX-License-Identifier: Apache-2.0

import 'dart:io';

import 'package:lintcrux/services/engines/liberty/liberty_checks.dart';
import 'package:path/path.dart' as p;

/// The fixture directory, `test/fixtures/liberty/`, as an absolute path.
final String libertyFixtures = p.normalize(
  p.absolute('test', 'fixtures', 'liberty'),
);

/// The absolute path of fixture [name] (`fx_tt.lib`, `groups/sram.lib`).
String fixture(String name) => p.join(libertyFixtures, name);

/// The 1-based line of [file] that carries the `@`-marker [marker]: the
/// expected line comes from the fixture itself, never from the code under
/// test. Throws when the marker is missing or appears twice.
int lineOf(String file, String marker) {
  final lines = File(file).readAsLinesSync();
  final pattern = RegExp('@${RegExp.escape(marker)}(?![-A-Za-z0-9])');
  final hits = <int>[
    for (var i = 0; i < lines.length; i++)
      if (pattern.hasMatch(lines[i])) i + 1,
  ];
  if (hits.length != 1) {
    throw StateError('marker @$marker found ${hits.length} times in $file');
  }
  return hits.single;
}

/// One expected finding: its local rule id, file and line.
typedef Expected = ({String rule, String file, int line});

/// [findings] as [Expected] records, for comparison with a table.
List<Expected> asExpected(Iterable<LibertyFinding> findings) => <Expected>[
  for (final f in findings)
    (rule: f.ruleId, file: f.place.file, line: f.place.line),
];

/// The expected finding of [rule] at [marker] in [file].
Expected at(String rule, String file, String marker) =>
    (rule: rule, file: file, line: lineOf(file, marker));

/// The README's table for the three-corner run, with [tt] standing for the
/// reference corner's path (`fx_tt.lib`, or its gzipped copy).
List<Expected> threeCornerExpected({String? tt}) {
  final ttFile = tt ?? fixture('fx_tt.lib');
  final markerFile = fixture('fx_tt.lib');
  final ss = fixture('fx_ss.lib');
  final ff = fixture('fx_ff.lib');
  Expected inTt(String rule, String marker) =>
      (rule: rule, file: ttFile, line: lineOf(markerFile, marker));
  return <Expected>[
    // Row 1.
    at(LibertyRules.pinMismatch, ss, 'ss-NAND2-B'),
    // Row 2.
    at(LibertyRules.pinMismatch, ff, 'ff-BUF-EN'),
    // Row 3.
    at(LibertyRules.pinMismatch, ff, 'ff-INV-Y-function'),
    // Row 5.
    at(LibertyRules.pgPinMismatch, ss, 'ss-DFF'),
    at(LibertyRules.unknownRelatedPin, ss, 'ss-DFF-D-ground'),
    at(LibertyRules.unknownRelatedPin, ss, 'ss-DFF-CK-ground'),
    at(LibertyRules.unknownRelatedPin, ss, 'ss-DFF-Q-ground'),
    at(LibertyRules.unknownRelatedPin, ss, 'ss-DFF-QN-ground'),
    // Row 6.
    at(LibertyRules.pgPinMismatch, ff, 'ff-INV-VGND-type'),
    // Row 7.
    at(LibertyRules.cellMissingFromCorner, ss, 'ss-library'),
    // Row 14.
    at(LibertyRules.cellAttributeMismatch, ff, 'ff-BUF-dont-use'),
    ...ttPerFileExpected(tt: ttFile, inTt: inTt),
  ];
}

/// fx_tt's five per-file findings (README rows 8, 10, 11, 12, 13).
List<Expected> ttPerFileExpected({
  String? tt,
  Expected Function(String rule, String marker)? inTt,
}) {
  final file = tt ?? fixture('fx_tt.lib');
  final make =
      inTt ??
      (String rule, String marker) =>
          (rule: rule, file: file, line: lineOf(fixture('fx_tt.lib'), marker));
  return <Expected>[
    make(LibertyRules.missingRelatedPowerPin, 'tt-NAND2-A'),
    make(LibertyRules.unknownRelatedPin, 'tt-BUF-A-ground'),
    make(LibertyRules.functionUnparseable, 'tt-DFF-next-state'),
    make(LibertyRules.functionUnknownName, 'tt-XOR2-Y-function'),
    make(LibertyRules.duplicateCell, 'tt-INV-duplicate'),
  ];
}

/// Sorts [list] so two complete sets compare in one `expect`.
List<Expected> sorted(List<Expected> list) => list.toList()
  ..sort(
    (a, b) => '${a.file}\x00${a.line.toString().padLeft(8)}\x00${a.rule}'
        .compareTo('${b.file}\x00${b.line.toString().padLeft(8)}\x00${b.rule}'),
  );
