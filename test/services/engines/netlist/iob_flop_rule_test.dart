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
// - fd_prims: the flops are Xilinx FDRE and FDCE instances. `din` goes
//   straight into an FDRE whose CE is tied to 1 and R to 0, `dout` comes from
//   an FDCE that drives nothing else: neither is a finding. `din_en` reaches
//   an FDRE whose CE is `en` (line 6, through the enable), `dshared` comes
//   from an FDRE whose Q also drives `nshared` (line 8), and `nshared` is
//   driven by logic (line 9). `clk` is a clock, `en` and `rst` drive only
//   CE and CLR.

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
bool iobSrlOracle(List<IobFlopFinding> findings) =>
    _exactly(findings, iobSrlExpected);

/// What the RTL says about fd_prims: port -> (reason, line).
const Map<String, (IobFlopReason, int)> fdPrimsExpected = {
  'din_en': (IobFlopReason.inputThroughEnable, 6),
  'dshared': (IobFlopReason.outputFlopShared, 8),
  'nshared': (IobFlopReason.outputFromLogic, 9),
};

/// Whether [findings] are exactly [fdPrimsExpected].
bool fdPrimsOracle(List<IobFlopFinding> findings) =>
    _exactly(findings, fdPrimsExpected);

bool _exactly(
  List<IobFlopFinding> findings,
  Map<String, (IobFlopReason, int)> expected,
) {
  final got = {for (final f in findings) f.port: (f.reason, f.span?.line)};
  if (got.length != findings.length) return false;
  if (got.length != expected.length) return false;
  for (final MapEntry(key: port, value: want) in expected.entries) {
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

  for (final recording in <String>[
    'iob_srl.slang.flat.json',
    'iob_srl.slang.mux.json',
  ]) {
    test('iob_srl read with yosys-slang ($recording), whose enable may be a '
        'mux in front of a plain flop, gives the same answer', () {
      final findings = IobFlopRule.findings(_module(recording, 'iob_srl'));
      expect(
        {for (final f in findings) f.port: f.reason},
        {for (final e in iobSrlExpected.entries) e.key: e.value.$1},
      );
      expect(findings.singleWhere((f) => f.port == 'din').flop, 'd_q');
    });
  }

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

  group('vendor flops instantiated by hand (FDRE, FDCE)', () {
    final module = _module('fd_prims.flat.json', 'fd_prims');
    final findings = IobFlopRule.findings(module);

    test('an input straight into an always-enabled FDRE and an output from '
        'an FDCE of its own are no finding; the rest are', () {
      expect(
        {for (final f in findings) f.port: (f.reason, f.span?.line)},
        fdPrimsExpected,
      );
      expect(fdPrimsOracle(findings), isTrue);
    });

    test('the FDRE behind the enable and the shared FDRE are named', () {
      expect(findings.singleWhere((f) => f.port == 'din_en').flop, 'en_q');
      final shared = findings.singleWhere((f) => f.port == 'dshared');
      expect(shared.flop, 'dshared');
      expect(shared.alsoDrives, <String>['nshared']);
    });

    test('the table covers the four fabric flops and their falling-edge '
        'forms, with their pins by role', () {
      expect(
        FlopPrimitives.xilinx.keys,
        containsAll(<String>['FDRE', 'FDSE', 'FDCE', 'FDPE', 'FDRE_1']),
      );
      expect(FlopPrimitives.xilinx['FDRE']!.syncReset, 'R');
      expect(FlopPrimitives.xilinx['FDSE']!.syncReset, 'S');
      expect(FlopPrimitives.xilinx['FDCE']!.asyncReset, 'CLR');
      expect(FlopPrimitives.xilinx['FDPE']!.asyncReset, 'PRE');
      expect(FlopPrimitives.xilinx['FDRE']!.clock, 'C');
      expect(FlopPrimitives.xilinx['FDRE']!.enable, 'CE');
      // The two tables never overlap: a flop is not an I/O primitive.
      expect(
        FlopPrimitives.xilinx.keys.where(IoPrimitives.xilinx.contains),
        isEmpty,
      );
    });

    test('the black boxes read for yosys-slang declare every table flop with '
        'the ports and parameters of the Xilinx library', () {
      // Declarations as in Yosys's own techlibs/xilinx/cells_sim.v (UG953):
      // FDRE has C, CE, D, R, Q and INIT, IS_C_INVERTED, IS_D_INVERTED and
      // IS_R_INVERTED; the `_1` falling-edge forms have INIT only.
      final text = xilinxFlopBlackBoxes();
      for (final name in FlopPrimitives.xilinx.keys) {
        expect(text, contains('module $name(output Q, '), reason: name);
      }
      expect(
        text,
        contains(
          'module FDRE(output Q, input C, input CE, input D, input R);\n'
          "  parameter [0:0] INIT = 1'b0;\n"
          "  parameter [0:0] IS_C_INVERTED = 1'b0;\n"
          "  parameter [0:0] IS_D_INVERTED = 1'b0;\n"
          "  parameter [0:0] IS_R_INVERTED = 1'b0;\n"
          'endmodule\n',
        ),
      );
      expect(
        text,
        contains(
          'module FDCE_1(output Q, input C, input CE, input D, '
          'input CLR);\n'
          "  parameter [0:0] INIT = 1'b0;\n"
          'endmodule\n',
        ),
      );
      expect(
        text,
        contains("parameter [0:0] IS_PRE_INVERTED = 1'b0;"),
        reason: 'FDPE',
      );
      expect('(* blackbox *)'.allMatches(text), hasLength(8));
      // cells_sim.v: the set and preset flops power up at 1.
      expect(
        text,
        contains(
          'module FDSE(output Q, input C, input CE, input D, input S);\n'
          "  parameter [0:0] INIT = 1'b1;\n",
        ),
      );
      expect(
        text,
        contains(
          'module FDPE_1(output Q, input C, input CE, input D, '
          'input PRE);\n'
          "  parameter [0:0] INIT = 1'b1;\n",
        ),
      );
    });

    test("every table primitive is defined by Yosys's cells_xtra.v or by the "
        'black boxes the engine adds', () {
      // The module list of Yosys 0.69's techlibs/xilinx/cells_xtra.v, recorded
      // in the fixture directory (PROVENANCE.md), not read from the code.
      final xtra = File(
        'test/fixtures/systemverilog/netlist_mapped/cells_xtra_modules.txt',
      ).readAsLinesSync().where((l) => l.isNotEmpty).toSet();
      final stubs = <String>{
        for (final m in RegExp(
          r'^module (\w+)',
          multiLine: true,
        ).allMatches(xilinxPrimitiveBlackBoxes()))
          m.group(1)!,
      };
      expect(stubs.intersection(xtra), isEmpty, reason: 'declared twice');
      for (final name in <String>[
        ...IoPrimitives.xilinx,
        ...FlopPrimitives.xilinx.keys,
      ]) {
        expect(
          xtra.contains(name) || stubs.contains(name),
          isTrue,
          reason: name,
        );
      }
      expect(
        stubs.containsAll(<String>[
          'IBUF',
          'IBUFG',
          'OBUF',
          'OBUFT',
          'IOBUF',
          'BUFG',
          'BUFGCTRL',
          'BUFHCE',
        ]),
        isTrue,
      );
      const text = xilinxIoBlackBoxes;
      expect(
        text,
        contains('module IOBUF(inout IO, output O, input I, input T);'),
      );
      expect(text, contains('module OBUFT(output O, input I, input T);'));
      expect(text, contains('parameter IOSTANDARD = "DEFAULT";'));
    });

    test('an FDRE whose CE is tied to 1 through IS_CE_INVERTED is gated', () {
      final inverted = module.copyWith(
        cells: <String, Cell>{
          for (final e in module.cells.entries)
            e.key: e.key == 'u_in'
                ? e.value.copyWith(
                    parameters: <String, String>{
                      ...e.value.parameters,
                      'IS_CE_INVERTED': '1',
                    },
                  )
                : e.value,
        },
      );
      final din = IobFlopRule.findings(
        inverted,
      ).where((f) => f.port == 'din').toList();
      expect(din.single.reason, IobFlopReason.inputThroughEnable);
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
