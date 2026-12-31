// Copyright 2026 Ferrite Engineering LLC
// SPDX-License-Identifier: Apache-2.0

import 'package:flutter_test/flutter_test.dart';
import 'package:lintcrux/domain/models/relocated_finding_locations.dart';

// The expected files are what the LintCrux 2.0 Yosys check engine chose for a
// finding without a source citation (its `_resolveLocation` at the v2.0.0
// tag): `<module:NAME>` for the first `\NAME` the message quotes, else
// `<yosys>`.
void main() {
  test('a latch: the first module its message quotes', () {
    expect(
      earlierFindingFile(
        'yosys/latch-inferred',
        r"Latch inferred for signal `\top.\q' from process "
            r"`\top.$proc$top.v:7$1': $auto$proc_dlatch.cc:559:proc_dlatch$4",
      ),
      '<module:top>',
    );
  });

  test('a loop whose message quotes no module: <yosys>', () {
    expect(
      earlierFindingFile('yosys/logic-loop', 'found logic loop in module top:'),
      '<yosys>',
    );
  });

  test('a loop whose message quotes one: that module', () {
    expect(
      earlierFindingFile('yosys/logic-loop', r'found logic loop in module \m:'),
      '<module:m>',
    );
  });

  // The 2.0 id of the check summary is what its word heuristic derived from
  // `Found 1 problems in 'check -assert'.` (the count, a number, is skipped),
  // as the golden of the loop_and_latch case at the v2.0.0 tag carried it.
  group('earlierFindingIdentity', () {
    test('the check -assert summary: 2.0 named it found-problems-in-check, '
        'at <yosys>', () {
      expect(
        earlierFindingIdentity(
          'yosys/check-summary',
          "Found 1 problems in 'check -assert'.",
        ),
        (ruleId: 'yosys/found-problems-in-check', file: '<yosys>'),
      );
    });

    test('the older summary wording was check-summary in 2.0: null', () {
      expect(
        earlierFindingIdentity(
          'yosys/check-summary',
          'Found and reported 2 problems.',
        ),
        isNull,
      );
    });

    test('a moved finding keeps its rule and takes its 2.0 file', () {
      expect(
        earlierFindingIdentity(
          'yosys/logic-loop',
          'found logic loop in module top:',
        ),
        (ruleId: 'yosys/logic-loop', file: '<yosys>'),
      );
    });

    test('any other finding: null', () {
      expect(
        earlierFindingIdentity('yosys/undriven-wire', r'Wire \top.\u'),
        isNull,
      );
      expect(
        earlierFindingIdentity(
          'verilator/UNUSEDSIGNAL',
          "Found 1 problems in 'check -assert'.",
        ),
        isNull,
      );
    });
  });

  test('every other rule kept its location: null', () {
    for (final rule in const [
      'yosys/undriven-wire',
      'yosys/multiple-drivers',
      'yosys/found-problems-in-check',
      'verilator/LATCH',
    ]) {
      expect(earlierFindingFile(rule, r'Wire \top.\u'), isNull, reason: rule);
    }
  });
}
