// Copyright 2026 Ferrite Engineering LLC
// SPDX-License-Identifier: Apache-2.0

import 'package:flutter_test/flutter_test.dart';
import 'package:lintcrux/services/engines/gatelevel/gate_level_checks.dart';

import 'gate_level_fixture_support.dart';

// The mutation proof (rule 8) for the gate-level checks: each decision is
// turned off in a deliberately broken variant, and the oracle (the README's
// complete set, `kTopExpected`) must then fail, at the row the decision
// protects. The flatten decision is the engine's, proved against a live
// Yosys in gate_level_engine_test.dart.

Set<String> _run(GateLevelCheckOptions options) => <String>{
  for (final f in checkGateLevelNetlist(
    read: readJsonFile(gateLevelFixture('top.flat.json')),
    library: fixtureLibrary(),
    inputs: fixtureInputs(),
    topModule: 'top',
    options: options,
  ))
    describeFinding(f),
};

void main() {
  test('the unbroken checks pass the oracle', () {
    expect(_run(const GateLevelCheckOptions()), kTopExpected);
  });

  test('dropping the no-output exemption reports u_fill and u_ant', () {
    final got = _run(
      const GateLevelCheckOptions(exemptCellsWithoutOutputs: false),
    );
    expect(got, isNot(kTopExpected));
    expect(got.difference(kTopExpected), {
      'dont-use-instance u_fill - 34',
      'dont-use-instance u_ant - 35',
    });
  });

  test('treating x as connected loses u_x', () {
    final got = _run(const GateLevelCheckOptions(undefinedBitsFloat: false));
    expect(got, isNot(kTopExpected));
    expect(kTopExpected.difference(got), {'floating-input u_x A 38'});
  });

  test("matching only a bit's first name loses u_alias", () {
    final got = _run(const GateLevelCheckOptions(matchEveryNameOfBit: false));
    expect(got, isNot(kTopExpected));
    expect(
      kTopExpected.difference(got),
      contains('input-tied-to-supply-net u_alias A 29'),
    );
  });

  test('dropping the tie-cell exemption reports u_tiemux and u_tiebuf', () {
    final got = _run(const GateLevelCheckOptions(exemptTieCells: false));
    expect(got, isNot(kTopExpected));
    expect(got.difference(kTopExpected), {
      'input-tied-to-constant u_tiemux EN 42',
      kTieBufUnlisted,
    });
  });

  test('ignoring the project tie-cell list reports u_tiebuf only', () {
    final got = <String>{
      for (final f in checkGateLevelNetlist(
        read: readJsonFile(gateLevelFixture('top.flat.json')),
        library: fixtureLibrary(),
        inputs: fixtureInputs(tieList: false),
        topModule: 'top',
      ))
        describeFinding(f),
    };
    expect(got, isNot(kTopExpected));
    expect(got.difference(kTopExpected), {kTieBufUnlisted});
  });

  test('matching supply names by prefix reports u_en', () {
    final got = _run(const GateLevelCheckOptions(exactSupplyNames: false));
    expect(got, isNot(kTopExpected));
    expect(got.difference(kTopExpected), {
      'input-tied-to-supply-net u_en A 31',
    });
  });
}
