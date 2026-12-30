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
