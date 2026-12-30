// Copyright 2026 Ferrite Engineering LLC
// SPDX-License-Identifier: Apache-2.0

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:lintcrux/services/engines/netlist/enable_netlist_reader.dart';
import 'package:lintcrux/services/engines/netlist/enable_rules.dart';
import 'package:path/path.dart' as p;

// Mutation proof for the three decisions of lintcrux#72's rules (standing
// rule 8): the driver classification (what drives a bit), the threshold
// comparison (when an enable has enough registers) and the point-of-use
// exemption (an AND of flops and inputs). Each is replaced by a deliberately
// broken variant through the rules' test parameters, and the oracles must
// reject it. The real code passes the same oracles.
//
// The oracles are the expected findings on the recorded netlists, from the
// issue and the RTL (PROVENANCE.md beside the fixtures):
// - strobe.sv in name mode: exactly one finding, `tick_bad` on line 13;
// - fanout.sv in structural mode at 4: exactly the compare on line 34; at 5:
//   nothing; at 3: lines 34 and 41;
// - gate.sv in structural mode at 4 and at 1: exactly the compare gated by
//   an input on line 40;
// and, on a netlist written by hand (_kinds), the strobes driven by a black
// box, a constant and nothing pass while the one driven by a latch is
// reported, in both modes.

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

bool _gateOracle(
  EnableNetlistScan scan, {
  bool Function(EnableNetlistScan, int) gateAtUse = EnableDrivers.isGateAtUse,
}) {
  List<int?> lines(int n) => EnableFromLogicRule.findings(
    scan,
    n,
    gateAtUse: gateAtUse,
  ).map((f) => f.span?.line).toList();
  return _same(lines(4), <int>[40]) && _same(lines(1), <int>[40]);
}

// A netlist written by hand in the Yosys JSON format. Four strobes, each the
// enable of one register: `bb_stb` is the Q of a vendor flip-flop Yosys has
// no definition for (a black box with port directions), `const_stb` is tied
// to 0, `float_stb` is driven by nothing, `lat_stb` is a `$dlatch`'s Q. Read
// off the netlist: only `lat_stb` comes from logic (a latch is not a flop).
const _kinds = r'''
{"modules": {"m": {
  "attributes": {"top": "00000000000000000000000000000001"},
  "ports": {"clk": {"direction": "input", "bits": [2]},
            "d": {"direction": "input", "bits": [3]},
            "g": {"direction": "input", "bits": [4]}},
  "cells": {
    "vff": {"type": "SB_DFF", "attributes": {"src": "k.sv:6.3"},
            "port_directions": {"C": "input", "D": "input", "Q": "output"},
            "connections": {"C": [2], "D": [3], "Q": [10]}},
    "lat": {"type": "$dlatch", "attributes": {"src": "k.sv:9.3"},
            "port_directions": {"EN": "input", "D": "input", "Q": "output"},
            "connections": {"EN": [4], "D": [3], "Q": [13]}},
    "r0": {"type": "$dffe", "attributes": {"src": "k.sv:12.3"},
           "port_directions": {"CLK": "input", "D": "input", "EN": "input", "Q": "output"},
           "connections": {"CLK": [2], "D": [3], "EN": [10], "Q": [20]}},
    "r1": {"type": "$dffe", "attributes": {"src": "k.sv:13.3"},
           "port_directions": {"CLK": "input", "D": "input", "EN": "input", "Q": "output"},
           "connections": {"CLK": [2], "D": [3], "EN": ["0"], "Q": [21]}},
    "r2": {"type": "$dffe", "attributes": {"src": "k.sv:14.3"},
           "port_directions": {"CLK": "input", "D": "input", "EN": "input", "Q": "output"},
           "connections": {"CLK": [2], "D": [3], "EN": [12], "Q": [22]}},
    "r3": {"type": "$dffe", "attributes": {"src": "k.sv:15.3"},
           "port_directions": {"CLK": "input", "D": "input", "EN": "input", "Q": "output"},
           "connections": {"CLK": [2], "D": [3], "EN": [13], "Q": [23]}}
  },
  "netnames": {
    "bb_stb": {"hide_name": 0, "bits": [10], "attributes": {"src": "k.sv:2.1"}},
    "const_stb": {"hide_name": 0, "bits": ["0"], "attributes": {"src": "k.sv:3.1"}},
    "float_stb": {"hide_name": 0, "bits": [12], "attributes": {"src": "k.sv:4.1"}},
    "lat_stb": {"hide_name": 0, "bits": [13], "attributes": {"src": "k.sv:5.1"}}
  }
}}}''';

