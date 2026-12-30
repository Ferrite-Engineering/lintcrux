// Copyright 2026 Ferrite Engineering LLC
// SPDX-License-Identifier: Apache-2.0

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:lintcrux/services/engines/netlist/enable_netlist_reader.dart';
import 'package:lintcrux/services/engines/netlist/enable_rules.dart';
import 'package:path/path.dart' as p;

// Mutation proof for the two decisions of lintcrux#72's rules (standing rule
// 8): the driver classification (what drives a bit) and the threshold
// comparison (when an enable has enough registers). Each is replaced by a
// deliberately broken variant through the rules' test parameters, and the
// oracles must reject it. The real code passes the same oracles.
//
// The oracles are the expected findings on the recorded netlists, from the
// issue and the RTL (PROVENANCE.md beside the fixtures):
// - strobe.sv in name mode: exactly one finding, `tick_bad` on line 13;
// - fanout.sv in structural mode at 4: exactly the compare on line 34; at 5:
//   nothing; at 3: lines 34 and 41.

const _fixture = 'test/fixtures/systemverilog/netlist_strobe';

EnableNetlistScan _scan(String design) => const EnableNetlistReader().readFile(
  File(p.join(_fixture, '$design.flat.json')),
);

typedef _Classify = BitDriver Function(EnableNetlistScan, int);

bool _strobeOracle(List<EnableFinding> findings) =>
    findings.length == 1 &&
    findings.single.signal == 'tick_bad' &&
    findings.single.span?.line == 13;

bool _fanoutOracle(
  EnableNetlistScan scan, {
  _Classify classify = EnableDrivers.classify,
  bool Function(int, int) meets = EnableFromLogicRule.meetsThreshold,
}) {
  List<int?> lines(int n) => EnableFromLogicRule.findings(
    scan,
    n,
    classify: classify,
    meets: meets,
  ).map((f) => f.span?.line).toList();
  final at3 = lines(3)..sort();
  return _same(lines(4), <int>[34]) &&
      lines(5).isEmpty &&
      _same(at3, <int>[34, 41]);
}

bool _same(List<int?> a, List<int> b) =>
    a.length == b.length &&
    <int>[for (var i = 0; i < a.length; i++) i].every((i) => a[i] == b[i]);

/// The real classification with one kind of driver answered as [as].
_Classify _reclassify(DriverKind from, DriverKind as) => (scan, bit) {
  final d = EnableDrivers.classify(scan, bit);
  return d.kind == from ? BitDriver(as, cell: d.cell, bit: d.bit) : d;
};

void main() {
  final strobe = _scan('strobe');
  final fanout = _scan('fanout');
  final names = StrobeNamePatterns(StrobeNamePatterns.defaults);

  test('the real decisions pass every oracle', () {
    expect(_strobeOracle(StrobeFromLogicRule.findings(strobe, names)), isTrue);
    expect(_fanoutOracle(fanout), isTrue);
  });

  group('driver classification', () {
    test('a flop taken for logic is caught (tick_ok and the flop-driven '
        'enable would be reported)', () {
      final mutant = _reclassify(DriverKind.flop, DriverKind.logic);
      expect(
        _strobeOracle(
          StrobeFromLogicRule.findings(strobe, names, classify: mutant),
        ),
        isFalse,
      );
      expect(_fanoutOracle(fanout, classify: mutant), isFalse);
    });

    test('logic taken for a flop is caught (nothing would be reported)', () {
      final mutant = _reclassify(DriverKind.logic, DriverKind.flop);
      expect(
        _strobeOracle(
          StrobeFromLogicRule.findings(strobe, names, classify: mutant),
        ),
        isFalse,
      );
      expect(_fanoutOracle(fanout, classify: mutant), isFalse);
    });

    test('an input taken for logic is caught (the input-driven enable would '
        'be reported)', () {
      final mutant = _reclassify(DriverKind.input, DriverKind.logic);
      expect(_fanoutOracle(fanout, classify: mutant), isFalse);
    });

    test(r'not looking through $pos and $buf is caught', () {
      // A netlist written by hand in the Yosys JSON format, with a `$pos`
      // between the compare and the enable. Looking through it finds the
      // compare; the mutant stops at the `$pos` and lets a wire pass as a
      // flop would.
      const json = r'''
{"modules": {"m": {
  "attributes": {"top": "00000000000000000000000000000001"},
  "ports": {"a": {"direction": "input", "bits": [2, 3]},
            "clk": {"direction": "input", "bits": [4]}},
  "cells": {
    "cmp": {"type": "$eq", "attributes": {"src": "m.sv:5.1"},
            "port_directions": {"A": "input", "B": "input", "Y": "output"},
            "connections": {"A": [2], "B": [3], "Y": [10]}},
    "w": {"type": "$pos",
          "port_directions": {"A": "input", "Y": "output"},
          "connections": {"A": [10], "Y": [11]}},
    "q": {"type": "$dffe",
          "port_directions": {"CLK": "input", "D": "input", "EN": "input", "Q": "output"},
          "connections": {"CLK": [4], "D": [2], "EN": [11], "Q": [12]}}
  },
  "netnames": {"tick": {"hide_name": 0, "bits": [11], "attributes": {"src": "m.sv:2.1"}}}
}}}''';
      final scan = const EnableNetlistReader().readString(json);
      expect(EnableDrivers.root(scan, 11), 10);
      final real = StrobeFromLogicRule.findings(scan, names);
      expect(real.single.driverType, r'$eq');
      // The mutant: no looking through, and a wire's output counts as a
      // pass, as a flop's would.
      BitDriver noLookThrough(EnableNetlistScan s, int bit) {
        final cell = s.driverOf[bit];
        if (cell != null && s.cells[cell].type == r'$pos') {
          return BitDriver(DriverKind.flop, cell: cell, bit: bit);
        }
        return EnableDrivers.classify(s, bit);
      }

      expect(
        StrobeFromLogicRule.findings(scan, names, classify: noLookThrough),
        isEmpty,
      );
    });
  });

  group('threshold comparison', () {
    test('strictly greater is caught (four registers at four would be '
        'silent)', () {
      expect(_fanoutOracle(fanout, meets: (r, n) => r > n), isFalse);
    });

    test('one short is caught (three registers at four would be reported)', () {
      expect(_fanoutOracle(fanout, meets: (r, n) => r >= n - 1), isFalse);
    });

    test('ignoring the threshold is caught', () {
      expect(_fanoutOracle(fanout, meets: (_, _) => true), isFalse);
    });
  });
}
