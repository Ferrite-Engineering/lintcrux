// Copyright 2026 Ferrite Engineering LLC
// SPDX-License-Identifier: Apache-2.0

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:lintcrux/services/engines/netlist/flat_netlist_reader.dart';
import 'package:lintcrux/services/engines/netlist/unreset_control_rule.dart';
import 'package:path/path.dart' as p;

import 'unreset_control_expected.dart';

// Mutation proof (rule 8) for the two decisions of `netlist/unreset-control`:
// reachability (does the flop's value get to a control input) and the
// qualified mask (does a reset flop decide that control input without it).
// Each deliberately broken variant runs through the shipped rule over the
// recorded fixtures, and the oracle (the registers lintcrux#58 and the RTL
// name) must reject it. A mutant the oracle accepted would mean the tests
// could not tell that decision from a broken one.

typedef _Run = List<UnresetControlFinding> Function(FlatNetlist netlist);

final Map<String, FlatNetlist> _netlists = <String, FlatNetlist>{
  for (final design in expectedUnresetRegisters.keys)
    design: const FlatNetlistReader().readFile(
      File(p.join(unresetControlFixture, '$design.flat.json')),
    ),
};

/// The designs on which [run] disagrees with the oracle.
Set<String> _rejectedOn(_Run run) => <String>{
  for (final entry in expectedUnresetRegisters.entries)
    if (!_sameSet(
      <String>{for (final f in run(_netlists[entry.key]!)) f.register},
      entry.value,
    ))
      entry.key,
};

bool _sameSet(Set<String> a, Set<String> b) =>
    a.length == b.length && a.containsAll(b);

void main() {
  test('the shipped rule passes the oracle on every fixture', () {
    expect(_rejectedOn(UnresetControlRule.findings), isEmpty);
  });

  group('reachability', () {
    test('a mutant that never walks through a combinational cell is '
        "rejected: the issue's vld reaches its enable through gates", () {
      final rejected = _rejectedOn(
        (n) => UnresetControlRule.findings(
          n,
          reach: (cell, port, index) => const <int>[],
        ),
      );
      expect(rejected, containsAll(<String>['stall', 't_unmasked']));
    });

    test('a mutant that walks through multiplexer data inputs only is '
        'rejected', () {
      final rejected = _rejectedOn(
        (n) => UnresetControlRule.findings(
          n,
          reach: (cell, port, index) =>
              UnresetControlRule.muxCells.contains(
                cell.type,
              )
              ? UnresetControlRule.affectedOutputs(cell, port, index)
              : const <int>[],
        ),
      );
      expect(rejected, contains('stall'));
    });
  });

  group('the qualified mask', () {
    test('a mutant that ignores reset values (never masks) is rejected: the '
        "issue's t reports data", () {
      final rejected = _rejectedOn(
        (n) => UnresetControlRule.findings(n, useResetValues: false),
      );
      expect(rejected, <String>{'t', 't_sync'});
    });

    test('a mutant that does not taint the flop (masks everything) is '
        "rejected: the issue's first example goes silent", () {
      final rejected = _rejectedOn(
        (n) => UnresetControlRule.findings(n, seed: TaintValue.unknown),
      );
      expect(
        rejected,
        containsAll(<String>[
          'stall',
          't_unmasked',
          'noreset_ctrl',
          'sync_clear',
        ]),
      );
    });
  });
}