bool _kindsOracle(EnableNetlistScan scan, {required _Classify classify}) {
  final named = StrobeFromLogicRule.findings(
    scan,
    StrobeNamePatterns(const <String>['*_stb']),
    classify: classify,
  );
  final structural = EnableFromLogicRule.findings(
    scan,
    1,
    classify: classify,
  );
  bool onlyTheLatch(List<EnableFinding> f) =>
      f.length == 1 &&
      f.single.driverType == r'$dlatch' &&
      f.single.span?.line == 9;
  return onlyTheLatch(named) &&
      named.single.signal == 'lat_stb' &&
      onlyTheLatch(structural);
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
  final gate = _scan('gate');
  final kinds = const EnableNetlistReader().readString(_kinds);
  final names = StrobeNamePatterns(StrobeNamePatterns.defaults);

  test('the real decisions pass every oracle', () {
    expect(_strobeOracle(StrobeFromLogicRule.findings(strobe, names)), isTrue);
    expect(_fanoutOracle(fanout), isTrue);
    expect(_gateOracle(gate), isTrue);
    expect(_kindsOracle(kinds, classify: EnableDrivers.classify), isTrue);
  });

  test('the hand-written netlist classifies as read off it', () {
    DriverKind kind(int bit) => EnableDrivers.classify(kinds, bit).kind;
    expect(kind(10), DriverKind.blackBox);
    expect(kind(ConstantBit.zero), DriverKind.constant);
    expect(kind(12), DriverKind.undriven);
    expect(kind(13), DriverKind.logic);
    expect(EnableNetlistScan.isFlopType(r'$dlatch'), isFalse);
    expect(EnableDrivers.describe(r'$dlatch'), 'a latch');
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

    for (final kind in <DriverKind>[
      DriverKind.blackBox,
      DriverKind.constant,
      DriverKind.undriven,
    ]) {
      test('${kind.name} taken for logic is caught (its strobe would be '
          'reported)', () {
        final mutant = _reclassify(kind, DriverKind.logic);
        expect(_kindsOracle(kinds, classify: mutant), isFalse);
      });
    }

    test('a latch taken for a flop is caught (lat_stb would pass)', () {
      BitDriver latchAsFlop(EnableNetlistScan s, int bit) {
        final d = EnableDrivers.classify(s, bit);
        final cell = d.cell;
        if (cell != null && s.cells[cell].type.contains('latch')) {
          return BitDriver(DriverKind.flop, cell: cell, bit: d.bit);
        }
        return d;
      }

      expect(_kindsOracle(kinds, classify: latchAsFlop), isFalse);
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

  group('point-of-use exemption', () {
    test('dropping it is caught (the blocks under `tick_ok & run` would be '
        'reported)', () {
      expect(_gateOracle(gate, gateAtUse: (_, _) => false), isFalse);
    });

    test('passing every AND, whatever its terms, is caught (the compare '
        'gated by an input would be silent)', () {
      bool anyAnd(EnableNetlistScan s, int bit) {
        final cell = EnableDrivers.classify(s, bit).cell;
        if (cell == null) return false;
        final type = s.cells[cell].type;
        return type == r'$and' || type == r'$logic_and';
      }

      expect(_gateOracle(gate, gateAtUse: anyAnd), isFalse);
    });

    test('not checking the terms is caught (a compare taken for an input '
        'inside the AND)', () {
      // The exemption with its own classification of the terms broken: a
      // compare answered as an input, which it must never be.
      bool loose(EnableNetlistScan s, int bit) => EnableDrivers.isGateAtUse(
        s,
        bit,
        classify: (s2, b) {
          final d = EnableDrivers.classify(s2, b);
          final cell = d.cell;
          if (b != bit && cell != null && s2.cells[cell].type == r'$eq') {
            return BitDriver(DriverKind.input, bit: d.bit);
          }
          return d;
        },
      );

      expect(_gateOracle(gate, gateAtUse: loose), isFalse);
    });
  });
}
