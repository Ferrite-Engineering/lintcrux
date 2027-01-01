// Copyright 2026 Ferrite Engineering LLC
// SPDX-License-Identifier: Apache-2.0

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:lintcrux/services/engines/netlist/enable_netlist_reader.dart';
import 'package:lintcrux/services/engines/netlist/enable_rules.dart';
import 'package:path/path.dart' as p;

// Mutation proof for the decisions of lintcrux#72's rules (standing rule 8):
// the driver classification (what drives a bit), the threshold comparison
// (when an enable has enough registers), the point-of-use exemption (an AND
// of flops and inputs), and for counter ticks the counter test (a register
// that steps itself), the counter compare (a counter against a constant),
// the counter-tick test (a compare, or an AND with one) and the tick
// threshold (two registers). Each is replaced by a deliberately broken
// variant through the rules' test parameters, and the oracles must reject
// it. The real code passes the same oracles.
//
// The oracles are the expected findings on the recorded netlists, from the
// issue and the RTL (PROVENANCE.md beside the fixtures):
// - strobe.sv in name mode: exactly one finding, `tick_bad` on line 13; in
//   structural mode at 4: nothing (`tick_bad` is a counter tick over one
//   register);
// - fanout.sv in structural mode at 4 and at 8: exactly the counter compares
//   on lines 34 and 41;
// - gate.sv in structural mode at 4 and at 1: exactly the compare gated by
//   an input on line 40;
// - tick.sv in structural mode at 4: exactly the counter ticks on lines 30,
//   35 and 40, over two registers each;
// - decode.sv in structural mode at 5: exactly the state decode on line 20;
//   at 6: nothing;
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
}) {
  List<int?> lines(int n) => EnableFromLogicRule.findings(
    scan,
    n,
    classify: classify,
  ).map((f) => f.span?.line).toList();
  return _same(lines(4), <int>[34, 41]) && _same(lines(8), <int>[34, 41]);
}

typedef _Tick = bool Function(EnableNetlistScan, int, Set<int>);

/// The structural findings of [scan] at [n] with the counter-tick
/// decisions replaced as given.
List<int?> _lines(
  EnableNetlistScan scan,
  int n, {
  bool Function(int, int) meets = EnableFromLogicRule.meetsThreshold,
  int tickThreshold = EnableFromLogicRule.counterTickThreshold,
  Set<int> Function(EnableNetlistScan) counters = EnableDrivers.counterBits,
  _Tick counterTick = EnableDrivers.isCounterTick,
}) => EnableFromLogicRule.findings(
  scan,
  n,
  meets: meets,
  tickThreshold: tickThreshold,
  counters: counters,
  counterTick: counterTick,
).map((f) => f.span?.line).toList();

bool _tickOracle(
  EnableNetlistScan scan, {
  bool Function(int, int) meets = EnableFromLogicRule.meetsThreshold,
  int tickThreshold = EnableFromLogicRule.counterTickThreshold,
  Set<int> Function(EnableNetlistScan) counters = EnableDrivers.counterBits,
  _Tick counterTick = EnableDrivers.isCounterTick,
}) => _same(
  _lines(
    scan,
    4,
    meets: meets,
    tickThreshold: tickThreshold,
    counters: counters,
    counterTick: counterTick,
  ),
  <int>[30, 35, 40],
);

bool _decodeOracle(
  EnableNetlistScan scan, {
  bool Function(int, int) meets = EnableFromLogicRule.meetsThreshold,
  int tickThreshold = EnableFromLogicRule.counterTickThreshold,
  Set<int> Function(EnableNetlistScan) counters = EnableDrivers.counterBits,
  _Tick counterTick = EnableDrivers.isCounterTick,
}) {
  List<int?> at(int n) => _lines(
    scan,
    n,
    meets: meets,
    tickThreshold: tickThreshold,
    counters: counters,
    counterTick: counterTick,
  );
  return _same(at(5), <int>[20]) && at(6).isEmpty;
}

