// Copyright 2026 Ferrite Engineering LLC
// SPDX-License-Identifier: Apache-2.0

import 'dart:io';

import 'package:crux_netlist/crux_netlist.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lintcrux/services/engines/cdc/cdc_netlist_reader.dart';
import 'package:lintcrux/services/engines/netlist/iob_flop_rule.dart';
import 'package:path/path.dart' as p;

// `netlist/iob-flop` over netlists real Yosys wrote (see the fixture's
// PROVENANCE.md). The expected answers are lintcrux#63's table and a reading
// of the RTL, never this rule's output:
//
// - iob_srl: `din` reaches its flop through the enable mux (line 5), `dout`
//   comes from `o_q`, which also drives `y` (line 6), `led` is driven by
//   logic (line 7). By the rule the issue states, `y = o_q ^ d_q` is driven
//   by logic too (line 10). `clk` and `clk_b` are clocks, `en` drives only
//   the enable, `a` goes straight into `s1`, and `q` comes from `s3`, which
//   drives nothing else: none of them is a finding.
// - io_prims: every pin is on an I/O primitive, a clock, straight into a
//   flop, or straight from a flop of its own: no finding.

const _fixture = 'test/fixtures/systemverilog/netlist_mapped';

Module _module(String file, String top) {
  final netlist = const CdcNetlistReader(
    keepNetSource: true,
  ).readFile(File(p.join(_fixture, file)), topModule: top);
  return netlist.modules[top]!;
}

/// What lintcrux#63 and the RTL say about iob_srl: port -> (reason, line).
const Map<String, (IobFlopReason, int)> iobSrlExpected = {
  'din': (IobFlopReason.inputThroughEnable, 5),
  'dout': (IobFlopReason.outputFlopShared, 6),
  'led': (IobFlopReason.outputFromLogic, 7),
  'y': (IobFlopReason.outputFromLogic, 10),
};

/// Whether [findings] are exactly [iobSrlExpected].
bool iobSrlOracle(List<IobFlopFinding> findings) {
  final got = {for (final f in findings) f.port: (f.reason, f.span?.line)};
  if (got.length != findings.length) return false;
  if (got.length != iobSrlExpected.length) return false;
  for (final MapEntry(key: port, value: want) in iobSrlExpected.entries) {
    if (got[port] != want) return false;
  }
  return true;
}

void main() {
  group('iob_srl, built-in reader (Yosys 0.70)', () {
    final findings = IobFlopRule.findings(
      _module('iob_srl.flat.json', 'iob_srl'),
    );

    test("exactly lintcrux#63's three pins, and y", () {
      expect(
        {for (final f in findings) f.port: (f.reason, f.span?.line)},
        iobSrlExpected,
      );
      expect(iobSrlOracle(findings), isTrue);
    });

    test('din names the flop it reaches through the enable', () {
      final din = findings.singleWhere((f) => f.port == 'din');
      expect(din.flop, 'd_q');
      expect(din.direction, 'input');
    });

    test('dout names its flop and what else the flop drives', () {
      final dout = findings.singleWhere((f) => f.port == 'dout');
      expect(dout.flop, 'o_q');
      expect(dout.alsoDrives, <String>['y']);
    });

    test('each span is the port declaration in the design file', () {
      for (final f in findings) {
        expect(f.span?.file, 'iob_srl.sv');
      }
    });
  });

  test('iob_srl read with yosys-slang, whose enable is a mux in front of a '
      'plain flop, gives the same answer', () {
    final findings = IobFlopRule.findings(
      _module('iob_srl.slang.flat.json', 'iob_srl'),
    );
    expect(
      {for (final f in findings) f.port: f.reason},
      {for (final e in iobSrlExpected.entries) e.key: e.value.$1},
    );
    expect(findings.singleWhere((f) => f.port == 'din').flop, 'd_q');
  });

  group('the exemption table', () {
    final module = _module('io_prims.flat.json', 'io_prims');

    test('pins on IBUFDS, ODDR and STARTUPE2 are exempt: no finding', () {
      expect(IobFlopRule.findings(module), isEmpty);
    });

    test('the primitives the fixture uses are in the one table', () {
      expect(
        IoPrimitives.xilinx,
        containsAll(<String>['IBUFDS', 'ODDR', 'STARTUPE2', 'IDDR']),
      );
    });

    test('a primitive outside the table is a black box: what it touches is '
        'a finding', () {
      final without = Set<String>.of(IoPrimitives.xilinx)..remove('ODDR');
      final findings = IobFlopRule.findings(module, ioPrimitives: without);
      expect(
        {for (final f in findings) f.port: f.reason},
        <String, IobFlopReason>{
          'tx': IobFlopReason.outputFromLogic,
          'd_rise': IobFlopReason.inputThroughLogic,
          'd_fall': IobFlopReason.inputThroughLogic,
        },
      );
    });
  });

  test('a multi-bit port names only the bits a finding is about', () {
    const finding = IobFlopFinding(
      port: 'data',
      direction: 'output',
      reason: IobFlopReason.outputFromLogic,
      bits: <int>[0, 3],
      width: 8,
    );
    expect(finding.subject, 'data[3,0]');
    const whole = IobFlopFinding(
      port: 'data',
      direction: 'output',
      reason: IobFlopReason.outputFromLogic,
      bits: <int>[0, 1],
      width: 2,
    );
    expect(whole.subject, 'data');
  });
}
