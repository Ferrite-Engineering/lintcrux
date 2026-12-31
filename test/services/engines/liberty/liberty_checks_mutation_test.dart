// Copyright 2026 Ferrite Engineering LLC
// SPDX-License-Identifier: Apache-2.0

import 'package:flutter_test/flutter_test.dart';
import 'package:lintcrux/services/engines/liberty/liberty_checks.dart';

import 'liberty_fixture_support.dart';

/// The mutation proof of the library checks: each decision, turned off,
/// makes the README oracle fail at the row that decision exists for. A
/// check whose oracle still passed with the decision broken would not be
/// tested by it.
void main() {
  final tt = fixture('fx_tt.lib');
  final ss = fixture('fx_ss.lib');
  final ff = fixture('fx_ff.lib');
  final groups = <String, List<String>>{
    'default': <String>[tt, ss, ff],
  };

  List<Expected> run(LibertyCheckOptions options) =>
      sorted(asExpected(checkLibertyGroups(groups, options: options)));

  final oracle = sorted(threeCornerExpected());

  test('the unbroken checks meet the oracle', () {
    expect(run(const LibertyCheckOptions()), oracle);
  });

  test('without the truth-table compare, row 4 is reported', () {
    final got = run(
      const LibertyCheckOptions(compareFunctionsByTruthTable: false),
    );
    expect(got, isNot(oracle));
    final extra = got.where((e) => !oracle.contains(e)).toList();
    expect(extra, hasLength(1));
    expect(extra.single.rule, LibertyRules.pinMismatch);
    expect(extra.single.file, ss);
  });

  test('without the constant-output exemption, row 9 is reported', () {
    final got = run(const LibertyCheckOptions(exemptConstantOutputs: false));
    expect(got, isNot(oracle));
    final extra = got.where((e) => !oracle.contains(e)).toList();
    // TIEHI and TIELO in each of the three corners.
    expect(extra, hasLength(6));
    expect(
      extra.map((e) => e.rule).toSet(),
      <String>{
        LibertyRules.missingRelatedPowerPin,
        LibertyRules.missingRelatedGroundPin,
      },
    );
  });

  test('comparing a function that has its own finding reports row 12', () {
    final got = run(
      const LibertyCheckOptions(skipFunctionsWithOwnFinding: false),
    );
    expect(got, isNot(oracle));
    final extra = got.where((e) => !oracle.contains(e)).toList();
    expect(extra, hasLength(1));
    expect(extra.single.rule, LibertyRules.pinMismatch);
    expect(extra.single.file, ff);
  });

  test('without the pg_pin comparison, rows 5 and 6 go missing', () {
    final got = run(
      const LibertyCheckOptions(checkPgPinsAcrossCorners: false),
    );
    expect(got, isNot(oracle));
    final missing = oracle.where((e) => !got.contains(e)).toList();
    expect(missing.map((e) => e.rule).toSet(), <String>{
      LibertyRules.pgPinMismatch,
    });
    expect(missing, hasLength(2));
  });
}
