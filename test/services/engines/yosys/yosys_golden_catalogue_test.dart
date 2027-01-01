// Copyright 2026 Ferrite Engineering LLC
// SPDX-License-Identifier: Apache-2.0

// Every Yosys rule id in the golden of a captured corpus case has an entry in
// the Yosys rule catalogue (lib/data/rules/yosys.json), in the test corpus and
// in its verification mirror.
//
// A captured case is one whose stderr a real Yosys wrote, over the RTL file
// kept beside it (tool/generate_engine_corpus.dart writes that file only for
// a captured case). An id a real Yosys line produces with no catalogue entry
// is a message the engine's rule table does not know: the word heuristic
// named it, its severity is whatever label Yosys printed, and no rule page,
// default or override reaches it. That is how `ERROR: Found 1 problems in
// 'check -assert'.` became an error-severity `yosys/found-problems-in-check`.
// Typed cases are left out: they feed the parser invented wording on purpose,
// to exercise its location fallbacks, and the catalogue's own note says such
// wording gets a derived id.

import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

void main() {
  final catalogue =
      jsonDecode(File('lib/data/rules/yosys.json').readAsStringSync())
          as Map<String, dynamic>;
  final catalogued = <String>{
    for (final rule in catalogue['rules'] as List<dynamic>)
      (rule as Map<String, dynamic>)['id'] as String,
  };

  test('the catalogue names the rules the check engine reports', () {
    expect(catalogued, containsAll(<String>['logic-loop', 'check-summary']));
  });

  for (final root in const <String>[
    'test/fixtures/engines/yosys',
    'verification/fixtures/engines/yosys',
  ]) {
    final goldens =
        Directory(root)
            .listSync(recursive: true)
            .whereType<File>()
            .where((f) => p.basename(f.path) == 'expected.sarif.json')
            .toList()
          ..sort((a, b) => a.path.compareTo(b.path));
    final captured = <File>[
      for (final golden in goldens)
        if (golden.parent.listSync().whereType<File>().any(
          (f) => const <String>['.v', '.sv'].contains(p.extension(f.path)),
        ))
          golden,
    ];

    test('$root holds a captured case', () {
      expect(captured, isNotEmpty);
    });

    for (final golden in captured) {
      final caseName = p.relative(golden.parent.path, from: root);
      test('every rule id of $root/$caseName is catalogued', () {
        final sarif =
            jsonDecode(golden.readAsStringSync()) as Map<String, dynamic>;
        final used = <String>{};
        for (final run in sarif['runs'] as List<dynamic>) {
          final r = run as Map<String, dynamic>;
          final driver =
              (r['tool'] as Map<String, dynamic>)['driver']
                  as Map<String, dynamic>;
          for (final rule in driver['rules'] as List<dynamic>) {
            used.add((rule as Map<String, dynamic>)['id'] as String);
          }
          for (final result in r['results'] as List<dynamic>) {
            used.add((result as Map<String, dynamic>)['ruleId'] as String);
          }
        }
        expect(used, isNotEmpty);
        expect(
          used.difference(catalogued),
          isEmpty,
          reason:
              'rule ids with no entry in lib/data/rules/yosys.json: give the '
              'message a pattern in YosysCheckEngine._rulePatterns and the id '
              'a catalogue entry',
        );
      });
    }
  }
}
