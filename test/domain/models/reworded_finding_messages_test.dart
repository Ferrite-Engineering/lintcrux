// Copyright 2026 Ferrite Engineering LLC
// SPDX-License-Identifier: Apache-2.0

import 'package:flutter_test/flutter_test.dart';
import 'package:lintcrux/domain/models/reworded_finding_messages.dart';

// The messages LintCrux 1.2 spelled the British way read in their current
// words when a stored baseline or bookmark holds them, for their own rule
// only. Expected text is the 2.0 engine's own wording, written out here.
void main() {
  test('a 1.2 CDC summary reads "analyzed"', () {
    expect(
      currentFindingMessage(
        'cdc/summary',
        'CDC analysed 2 clock domain(s) (clk_a, clk_b) and found 2 '
            'crossing(s), 1 unsafe.',
      ),
      'CDC analyzed 2 clock domain(s) (clk_a, clk_b) and found 2 '
      'crossing(s), 1 unsafe.',
    );
  });

  test('the 1.2 "no top module" note reads "analyze"', () {
    expect(
      currentFindingMessage('cdc/analysis-note', 'no top module to analyse'),
      'no top module to analyze',
    );
  });

  test('a 1.2 unparsed constraint line reads "recognized"', () {
    expect(
      currentFindingMessage(
        'constraints/unparsed-line',
        'Line not recognised, so it was not checked: `set_foo bar`.',
      ),
      'Line not recognized, so it was not checked: `set_foo bar`.',
    );
  });

  test('the current words, and another rule, are left alone', () {
    expect(
      currentFindingMessage('cdc/summary', 'CDC analyzed 1 clock domain(s).'),
      isNull,
    );
    expect(
      currentFindingMessage(
        'verilator/WIDTH',
        'Line not recognised, so it was not checked: `x`.',
      ),
      isNull,
    );
  });
}