/// The structural rule at 4 is silent on strobe.sv: `tick_bad` is a counter
/// tick over one register.
bool _strobeStructuralOracle(
  EnableNetlistScan scan, {
  int tickThreshold = EnableFromLogicRule.counterTickThreshold,
}) => _lines(scan, 4, tickThreshold: tickThreshold).isEmpty;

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
  final tick = _scan('tick');
  final decode = _scan('decode');
  final kinds = const EnableNetlistReader().readString(_kinds);
  final names = StrobeNamePatterns(StrobeNamePatterns.defaults);

  test('the real decisions pass every oracle', () {
    expect(_strobeOracle(StrobeFromLogicRule.findings(strobe, names)), isTrue);
    expect(_strobeStructuralOracle(strobe), isTrue);
    expect(_fanoutOracle(fanout), isTrue);
    expect(_gateOracle(gate), isTrue);
    expect(_tickOracle(tick), isTrue);
    expect(_decodeOracle(decode), isTrue);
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
    test('strictly greater is caught (five registers at five, and a tick of '
        'two at two, would be silent)', () {
      expect(_decodeOracle(decode, meets: (r, n) => r > n), isFalse);
      expect(_tickOracle(tick, meets: (r, n) => r > n), isFalse);
    });

    test('one short is caught (five registers at six would be reported)', () {
      expect(_decodeOracle(decode, meets: (r, n) => r >= n - 1), isFalse);
    });

    test('ignoring the threshold is caught', () {
      expect(_decodeOracle(decode, meets: (_, _) => true), isFalse);
      expect(_tickOracle(tick, meets: (_, _) => true), isFalse);
    });
  });

  group('tick threshold', () {
    test('ticks at the project threshold are caught (the two-register ticks '
        'would be silent at four)', () {
      expect(_tickOracle(tick, tickThreshold: 4), isFalse);
    });

    test('one more register is caught (two registers would be short)', () {
      expect(_tickOracle(tick, tickThreshold: 3), isFalse);
    });

    test('one fewer register is caught (tick_bad, over one register, would '
        'be reported at four)', () {
      expect(_strobeStructuralOracle(strobe, tickThreshold: 1), isFalse);
    });
  });

  group('counter test', () {
    test('no counters is caught (no tick would be found)', () {
      expect(_tickOracle(tick, counters: (_) => const <int>{}), isFalse);
    });

    Set<int> everyFlop(EnableNetlistScan s) => <int>{
      for (final c in s.cells)
        if (c.isFlop) ...c.q,
    };

    test('every register a counter is caught (the state decode would be a '
        'tick and reported at six; `nxt == 5` at four)', () {
      expect(_decodeOracle(decode, counters: everyFlop), isFalse);
      expect(_tickOracle(tick, counters: everyFlop), isFalse);
    });

    test('any adder with a constant is caught (`nxt`, loaded with `held` '
        'plus one, would be a counter)', () {
      Set<int> anyAdder(EnableNetlistScan s) => EnableDrivers.counterBits(
        s,
        isStep: (scan, cell, own, flopQ) =>
            EnableNetlistScan.stepTypes.contains(cell.type),
      );
      expect(_tickOracle(tick, counters: anyAdder), isFalse);
    });

    test('another register plus a constant is caught (`nxt` would be a '
        'counter)', () {
      Set<int> anyFlopStep(EnableNetlistScan s) => EnableDrivers.counterBits(
        s,
        isStep: (scan, cell, own, flopQ) =>
            EnableDrivers.isStepOf(scan, cell, flopQ, flopQ),
      );
      expect(_tickOracle(tick, counters: anyFlopStep), isFalse);
    });

    test('not walking back through a multiplexer is caught', () {
      // A netlist written by hand in the Yosys JSON format: `c` wraps
      // through a `$mux` (as `opt_dff` leaves a wrap it cannot make a
      // reset), and its compare with a constant enables two registers.
      const json = r'''
{"modules": {"m": {
  "attributes": {"top": "1"},
  "ports": {"clk": {"direction": "input", "bits": [2]},
            "w": {"direction": "input", "bits": [3]},
            "d": {"direction": "input", "bits": [4]}},
  "cells": {
    "c": {"type": "$dff",
          "port_directions": {"CLK": "input", "D": "input", "Q": "output"},
          "connections": {"CLK": [2], "D": [20, 21], "Q": [10, 11]}},
    "s": {"type": "$add", "attributes": {"src": "m.sv:3.1"},
          "port_directions": {"A": "input", "B": "input", "Y": "output"},
          "connections": {"A": [10, 11], "B": ["1", "0"], "Y": [30, 31]}},
    "x": {"type": "$mux", "attributes": {"src": "m.sv:3.2"},
          "port_directions": {"A": "input", "B": "input", "S": "input", "Y": "output"},
          "connections": {"A": [30, 31], "B": ["0", "0"], "S": [3], "Y": [20, 21]}},
    "k": {"type": "$eq", "attributes": {"src": "m.sv:5.1"},
          "port_directions": {"A": "input", "B": "input", "Y": "output"},
          "connections": {"A": [10, 11], "B": ["1", "1"], "Y": [40]}},
    "r0": {"type": "$dffe", "attributes": {"src": "m.sv:6.1"},
           "port_directions": {"CLK": "input", "D": "input", "EN": "input", "Q": "output"},
           "connections": {"CLK": [2], "D": [4], "EN": [40], "Q": [50]}},
    "r1": {"type": "$dffe", "attributes": {"src": "m.sv:6.1"},
           "port_directions": {"CLK": "input", "D": "input", "EN": "input", "Q": "output"},
           "connections": {"CLK": [2], "D": [50], "EN": [40], "Q": [51]}}
  },
  "netnames": {}
}}}''';
      final scan = const EnableNetlistReader().readString(json);
      expect(_lines(scan, 4), <int>[5]);
      // The mutant: a step only straight on D, never through a multiplexer.
      Set<int> noWalk(EnableNetlistScan s) {
        final out = <int>{};
        for (final c in s.cells) {
          if (!c.isFlop || c.d.isEmpty) continue;
          final i = s.driverOf[c.d.first];
          if (i == null) continue;
          final own = c.q.toSet();
          if (EnableDrivers.isStepOf(s, s.cells[i], own, own)) out.addAll(own);
        }
        return out;
      }

      expect(_lines(scan, 4, counters: noWalk), isEmpty);
    });
  });

  group('counter compare', () {
    _Tick withCompare(bool Function(EnableNetlistScan, int, Set<int>) c) =>
        (s, bit, counters) =>
            EnableDrivers.isCounterTick(s, bit, counters, compare: c);

    test('accepting a signal on the other side is caught (`cnt == limit` '
        'would be a tick)', () {
      bool eitherSide(EnableNetlistScan s, int index, Set<int> counters) {
        final cell = s.cells[index];
        return EnableNetlistScan.compareTypes.contains(cell.type) &&
            cell.operands.any(
              (o) => o.any(
                (b) => counters.contains(EnableDrivers.root(s, b)),
              ),
            );
      }

      expect(_tickOracle(tick, counterTick: withCompare(eitherSide)), isFalse);
    });

    test(r'two-operand compares only is caught (`down == 0`, a $logic_not, '
        'would be silent)', () {
      bool twoOperand(EnableNetlistScan s, int index, Set<int> counters) =>
          EnableNetlistScan.compareTypes.contains(s.cells[index].type) &&
          EnableDrivers.isCounterCompare(s, index, counters);
      expect(_tickOracle(tick, counterTick: withCompare(twoOperand)), isFalse);
    });

    test("the constant on the B side only is caught (`2'd3 == cnt` over two "
        'registers would be silent)', () {
      // A netlist written by hand in the Yosys JSON format: `c` counts up,
      // and its compare with the constant on the A side enables two
      // registers. None of the recorded fixtures puts the constant there.
      const json = r'''
{"modules": {"m": {
  "attributes": {"top": "1"},
  "ports": {"clk": {"direction": "input", "bits": [2]},
            "d": {"direction": "input", "bits": [4]}},
  "cells": {
    "c": {"type": "$dff",
          "port_directions": {"CLK": "input", "D": "input", "Q": "output"},
          "connections": {"CLK": [2], "D": [20, 21], "Q": [10, 11]}},
    "s": {"type": "$add", "attributes": {"src": "m.sv:3.1"},
          "port_directions": {"A": "input", "B": "input", "Y": "output"},
          "connections": {"A": [10, 11], "B": ["1", "0"], "Y": [20, 21]}},
    "k": {"type": "$eq", "attributes": {"src": "m.sv:5.1"},
          "port_directions": {"A": "input", "B": "input", "Y": "output"},
          "connections": {"A": ["1", "1"], "B": [10, 11], "Y": [40]}},
    "r0": {"type": "$dffe", "attributes": {"src": "m.sv:6.1"},
           "port_directions": {"CLK": "input", "D": "input", "EN": "input", "Q": "output"},
           "connections": {"CLK": [2], "D": [4], "EN": [40], "Q": [50]}},
    "r1": {"type": "$dffe", "attributes": {"src": "m.sv:6.1"},
           "port_directions": {"CLK": "input", "D": "input", "EN": "input", "Q": "output"},
           "connections": {"CLK": [2], "D": [50], "EN": [40], "Q": [51]}}
  },
  "netnames": {}
}}}''';
      final scan = const EnableNetlistReader().readString(json);
      expect(_lines(scan, 4), <int>[5]);
      // The mutant: a two-operand compare counts only with the constant on
      // the B side (the A side a counter), as `cnt == 2'd3` reads.
      bool constantOnB(EnableNetlistScan s, int index, Set<int> counters) {
        final cell = s.cells[index];
        final ops = cell.operands;
        if (EnableNetlistScan.compareTypes.contains(cell.type) &&
            ops.length == 2 &&
            !ops[1].every(
              (b) => ConstantBit.isConstant(EnableDrivers.root(s, b)),
            )) {
          return false;
        }
        return EnableDrivers.isCounterCompare(s, index, counters);
      }

      expect(_lines(scan, 4, counterTick: withCompare(constantOnB)), isEmpty);
    });

    test('any cell taken for a counter compare is caught (the state decode '
        'would be a tick)', () {
      expect(
        _decodeOracle(decode, counterTick: withCompare((_, _, _) => true)),
        isFalse,
      );
    });
  });

  group('counter-tick test', () {
    test('never a tick is caught', () {
      expect(_tickOracle(tick, counterTick: (_, _, _) => false), isFalse);
    });

    test('every logic driver a tick is caught (the state decode would be '
        'reported at six)', () {
      expect(_decodeOracle(decode, counterTick: (_, _, _) => true), isFalse);
    });

    test('not looking inside an AND is caught (`run & (cnt == 7)` would be '
        'silent)', () {
      bool topOnly(EnableNetlistScan s, int bit, Set<int> counters) {
        final cell = EnableDrivers.classify(s, bit).cell;
        return cell != null &&
            EnableDrivers.isCounterCompare(s, cell, counters);
      }

      expect(_tickOracle(tick, counterTick: topOnly), isFalse);
    });

    test('any other term beside the counter compare in an AND is caught (the '
        'state decode ANDed with a count, line 68, would be a tick)', () {
      bool loose(EnableNetlistScan s, int bit, Set<int> counters) {
        bool term(int b, int depth) {
          final d = EnableDrivers.classify(s, b);
          final index = d.cell;
          if (d.kind != DriverKind.logic || index == null) return false;
          if (EnableDrivers.isCounterCompare(s, index, counters)) return true;
          final cell = s.cells[index];
          return (cell.type == r'$and' || cell.type == r'$logic_and') &&
              cell.operands.length == 2 &&
              cell.operands.every((o) => o.length == 1) &&
              depth < EnableDrivers.maxGateDepth &&
              cell.operands.any((o) => term(o.single, depth + 1));
        }

        return term(bit, 0);
      }

      expect(_tickOracle(tick, counterTick: loose), isFalse);
    });

    test('every AND taken for a tick, whatever its terms, is caught (an AND '
        'of an input compare and an input would be reported at four)', () {
      bool anyAnd(EnableNetlistScan s, int bit, Set<int> counters) {
        final cell = EnableDrivers.classify(s, bit).cell;
        if (cell == null) return false;
        final type = s.cells[cell].type;
        return type == r'$and' ||
            type == r'$logic_and' ||
            EnableDrivers.isCounterTick(s, bit, counters);
      }

      // An AND of two signals that are not counter compares, over two
      // registers: a netlist written by hand in the Yosys JSON format.
      const json = r'''
{"modules": {"m": {
  "attributes": {"top": "1"},
  "ports": {"clk": {"direction": "input", "bits": [2]},
            "a": {"direction": "input", "bits": [3, 4]},
            "b": {"direction": "input", "bits": [5]},
            "d": {"direction": "input", "bits": [6]}},
  "cells": {
    "k": {"type": "$eq", "attributes": {"src": "m.sv:4.1"},
          "port_directions": {"A": "input", "B": "input", "Y": "output"},
          "connections": {"A": [3, 4], "B": ["1", "0"], "Y": [40]}},
    "g": {"type": "$and", "attributes": {"src": "m.sv:4.2"},
          "port_directions": {"A": "input", "B": "input", "Y": "output"},
          "connections": {"A": [40], "B": [5], "Y": [41]}},
    "r0": {"type": "$dffe", "attributes": {"src": "m.sv:5.1"},
           "port_directions": {"CLK": "input", "D": "input", "EN": "input", "Q": "output"},
           "connections": {"CLK": [2], "D": [6], "EN": [41], "Q": [50]}},
    "r1": {"type": "$dffe", "attributes": {"src": "m.sv:5.1"},
           "port_directions": {"CLK": "input", "D": "input", "EN": "input", "Q": "output"},
           "connections": {"CLK": [2], "D": [50], "EN": [41], "Q": [51]}}
  },
  "netnames": {}
}}}''';
      final scan = const EnableNetlistReader().readString(json);
      expect(_lines(scan, 4), isEmpty);
      expect(_lines(scan, 4, counterTick: anyAnd), isNotEmpty);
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
